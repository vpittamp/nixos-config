"""Herdr service boundary for Herdr snapshots, actions, and event subscriptions."""

from __future__ import annotations

import asyncio
import copy
import json
import logging
import os
import re
import shlex
import shutil
import subprocess
import time
from pathlib import Path, PurePath
from typing import Any, Awaitable, Callable, Dict, List, Optional, Set, Tuple

from .herdr_notifier import HerdrNotifier

logger = logging.getLogger(__name__)

HERDR_EVENT_SUBSCRIPTION_TYPES = (
    "workspace.created",
    "workspace.updated",
    "workspace.renamed",
    "workspace.closed",
    "workspace.focused",
    "tab.created",
    "tab.closed",
    "tab.focused",
    "tab.renamed",
    "pane.created",
    "pane.closed",
    "pane.focused",
    "pane.exited",
    "pane.agent_detected",
)
HERDR_STATUS_EVENT_TYPE = "pane.agent_status_changed"
HERDR_GIT_SPACE_FIELDS = (
    "git_state",
    "git_compact",
    "git_freshness",
    "git_snapshot",
)
# Snapshot/list proxy calls must outlive a cold SSH connect (ConnectTimeout=3)
# plus remote command time; interactive focus/action calls stay just above the
# connect budget so a dead host still fails fast.
HERDR_PROXY_SNAPSHOT_TIMEOUT = 8.0
HERDR_PROXY_ACTION_TIMEOUT = 3.5
# Herdr event lines (full session payloads) can exceed asyncio's default 64KiB
# StreamReader limit; a limit overrun tears down the stream.
HERDR_STREAM_READER_LIMIT = 2 ** 20

RETIRED_SESSION_LIFECYCLE_FIELDS = {
    "session_phase",
    "session_phase_label",
    "turn_owner",
    "turn_owner_label",
    "activity_substate",
    "activity_substate_label",
    "stage_visual_state",
    "needs_user_action",
    "output_ready",
    "output_unseen",
    "review_pending",
    "status_reason",
}

RETIRED_SESSION_UI_STATE_FIELDS = RETIRED_SESSION_LIFECYCLE_FIELDS | {
    "activity_age_seconds",
    "activity_freshness",
    "identity_phase",
    "native_session_id",
    "process_running",
    "session_id",
    "terminal_anchor_id",
    "terminal_context",
    "tmux_pane",
    "tmux_server_key",
    "tmux_session",
    "tmux_session_name",
    "tmux_socket",
    "tmux_window",
}


class HerdrService:
    """Own local Herdr event subscription lifecycle and notification coalescing."""

    def __init__(
        self,
        *,
        notify_state_change: Callable[[str], Awaitable[None]],
        invalidate_snapshot_cache: Optional[Callable[[], None]] = None,
        socket_env_var: str = "I3PM_HERDR_SOCKET",
        subscription_initial_backoff: float = 0.5,
        subscription_max_backoff: float = 30.0,
        notify_delay: float = 0.05,
        snapshot_cache_ttl: float = 0.5,
        remote_snapshot_cache_ttl: float = 10.0,
        normalize_project_path: Optional[Callable[[Optional[str]], Optional[str]]] = None,
        parse_remote_target: Optional[Callable[[str], Tuple[str, str, int]]] = None,
        normalize_connection_key: Optional[Callable[[str], str]] = None,
        load_remote_targets: Optional[Callable[[], List[Dict[str, str]]]] = None,
        local_host: Optional[Callable[[], str]] = None,
        project_for_cwd: Optional[Callable[[str], Dict[str, str]]] = None,
        agent_notifier: Optional[HerdrNotifier] = None,
    ) -> None:
        self._notify_state_change = notify_state_change
        # Desktop notifications for agent transitions. Herdr's own toast is set
        # to delivery = "off" (home-modules/terminal/herdr.nix) because it could
        # not say which pane it was about; see herdr_notifier for the detail.
        self.agent_notifier = agent_notifier or HerdrNotifier()
        self._external_invalidate_snapshot_cache = invalidate_snapshot_cache
        self._socket_env_var = socket_env_var
        self.subscription_initial_backoff = subscription_initial_backoff
        self.subscription_max_backoff = subscription_max_backoff
        self.notify_delay = notify_delay
        self.subscription_task: Optional[asyncio.Task] = None
        self.status_subscription_tasks: Dict[str, asyncio.Task] = {}
        self.remote_subscription_tasks: Dict[str, asyncio.Task] = {}
        self.notify_task: Optional[asyncio.Task] = None
        self.local_herdr_generation: int = 0
        self.remote_herdr_generation: Dict[str, int] = {}
        self.remote_proxy_event_generation: Dict[str, int] = {}
        self._remote_proxy_material_signatures: Dict[str, str] = {}
        self.snapshot_cache: Dict[str, Any] = {}
        self.snapshot_cache_time: float = 0.0
        self.snapshot_cache_built_at: float = 0.0
        self.snapshot_cache_is_failure: bool = False
        self.snapshot_cache_is_provisional: bool = False
        self.snapshot_cache_ttl: float = snapshot_cache_ttl
        self.remote_snapshot_cache_ttl: float = remote_snapshot_cache_ttl
        self.snapshot_failure_cache_ttl: float = 0.25
        self.remote_snapshot_failure_cache_ttl: float = 2.0
        self.snapshot_provisional_cache_ttl: float = 1.0
        self.snapshot_build_lock = asyncio.Lock()
        self.herdr_event_generation: int = 0
        self.remote_targets_cache: List[Dict[str, str]] = []
        self.remote_targets_cache_signature: Tuple[Any, ...] = ("", False, 0, 0)
        self.git_metadata_cache: Dict[Tuple[str, str, str], Tuple[float, Dict[str, Any]]] = {}
        self.git_worktree_cache: Dict[Tuple[str, str], Tuple[float, bool]] = {}
        self.git_metadata_cache_ttl: float = 30.0
        self.local_collection_fallbacks: Dict[str, Tuple[float, List[Dict[str, Any]]]] = {}
        self.local_collection_fallback_ttl: float = 30.0
        self._subscription_started: bool = False
        self._herdr_binary_path: str = ""
        self._malformed_line_warn_time: float = 0.0
        self._normalize_project_path = normalize_project_path or self._default_normalize_project_path
        self._parse_remote_target = parse_remote_target or self._default_parse_remote_target
        self._normalize_connection_key = normalize_connection_key or self._default_normalize_connection_key
        self._load_remote_targets = load_remote_targets
        self._local_host = local_host
        self._project_for_cwd = project_for_cwd

    @staticmethod
    def _default_normalize_project_path(value: Optional[str]) -> Optional[str]:
        text = str(value or "").strip()
        if not text:
            return None
        return str(Path(text).expanduser())

    @staticmethod
    def _default_normalize_connection_key(value: str) -> str:
        return str(value or "").strip().lower()

    # ------------------------------------------------------------------
    # Per-instance Herdr window routing
    #
    # Each herdr instance runs as its own Ghostty window with a unique GTK
    # app-id (`com.herdr.<host>`), registered as app "herdr" (local) or
    # "herdr-<host>" (remote). Focusing an AI-session row must raise the
    # Ghostty window for that row's host, because Ghostty native tabs are
    # invisible to sway and cannot be switched externally. We reuse
    # launch.open (which focuses an existing single-instance window by
    # app-id, or launches it) keyed on the per-instance app name.
    # ------------------------------------------------------------------
    @staticmethod
    def _sanitize_host_token(host: str) -> str:
        """Match the app-registry GTK app-id token (lowercase, dots -> '_')."""
        token = str(host or "").strip().lower().replace(".", "_")
        return re.sub(r"[^a-z0-9_-]+", "", token)

    @staticmethod
    def herdr_local_app_name() -> str:
        """Registry app name for this host's local herdr window."""
        return "herdr"

    def herdr_remote_app_name(self, host: str) -> str:
        """Registry app name for the Ghostty window attached to ``host``'s herdr."""
        token = self._sanitize_host_token(host)
        return f"herdr-{token}" if token else "herdr"

    async def _raise_herdr_window(
        self,
        app_name: str,
        launch_open: Optional[Callable[[Dict[str, Any]], Awaitable[Dict[str, Any]]]],
        *,
        intent_epoch: int = 0,
    ) -> Dict[str, Any]:
        """Focus (or launch) the Ghostty window hosting a herdr instance."""
        if launch_open is None or not app_name:
            return {}
        try:
            return await launch_open({
                "app_name": app_name,
                "focus_fast": True,
                "__intent_epoch": int(intent_epoch or 0),
            })
        except Exception as exc:  # pragma: no cover - defensive
            logger.warning("herdr window raise failed for %s: %s", app_name, exc)
            return {"success": False, "error": str(exc)}

    def configured_remote_targets(self) -> List[Dict[str, str]]:
        """Return daemon-configured remote Herdr targets for merged snapshots."""
        if self._load_remote_targets is None:
            return self.load_remote_targets()
        return self._load_remote_targets()

    def configured_local_host(self) -> str:
        """Return the daemon host key used for local Herdr rows."""
        if self._local_host is not None:
            return self._local_host()
        return str(os.environ.get("HOSTNAME") or os.uname().nodename or "").strip()

    def configured_project_for_cwd(self) -> Callable[[str], Dict[str, str]]:
        """Return the project resolver used while normalizing Herdr rows."""
        return self._project_for_cwd or self.project_for_cwd

    @staticmethod
    def _default_parse_remote_target(value: str) -> Tuple[str, str, int]:
        text = str(value or "").strip()
        if not text:
            return ("", "", 22)
        user = ""
        host_port = text
        if "@" in host_port:
            user, host_port = host_port.split("@", 1)
        host = host_port
        port = 22
        if ":" in host_port and not host_port.startswith("["):
            host, raw_port = host_port.rsplit(":", 1)
            try:
                port = int(raw_port or 22)
            except ValueError:
                port = 22
        return (user.strip(), host.strip(), port)

    @staticmethod
    def normalize_host_key(host: Any) -> str:
        """Normalize a Herdr host key for generation tracking."""
        return str(host or "").strip().lower()

    @staticmethod
    def project_identity_from_git_metadata(
        metadata: Optional[Dict[str, Any]],
        fallback_path: str = "",
    ) -> Dict[str, str]:
        """Compose a session row's project identity from live git metadata.

        `repo_key` + `branch_label` reproduces the `account/repo:branch` shape
        the inventory used to mint, byte for byte, for every checkout that has
        an origin — and unlike the inventory it stays correct the instant
        someone switches branches in place, because both halves are re-probed
        per cwd. A checkout with no repo_key falls back to its own path, which
        is at least unique; a cwd that is not in a work tree stays 'global'.
        """
        source = metadata if isinstance(metadata, dict) else {}
        checkout_path = str(source.get("checkout_path") or "").strip()
        if not checkout_path:
            return {
                "project_name": "global",
                "project_path": str(fallback_path or "").strip(),
            }
        repo_key = str(source.get("repo_key") or "").strip()
        branch_label = str(source.get("branch_label") or "").strip()
        if repo_key and branch_label:
            project_name = f"{repo_key}:{branch_label}"
        else:
            project_name = repo_key or checkout_path
        return {
            "project_name": project_name,
            "project_path": checkout_path,
        }

    def project_for_cwd(self, cwd: str, *, ssh_target: str = "") -> Dict[str, str]:
        """Resolve a Herdr CWD into the project identity used by session rows.

        The cwd is the identity and git answers everything else. This used to
        consult the `repos.json` inventory, whose only producer fires from RPCs
        no workflow reaches any more (agents run plain `git worktree add`), so
        every checkout missing from it — 37% of the worktrees on this host —
        was labelled 'global' and lost its git chip along with its name.
        """
        metadata = self.git_space_metadata(
            cwd,
            ssh_target=ssh_target,
            normalize_connection_key=self._normalize_connection_key,
        )
        normalized = self._normalize_project_path(cwd) or str(cwd or "").strip()
        return self.project_identity_from_git_metadata(metadata, normalized)

    def bump_local_generation(self) -> int:
        """Advance and return the local Herdr generation."""
        self.local_herdr_generation += 1
        return self.local_herdr_generation

    def bump_remote_generation(self, host: Any) -> int:
        """Advance and return a remote Herdr host generation."""
        host_key = self.normalize_host_key(host)
        if not host_key:
            return 0
        generation = int(self.remote_herdr_generation.get(host_key, 0)) + 1
        self.remote_herdr_generation[host_key] = generation
        return generation

    def remote_generation_for(self, host: Any) -> int:
        """Return the current generation for a remote Herdr host."""
        host_key = self.normalize_host_key(host)
        if not host_key:
            return 0
        return int(self.remote_herdr_generation.get(host_key, 0))

    def set_remote_generation(self, host: Any, generation: Any) -> int:
        """Set a remote Herdr host generation monotonically."""
        host_key = self.normalize_host_key(host)
        if not host_key:
            return 0
        try:
            next_generation = int(generation or 0)
        except (TypeError, ValueError):
            next_generation = 0
        if next_generation <= 0:
            return self.remote_generation_for(host_key)
        current = self.remote_generation_for(host_key)
        self.remote_herdr_generation[host_key] = max(current, next_generation)
        return self.remote_herdr_generation[host_key]

    def remote_proxy_event_generation_for(self, host: Any) -> int:
        """Return the last applied remote proxy dashboard event generation."""
        host_key = self.normalize_host_key(host)
        if not host_key:
            return 0
        return int(self.remote_proxy_event_generation.get(host_key, 0))

    def set_remote_proxy_event_generation(self, host: Any, generation: Any) -> int:
        """Set a remote proxy dashboard event generation monotonically."""
        host_key = self.normalize_host_key(host)
        if not host_key:
            return 0
        try:
            next_generation = int(generation or 0)
        except (TypeError, ValueError):
            next_generation = 0
        if next_generation <= 0:
            return self.remote_proxy_event_generation_for(host_key)
        current = self.remote_proxy_event_generation_for(host_key)
        self.remote_proxy_event_generation[host_key] = max(current, next_generation)
        return self.remote_proxy_event_generation[host_key]

    def remote_subscription_key(self, target: Dict[str, str]) -> str:
        """Return a stable task key for a remote Herdr proxy subscription."""
        connection_key = str(target.get("connection_key") or "").strip().lower()
        if connection_key:
            return connection_key
        ssh_target = str(target.get("ssh_target") or "").strip().lower()
        if ssh_target:
            return ssh_target
        return self.normalize_host_key(target.get("host"))

    def remote_generations_snapshot(self) -> Dict[str, int]:
        """Return a copy of remote Herdr host generations."""
        return {
            str(host): int(generation)
            for host, generation in self.remote_herdr_generation.items()
        }

    def generations_snapshot(self) -> Dict[str, Any]:
        """Return local and remote Herdr generation counters."""
        return {
            "local_herdr_generation": int(self.local_herdr_generation),
            "remote_herdr_generation": self.remote_generations_snapshot(),
        }

    def cache_ttl(self, *, has_remote_targets: bool) -> float:
        """Return the active Herdr snapshot cache TTL."""
        if has_remote_targets:
            return float(self.remote_snapshot_cache_ttl)
        return float(self.snapshot_cache_ttl)

    def cached_snapshot(
        self,
        *,
        now: float,
        has_remote_targets: bool,
    ) -> Optional[Dict[str, Any]]:
        """Return a copy of a valid cached Herdr snapshot."""
        if not self.snapshot_cache:
            return None
        # Expiry keys off the build time, never the last in-place patch time:
        # a sustained status-event stream must not defer refetching the
        # non-event fields (branch, git metadata, cwd) forever.
        normal_ttl = self.cache_ttl(has_remote_targets=has_remote_targets)
        if self.snapshot_cache_is_failure:
            # Retry fast, but not so fast that a remote outage re-SSHes every
            # host on essentially every read: the local budget is far too tight
            # once each rebuild costs a (failing, therefore slow) SSH per host.
            ttl = self.snapshot_failure_cache_ttl
            if has_remote_targets:
                ttl = max(ttl, self.remote_snapshot_failure_cache_ttl)
        elif self.snapshot_cache_is_provisional:
            # Shorten, but never below what a normal read would cost: with
            # remote targets the normal TTL is 10s, and expiring a provisional
            # snapshot in 0.25s would re-SSH every host on nearly every read.
            ttl = min(normal_ttl, self.snapshot_provisional_cache_ttl)
        else:
            ttl = normal_ttl
        if now - self.snapshot_cache_built_at > ttl:
            return None
        return copy.deepcopy(self.snapshot_cache)

    def store_snapshot(
        self,
        snapshot: Dict[str, Any],
        *,
        now: float,
        provisional: bool = False,
    ) -> Dict[str, Any]:
        """Store and return a defensive copy of a Herdr snapshot.

        `provisional` marks a build that raced a mid-flight herdr event: the
        data is fresh but may already be one event behind, so it is cached only
        for the short TTL.
        """
        self.snapshot_cache = copy.deepcopy(snapshot)
        self.snapshot_cache_time = float(now)
        self.snapshot_cache_built_at = float(now)
        # A snapshot whose local fetch explicitly failed only gets the short
        # failure TTL so recovery is immediate once herdr is reachable again.
        self.snapshot_cache_is_failure = snapshot.get("success") is False
        self.snapshot_cache_is_provisional = bool(provisional)
        return copy.deepcopy(self.snapshot_cache)

    def touch_snapshot_cache(self, *, now: float) -> None:
        """Refresh the cache timestamp after in-place cache reconciliation."""
        self.snapshot_cache_time = float(now)

    def invalidate_snapshot_cache(self) -> None:
        """Clear cached Herdr snapshots so the next read fetches fresh state."""
        self.herdr_event_generation += 1
        self.snapshot_cache = {}
        self.snapshot_cache_time = 0.0
        self.snapshot_cache_built_at = 0.0
        self.snapshot_cache_is_failure = False
        self.snapshot_cache_is_provisional = False
        if self._external_invalidate_snapshot_cache is not None:
            self._external_invalidate_snapshot_cache()

    def clear_git_metadata_cache(self) -> None:
        """Clear cached git metadata used to enrich Herdr spaces."""
        self.git_metadata_cache.clear()
        self.git_worktree_cache.clear()

    def apply_remote_focus_cache(
        self,
        *,
        target: Dict[str, str],
        pane_id: str,
        normalize_connection_key: Callable[[str], str],
        now: float,
    ) -> Dict[str, Any]:
        """Optimistically reflect remote pane focus in the cached Herdr snapshot."""
        pane_key = str(pane_id or "").strip()
        if not pane_key or not self.snapshot_cache:
            return {
                "updated": False,
                "focused_session_key": "",
                "connection_key": "",
            }

        host = self.normalize_host_key(target.get("host"))
        ssh_target = str(target.get("ssh_target") or "").strip()
        connection_key = normalize_connection_key(
            str(target.get("connection_key") or "").strip()
        )

        def matches_remote(item: Dict[str, Any]) -> bool:
            item_host = self.normalize_host_key(
                item.get("herdr_host") or item.get("host_name") or item.get("host")
            )
            item_ssh = str(item.get("ssh_target") or item.get("remote_target") or "").strip()
            item_connection = normalize_connection_key(str(item.get("connection_key") or "").strip())
            if host and item_host == host:
                return True
            if ssh_target and item_ssh == ssh_target:
                return True
            return bool(connection_key and item_connection == connection_key)

        focused_session_key = ""
        updated = False

        # Every focus field is written here so a future refactor cannot miss
        # one: leaving `herdr_focused` out would leave the return-target hint
        # pointing at the pre-click pane until the next remote snapshot.
        def apply_focus_fields(row: Dict[str, Any], *, focused: bool) -> None:
            row["focused"] = focused
            row["herdr_focused"] = focused
            row["is_current_window"] = focused
            row["window_active"] = focused
            row["pane_active"] = focused

        for collection_name in ("sessions", "panes", "agents"):
            rows = self.snapshot_cache.get(collection_name)
            if not isinstance(rows, list):
                continue
            for row in rows:
                if not isinstance(row, dict) or not matches_remote(row):
                    continue
                focused = str(row.get("pane_id") or "").strip() == pane_key
                apply_focus_fields(row, focused=focused)
                updated = True
                if focused and collection_name == "sessions":
                    focused_session_key = str(
                        row.get("session_key") or row.get("herdr_session") or ""
                    ).strip()

        remote_snapshots = self.snapshot_cache.get("remote_snapshots")
        if isinstance(remote_snapshots, list):
            for remote_snapshot in remote_snapshots:
                if not isinstance(remote_snapshot, dict):
                    continue
                snapshot_target = {
                    "host": str(remote_snapshot.get("host") or "").strip(),
                    "ssh_target": str(remote_snapshot.get("ssh_target") or "").strip(),
                    "connection_key": normalize_connection_key(
                        str(remote_snapshot.get("connection_key") or "").strip()
                    ),
                }
                if not matches_remote(snapshot_target):
                    continue
                for collection_name in ("sessions", "panes", "agents"):
                    rows = remote_snapshot.get(collection_name)
                    if not isinstance(rows, list):
                        continue
                    for row in rows:
                        if not isinstance(row, dict):
                            continue
                        focused = str(row.get("pane_id") or "").strip() == pane_key
                        apply_focus_fields(row, focused=focused)
                        if focused and collection_name == "sessions" and not focused_session_key:
                            focused_session_key = str(
                                row.get("session_key")
                                or row.get("herdr_session")
                                or self.session_key(row, host)
                            ).strip()
                        updated = True

        if updated:
            self.touch_snapshot_cache(now=now)

        return {
            "updated": updated,
            "focused_session_key": focused_session_key,
            "connection_key": connection_key,
        }

    def apply_status_event_cache(self, event: Dict[str, Any]) -> Dict[str, Any]:
        """Apply a local Herdr status event to cached pane/session rows."""
        data = event.get("data")
        if not isinstance(data, dict):
            return {"applied": False, "cache_updated": False}
        pane_id = str(data.get("pane_id") or "").strip()
        raw_status = str(data.get("agent_status") or "").strip()
        if not pane_id or not raw_status:
            return {"applied": False, "cache_updated": False}

        updates: Dict[str, Any] = {
            "agent_status": self.normalize_agent_status(raw_status),
            "agent_status_state": self.agent_status_state(raw_status),
        }
        for key in ("custom_status", "display_agent"):
            if key in data:
                updates[key] = self.normalize_text_field(data.get(key))
        if "state_labels" in data:
            updates["state_labels"] = self.normalize_state_labels(data.get("state_labels"))

        cache_updated = False
        # The dashboard "sessions" row is the enriched one (repo, branch, title,
        # session key). Capturing it here hands the notifier everything it needs
        # without a second lookup, and it is already carrying `updates`.
        session_row: Optional[Dict[str, Any]] = None

        def update_rows(rows: Any, *, capture: bool = False) -> bool:
            nonlocal session_row
            updated = False
            if not isinstance(rows, list):
                return False
            for row in rows:
                if not isinstance(row, dict):
                    continue
                if str(row.get("pane_id") or "").strip() != pane_id:
                    continue
                row.update(updates)
                if capture and session_row is None:
                    session_row = row
                updated = True
            return updated

        for collection_name in ("sessions", "agents", "panes"):
            cache_updated = update_rows(
                self.snapshot_cache.get(collection_name),
                capture=collection_name == "sessions",
            ) or cache_updated

        remote_snapshots = self.snapshot_cache.get("remote_snapshots")
        if isinstance(remote_snapshots, list):
            for remote_snapshot in remote_snapshots:
                if not isinstance(remote_snapshot, dict):
                    continue
                for collection_name in ("sessions", "agents", "panes"):
                    cache_updated = update_rows(remote_snapshot.get(collection_name)) or cache_updated

        if cache_updated:
            self.touch_snapshot_cache(now=time.time())
        return {
            "applied": True,
            "cache_updated": cache_updated,
            "pane_id": pane_id,
            "status_state": updates["agent_status_state"],
            # None when the snapshot cache is cold, which it is for the first
            # event after a daemon start; the caller falls back to the event.
            "session_row": session_row,
        }

    def status_event_fallback_row(self, event: Dict[str, Any]) -> Dict[str, Any]:
        """Build a minimal session row from a status event alone.

        The snapshot cache is empty until something asks for a snapshot, so the
        first agent transition after a daemon start has no enriched row to
        notify from. Herdr's event carries enough to still name the agent and
        address the pane; the body is thinner, which beats staying silent.
        """
        data = event.get("data") if isinstance(event, dict) else None
        if not isinstance(data, dict):
            return {}
        pane_id = str(data.get("pane_id") or "").strip()
        if not pane_id:
            return {}
        return {
            "pane_id": pane_id,
            "session_key": f"herdr:pane:{pane_id}",
            "workspace_id": str(data.get("workspace_id") or "").strip(),
            "agent": self.normalize_text_field(data.get("agent")),
            "display_tool": self.normalize_text_field(data.get("display_agent")),
            "terminal_title": self.normalize_text_field(data.get("title")),
            "herdr_host": self._local_host() if self._local_host else "",
            "is_remote_herdr": False,
        }

    def remote_target_matcher(
        self,
        target: Dict[str, str],
        *,
        normalize_connection_key: Callable[[str], str],
    ) -> Callable[[Dict[str, Any]], bool]:
        """Build a predicate matching rows that belong to one remote Herdr target."""
        host = self.normalize_host_key(target.get("host") or target.get("ssh_target"))
        ssh_target = str(target.get("ssh_target") or "").strip()
        connection_key = normalize_connection_key(str(target.get("connection_key") or "").strip())

        def matches_remote(item: Dict[str, Any]) -> bool:
            item_host = self.normalize_host_key(
                item.get("herdr_host") or item.get("host_name") or item.get("host")
            )
            item_ssh = str(item.get("ssh_target") or item.get("remote_target") or "").strip()
            item_connection = normalize_connection_key(str(item.get("connection_key") or "").strip())
            if host and item_host == host:
                return True
            if ssh_target and item_ssh == ssh_target:
                return True
            return bool(connection_key and item_connection == connection_key)

        return matches_remote

    def normalize_remote_proxy_session_row(
        self,
        row: Dict[str, Any],
        *,
        target: Dict[str, str],
        normalize_connection_key: Callable[[str], str],
    ) -> Dict[str, Any]:
        """Rewrite a remote proxy dashboard session row for this daemon's remote view."""
        host_key = self.normalize_host_key(target.get("host") or target.get("ssh_target"))
        ssh_target = str(target.get("ssh_target") or "").strip()
        connection_key = normalize_connection_key(str(target.get("connection_key") or "").strip())
        normalized = self.sanitize_session_row(row)
        pane_id = str(normalized.get("pane_id") or "").strip()
        session_key = self.session_key(normalized, host_key)
        focused = bool(normalized.get("focused", normalized.get("is_current_window", False)))
        agent_status = self.normalize_agent_status(normalized.get("agent_status"))
        normalized.update({
            "schema": "herdr.ai_session.v1",
            "source": "herdr",
            "herdr_session": session_key,
            "session_key": session_key,
            "render_session_key": session_key,
            "focused": focused,
            # These are the remote's already-flattened dashboard rows
            # (apply_remote_proxy_payload_cache feeds us payload
            # ["active_ai_sessions"]), so a remote running this code keeps the
            # `herdr_focused` it computed. A remote on an older daemon omits the
            # field entirely and falls back to `focused`, which on that hop is
            # sway-derived and therefore usually False — a best-effort
            # degradation meaning "no return target from that host", not the
            # remote's Herdr flag.
            "herdr_focused": bool(normalized.get("herdr_focused", focused)),
            "agent_status": agent_status,
            "agent_status_state": self.agent_status_state(agent_status),
            "state_labels": self.normalize_state_labels(normalized.get("state_labels")),
            "custom_status": self.normalize_text_field(normalized.get("custom_status")),
            "display_agent": self.normalize_text_field(normalized.get("display_agent")),
            "is_current_window": focused,
            "window_active": focused,
            "pane_active": focused,
            "execution_mode": "ssh",
            "connection_key": connection_key,
            "host_name": host_key,
            "herdr_host": host_key,
            "target_host": host_key,
            "ssh_target": ssh_target,
            "remote_target": ssh_target,
            "is_remote_herdr": True,
            "is_current_host": False,
            "focus_mode": "remote_herdr_attach",
            "availability_state": "remote_herdr_attachable",
            "focus_target": {
                "method": "herdr.remote.pane.focus",
                "params": {
                    "pane_id": pane_id,
                    "host": host_key,
                    "ssh_target": ssh_target,
                    "connection_key": connection_key,
                    "app_name": self.herdr_remote_app_name(host_key),
                },
            } if pane_id else {},
            "close_target": {},
            "workspace_focus_target": {},
            "tab_focus_target": {},
        })
        return normalized

    @staticmethod
    def remote_proxy_payload_generation(event: Dict[str, Any], payload: Dict[str, Any]) -> int:
        """Return the remote Herdr generation carried by a proxy event payload."""
        herdr = payload.get("herdr")
        if not isinstance(herdr, dict):
            herdr = {}
        for source in (
            herdr.get("local_herdr_generation"),
            herdr.get("herdr_generation"),
            payload.get("local_herdr_generation"),
            payload.get("herdr_generation"),
            event.get("snapshot_version"),
            event.get("generation"),
        ):
            try:
                generation = int(source or 0)
            except (TypeError, ValueError):
                generation = 0
            if generation > 0:
                return generation
        return 0

    _VOLATILE_PROXY_KEYS = frozenset({
        "age_seconds",
        "freshness",
        "git_freshness",
        "git_tooltip",
        "snapshot_at",
        "status_tooltip",
    })

    @classmethod
    def _strip_volatile_proxy_fields(cls, value: Any) -> Any:
        """Drop wall-clock age/tooltip fields that tick every second without state changes."""
        if isinstance(value, dict):
            return {
                k: cls._strip_volatile_proxy_fields(v)
                for k, v in value.items()
                if k not in cls._VOLATILE_PROXY_KEYS
            }
        if isinstance(value, list):
            return [cls._strip_volatile_proxy_fields(item) for item in value]
        return value

    @classmethod
    def _remote_proxy_material_signature(
        cls,
        *,
        payload: Dict[str, Any],
        normalized_sessions: List[Dict[str, Any]],
        has_session_payload: bool,
        herdr_payload: Optional[Dict[str, Any]],
    ) -> str:
        """Compute a stable fingerprint of the remote host's own local Herdr view.

        Excludes the sender's global dashboard generation/snapshot_version and
        remote peer fields so an echo triggered by full-mesh aggregation produces
        the same signature and is dropped instead of triggering another round-trip.
        """
        herdr = herdr_payload if isinstance(herdr_payload, dict) else {}
        local_gen_raw = herdr.get("local_herdr_generation")
        if local_gen_raw is None:
            local_gen_raw = payload.get("local_herdr_generation")
        try:
            local_gen = int(local_gen_raw or 0)
        except (TypeError, ValueError):
            local_gen = 0
        status_obj = herdr.get("status") if isinstance(herdr.get("status"), dict) else {}
        server_obj = status_obj.get("server") if isinstance(status_obj.get("server"), dict) else {}
        local_errors = [
            err for err in (herdr.get("errors") or [])
            if isinstance(err, dict) and not bool(err.get("remote", False))
        ]
        material = {
            "local_gen": local_gen,
            "has_sessions": has_session_payload,
            "sessions": cls._strip_volatile_proxy_fields(normalized_sessions) if has_session_payload else None,
            "server_running": server_obj.get("running") if server_obj else None,
            "status_success": status_obj.get("success") if status_obj else None,
            "errors": local_errors,
        }
        return json.dumps(material, sort_keys=True, separators=(",", ":"), default=str)

    def apply_remote_proxy_payload_cache(
        self,
        *,
        target: Dict[str, str],
        event: Dict[str, Any],
        now: float,
        normalize_connection_key: Callable[[str], str],
    ) -> Dict[str, Any]:
        """Apply a remote Herdr proxy event payload to the cached merged snapshot."""
        host_key = self.normalize_host_key(target.get("host") or target.get("ssh_target"))
        if not host_key:
            return {"applied": False, "cache_updated": False, "stale": False, "unchanged": False}

        try:
            event_generation = int(event.get("snapshot_version") or event.get("generation") or 0)
        except (TypeError, ValueError):
            event_generation = 0
        if event_generation > 0 and event_generation <= self.remote_proxy_event_generation_for(host_key):
            return {"applied": False, "cache_updated": False, "stale": True, "unchanged": False}

        payload = event.get("payload")
        if not isinstance(payload, dict):
            return {"applied": False, "cache_updated": False, "stale": False, "unchanged": False}

        raw_sessions = payload.get("active_ai_sessions")
        has_session_payload = isinstance(raw_sessions, list)
        herdr_payload = payload.get("herdr")
        has_herdr_payload = isinstance(herdr_payload, dict)
        if not has_session_payload and not has_herdr_payload:
            return {"applied": False, "cache_updated": False, "stale": False, "unchanged": False}

        normalized_sessions = [
            self.normalize_remote_proxy_session_row(
                item,
                target=target,
                normalize_connection_key=normalize_connection_key,
            )
            for item in (raw_sessions or [])
            if isinstance(item, dict)
            # A proxy event is the sender's LOCAL herdr view. If the sender
            # aggregates its own remotes, its dashboard payload is a merged
            # list; rows it marks is_current_host=False belong to other hosts
            # and must not be re-attributed to this target (they duplicate the
            # row under the wrong host downstream). Rows without the field
            # (legacy senders) are kept.
            and item.get("is_current_host") is not False
        ]

        # Break full-mesh feedback loops: when a remote daemon re-emits a
        # dashboard event triggered by another host (so its global
        # snapshot_version incremented, but its local_herdr_generation and
        # local session view did not change), record the event sequence and
        # treat it as a no-op instead of rebroadcasting right back to peers.
        material_signature = self._remote_proxy_material_signature(
            payload=payload,
            normalized_sessions=normalized_sessions,
            has_session_payload=has_session_payload,
            herdr_payload=herdr_payload if has_herdr_payload else None,
        )
        previous_signature = self._remote_proxy_material_signatures.get(host_key)
        if previous_signature is not None and previous_signature == material_signature:
            if event_generation > 0:
                self.set_remote_proxy_event_generation(host_key, event_generation)
            return {
                "applied": True,
                "cache_updated": False,
                "stale": False,
                "unchanged": True,
                "remote_generation": self.remote_generation_for(host_key),
                "event_generation": self.remote_proxy_event_generation_for(host_key),
                "session_count": len(normalized_sessions),
                "host_key": host_key,
                "remote_sessions": None,
            }
        self._remote_proxy_material_signatures[host_key] = material_signature

        if event_generation > 0:
            self.set_remote_proxy_event_generation(host_key, event_generation)
        remote_generation = self.remote_proxy_payload_generation(event, payload)
        if remote_generation > 0:
            self.set_remote_generation(host_key, remote_generation)
        else:
            remote_generation = self.bump_remote_generation(host_key)

        cache_updated = False
        if self.snapshot_cache:
            matches_remote = self.remote_target_matcher(
                target,
                normalize_connection_key=normalize_connection_key,
            )
            if has_session_payload:
                existing_sessions = [
                    item for item in self.snapshot_cache.get("sessions", []) or []
                    if not (isinstance(item, dict) and matches_remote(item))
                ]
                existing_sessions.extend(normalized_sessions)
                existing_sessions.sort(key=lambda item: (
                    not bool(item.get("focused", False)),
                    0 if bool(item.get("is_current_host", False)) else 1,
                    str(item.get("herdr_host") or ""),
                    str(item.get("project_name") or ""),
                    str(item.get("agent") or ""),
                    str(item.get("pane_id") or ""),
                ))
                self.snapshot_cache["sessions"] = existing_sessions
                cache_updated = True

            remote_snapshots = self.snapshot_cache.setdefault("remote_snapshots", [])
            if isinstance(remote_snapshots, list):
                remote_snapshot = next(
                    (
                        item for item in remote_snapshots
                        if isinstance(item, dict) and matches_remote(item)
                    ),
                    None,
                )
                if remote_snapshot is None:
                    remote_snapshot = {
                        "success": True,
                        "remote": True,
                        "host": host_key,
                        "ssh_target": str(target.get("ssh_target") or "").strip(),
                        "connection_key": str(target.get("connection_key") or "").strip(),
                        "agents": [],
                        "panes": [],
                        "workspaces": [],
                        "tabs": [],
                        "worktrees": [],
                        "errors": [],
                    }
                    remote_snapshots.append(remote_snapshot)
                remote_snapshot["success"] = True
                remote_snapshot["remote"] = True
                remote_snapshot["host"] = host_key
                remote_snapshot["ssh_target"] = str(target.get("ssh_target") or "").strip()
                remote_snapshot["connection_key"] = str(target.get("connection_key") or "").strip()
                remote_snapshot["herdr_generation"] = self.remote_generation_for(host_key)
                if has_session_payload:
                    remote_snapshot["sessions"] = normalized_sessions
                if has_herdr_payload:
                    remote_snapshot["herdr"] = dict(herdr_payload)
                    if isinstance(herdr_payload.get("status"), dict):
                        remote_snapshot["status"] = herdr_payload.get("status")
                cache_updated = True

            self.snapshot_cache["remote_herdr_generation"] = self.remote_generations_snapshot()
            self.touch_snapshot_cache(now=now)

        return {
            "applied": True,
            "cache_updated": cache_updated,
            "stale": False,
            "remote_generation": self.remote_generation_for(host_key),
            "event_generation": self.remote_proxy_event_generation_for(host_key),
            "session_count": len(normalized_sessions),
            "host_key": host_key,
            # Handed to the notifier so a blocked agent on another machine can
            # reach this desktop. Only meaningful when the payload actually
            # carried sessions; a herdr-only payload must not read as "every
            # agent went away".
            "remote_sessions": normalized_sessions if has_session_payload else None,
        }

    def remote_targets_file(self) -> Path:
        """Return the configured remote Herdr target file path."""
        configured = str(os.environ.get("I3PM_HERDR_REMOTE_TARGETS_FILE") or "").strip()
        if configured:
            return Path(configured).expanduser()
        return Path.home() / ".config/i3/herdr-remote-targets.json"

    @staticmethod
    def file_signature(path: Path) -> Tuple[bool, int, int]:
        """Return a cheap file signature for remote target cache invalidation."""
        try:
            stat = path.stat()
        except OSError:
            return (False, 0, 0)
        return (True, int(stat.st_mtime_ns), int(stat.st_size))

    def connection_key_for_target(
        self,
        ssh_target: str,
        explicit: str = "",
        *,
        parse_remote_target: Optional[Callable[[str], Tuple[str, str, int]]] = None,
        normalize_connection_key: Optional[Callable[[str], str]] = None,
    ) -> str:
        """Return a normalized connection key for a remote Herdr target."""
        parse_target = parse_remote_target or self._parse_remote_target
        normalize_key = normalize_connection_key or self._normalize_connection_key
        explicit_key = str(explicit or "").strip()
        if explicit_key:
            return normalize_key(explicit_key)
        user, host, port = parse_target(ssh_target)
        if not host:
            return "unknown"
        user = user or os.environ.get("USER") or "vpittamp"
        return normalize_key(f"{user}@{host}:{port or 22}")

    def load_remote_targets(
        self,
        *,
        parse_remote_target: Optional[Callable[[str], Tuple[str, str, int]]] = None,
        normalize_connection_key: Optional[Callable[[str], str]] = None,
    ) -> List[Dict[str, str]]:
        """Load and normalize configured remote Herdr targets."""
        parse_target = parse_remote_target or self._parse_remote_target
        normalize_key = normalize_connection_key or self._normalize_connection_key
        path = self.remote_targets_file()
        env_payload = str(os.environ.get("I3PM_HERDR_REMOTE_TARGETS") or "").strip()
        signature = (env_payload, *self.file_signature(path))
        if signature == self.remote_targets_cache_signature:
            return [dict(item) for item in self.remote_targets_cache]

        raw_targets: Any = []
        if env_payload:
            try:
                parsed = json.loads(env_payload)
                if isinstance(parsed, list):
                    raw_targets = parsed
            except json.JSONDecodeError:
                logger.warning("Ignoring invalid I3PM_HERDR_REMOTE_TARGETS JSON")
        elif path.exists():
            try:
                with path.open("r", encoding="utf-8") as handle:
                    parsed = json.load(handle)
                if isinstance(parsed, list):
                    raw_targets = parsed
            except (OSError, json.JSONDecodeError) as exc:
                logger.warning("Ignoring invalid Herdr remote target config %s: %s", path, exc)

        targets: List[Dict[str, str]] = []
        seen: set[str] = set()
        for item in raw_targets if isinstance(raw_targets, list) else []:
            if not isinstance(item, dict):
                continue
            host = str(item.get("host") or "").strip().lower()
            ssh_target = str(item.get("ssh_target") or item.get("sshTarget") or host).strip()
            if not ssh_target:
                continue
            if not host:
                _user, parsed_host, _port = parse_target(ssh_target)
                host = parsed_host.lower()
            connection_key = self.connection_key_for_target(
                ssh_target,
                str(item.get("connection_key") or item.get("connectionKey") or ""),
                parse_remote_target=parse_target,
                normalize_connection_key=normalize_key,
            )
            dedupe_key = connection_key if connection_key != "unknown" else ssh_target.lower()
            if dedupe_key in seen:
                continue
            seen.add(dedupe_key)
            targets.append({
                "host": host or ssh_target.lower(),
                "ssh_target": ssh_target,
                "connection_key": connection_key,
            })

        self.remote_targets_cache_signature = signature
        self.remote_targets_cache = [dict(item) for item in targets]
        # The target config changed (the signature short-circuit above did not
        # hit); polling picks the new targets up per snapshot, but the event
        # streams only resync here.
        if self._subscription_started:
            self.sync_remote_proxy_subscriptions(targets)
        return [dict(item) for item in targets]

    def resolve_remote_action_target(
        self,
        params: Dict[str, Any],
        *,
        targets: List[Dict[str, str]],
        parse_remote_target: Optional[Callable[[str], Tuple[str, str, int]]] = None,
        normalize_connection_key: Optional[Callable[[str], str]] = None,
    ) -> Dict[str, str]:
        """Resolve a remote Herdr action target from request params and config."""
        parse_target = parse_remote_target or self._parse_remote_target
        normalize_key = normalize_connection_key or self._normalize_connection_key
        host = str(params.get("host") or params.get("herdr_host") or "").strip().lower()
        ssh_target = str(params.get("ssh_target") or params.get("remote_target") or "").strip()
        connection_key = normalize_key(str(params.get("connection_key") or "").strip())

        for target in targets:
            target_host = str(target.get("host") or "").strip().lower()
            target_ssh = str(target.get("ssh_target") or "").strip()
            target_connection = normalize_key(str(target.get("connection_key") or "").strip())
            if ssh_target and target_ssh == ssh_target:
                return dict(target)
            if connection_key and target_connection == connection_key:
                return dict(target)
            if host and target_host == host:
                return dict(target)

        if ssh_target:
            return {
                "host": host or ssh_target.lower(),
                "ssh_target": ssh_target,
                "connection_key": connection_key or self.connection_key_for_target(
                    ssh_target,
                    parse_remote_target=parse_target,
                    normalize_connection_key=normalize_key,
                ),
            }

        raise ValueError("ssh_target is required for remote Herdr pane focus")

    @staticmethod
    def result_array(payload: Dict[str, Any], key: str) -> List[Dict[str, Any]]:
        """Return a normalized object array from a Herdr JSON payload."""
        result = payload.get("result") if isinstance(payload, dict) else {}
        if not isinstance(result, dict):
            result = {}
        rows = result.get(key, [])
        if not isinstance(rows, list):
            return []
        return [dict(item) for item in rows if isinstance(item, dict)]

    @staticmethod
    def derive_repo_name(
        *,
        repo_key: Any = "",
        repo_root: Any = "",
        checkout_path: Any = "",
    ) -> str:
        """Derive a repository name from git identity fields.

        Single source of truth for the ``.bare``/``.git`` stripping rule so a
        value supplied by Herdr and a value computed from a live git probe can
        never disagree for the same checkout.
        """
        key = str(repo_key or "").strip()
        root = str(repo_root or "").strip()
        checkout = str(checkout_path or "").strip()
        if key and not key.startswith("/") and "/" in key:
            return key.rstrip("/").rsplit("/", 1)[-1]
        root_parts = [part for part in (root or checkout).rstrip("/").split("/") if part]
        if root_parts and root_parts[-1] in {".bare", ".git"} and len(root_parts) >= 2:
            return root_parts[-2]
        if checkout:
            return checkout.rstrip("/").rsplit("/", 1)[-1]
        return root_parts[-1] if root_parts else ""

    @classmethod
    def worktree_result_array(cls, payload: Dict[str, Any]) -> List[Dict[str, Any]]:
        """Return normalized Herdr worktree rows with source metadata filled in."""
        result = payload.get("result") if isinstance(payload, dict) else {}
        if not isinstance(result, dict):
            result = {}
        source = result.get("source")
        if not isinstance(source, dict):
            source = {}
        rows = result.get("worktrees", [])
        if not isinstance(rows, list):
            return []

        normalized: List[Dict[str, Any]] = []
        for item in rows:
            if not isinstance(item, dict):
                continue
            row = dict(item)
            if not str(row.get("workspace_id") or "").strip() and str(row.get("open_workspace_id") or "").strip():
                row["workspace_id"] = str(row.get("open_workspace_id") or "").strip()
            row.setdefault("repo_key", source.get("repo_key"))
            row.setdefault("repo_root", source.get("repo_root"))
            row.setdefault("checkout_path", row.get("path"))
            # Herdr reports `source.repo_name` as the basename of whatever
            # checkout its CLI happened to run in — live, the stacks bare repo
            # answers repo_name='main' — and taking that verbatim bypassed the
            # .bare/.git stripping that git_space_metadata applies, so a space
            # and its own session rows disagreed about the identical cwd.
            # Derive it here instead and keep Herdr's value only as a fallback.
            derived_repo_name = cls.derive_repo_name(
                repo_key=row.get("repo_key"),
                repo_root=row.get("repo_root"),
                checkout_path=row.get("checkout_path"),
            )
            row["repo_name"] = (
                derived_repo_name
                or str(row.get("repo_name") or "").strip()
                or str(source.get("repo_name") or "").strip()
            )
            if str(row.get("branch") or "").strip() and not str(row.get("branch_label") or "").strip():
                row["branch_label"] = str(row.get("branch") or "").strip()
            normalized.append(row)
        return normalized

    @staticmethod
    def normalize_repo_url(value: Any) -> str:
        """Normalize common git remote URLs into a stable repository key."""
        text = str(value or "").strip()
        if not text:
            return ""
        if text.endswith(".git"):
            text = text[:-4]
        github_ssh = re.match(r"^git@github\.com:(?P<path>[^/]+/.+)$", text)
        if github_ssh:
            return github_ssh.group("path").strip("/")
        github_https = re.match(r"^https://github\.com/(?P<path>[^/]+/.+)$", text)
        if github_https:
            return github_https.group("path").strip("/")
        return text.rstrip("/")

    def git_run(
        self,
        path: str,
        args: List[str],
        *,
        ssh_target: str = "",
        timeout: float = 0.75,
    ) -> str:
        """Run a bounded git metadata command, or "" if it could not run."""
        output = self.git_probe(path, args, ssh_target=ssh_target, timeout=timeout)
        return output if output is not None else ""

    def git_probe(
        self,
        path: str,
        args: List[str],
        *,
        ssh_target: str = "",
        timeout: float = 0.75,
    ) -> Optional[str]:
        """Run a bounded git command, returning None when the probe failed.

        Callers that memoize results need to tell "this is not a repository"
        (a real answer, safe to cache) apart from "git timed out / errored"
        (no answer, caching it would pin a wrong value for the whole TTL).
        """
        if not str(path or "").strip():
            return ""

        command: List[str]
        if ssh_target:
            remote_args = " ".join(shlex.quote(part) for part in ["git", "-C", path, *args])
            command = self.ssh_command_prefix(ssh_target) + [remote_args]
        else:
            normalized = self._normalize_project_path(path)
            if not normalized or not Path(normalized).exists():
                return ""
            command = ["git", "-C", normalized, *args]

        try:
            result = subprocess.run(
                command,
                capture_output=True,
                text=True,
                timeout=timeout,
                check=False,
            )
        except (OSError, subprocess.TimeoutExpired):
            return None
        if result.returncode != 0:
            return None
        return str(result.stdout or "").strip()

    def path_is_git_worktree(self, path: Any, *, ssh_target: str = "") -> bool:
        """Return whether a path is inside a git worktree (memoized with TTL)."""
        return self.git_worktree_probe(path, ssh_target=ssh_target) is True

    def git_worktree_probe(self, path: Any, *, ssh_target: str = "") -> Optional[bool]:
        """Tri-state worktree check: None when git could not answer.

        A failed probe is indistinguishable from "not a repository", so callers
        that memoize must not store it — it would pin the wrong answer for the
        whole TTL.
        """
        value = str(path or "").strip()
        if not value:
            return False
        cache_key = (ssh_target, value)
        cached = self.git_worktree_cache.get(cache_key)
        now = time.monotonic()
        if cached is not None and now - cached[0] <= self.git_metadata_cache_ttl:
            return cached[1]
        probe = self.git_probe(
            value,
            ["rev-parse", "--is-inside-work-tree"],
            ssh_target=ssh_target,
        )
        if probe is None:
            return None
        is_worktree = probe.lower() == "true"
        self.git_worktree_cache[cache_key] = (now, is_worktree)
        return is_worktree

    def effective_cwd(self, row: Dict[str, Any], *, ssh_target: str = "") -> str:
        """Prefer Herdr foreground CWD only when it resolves to a git worktree."""
        cwd = str(row.get("cwd") or "").strip()
        foreground_cwd = str(row.get("foreground_cwd") or "").strip()
        if foreground_cwd and self.path_is_git_worktree(foreground_cwd, ssh_target=ssh_target):
            return foreground_cwd
        if cwd and self.path_is_git_worktree(cwd, ssh_target=ssh_target):
            return cwd
        return foreground_cwd or cwd

    def git_branch(self, path: Any, *, ssh_target: str = "") -> str:
        """Return the current branch name or detached commit label for a path."""
        value = str(path or "").strip()
        if not value:
            return ""
        branch = self.git_run(value, ["branch", "--show-current"], ssh_target=ssh_target)
        if branch:
            return branch
        branch = self.git_run(value, ["symbolic-ref", "--short", "HEAD"], ssh_target=ssh_target)
        if branch:
            return branch
        branch = self.git_run(value, ["rev-parse", "--abbrev-ref", "HEAD"], ssh_target=ssh_target)
        if branch and branch != "HEAD":
            return branch
        return self.git_run(value, ["rev-parse", "--short", "HEAD"], ssh_target=ssh_target)

    def git_space_metadata(
        self,
        path: Any,
        *,
        ssh_target: str = "",
        normalize_connection_key: Callable[[str], str],
    ) -> Dict[str, Any]:
        """Return git metadata used to group and label Herdr spaces."""
        value = str(path or "").strip()
        if not value:
            return {}
        cache_key = (
            normalize_connection_key(ssh_target) if ssh_target else "local",
            ssh_target,
            value,
        )
        cached = self.git_metadata_cache.get(cache_key)
        if cached is not None and time.monotonic() - cached[0] <= self.git_metadata_cache_ttl:
            return dict(cached[1])

        is_worktree = self.git_worktree_probe(value, ssh_target=ssh_target)
        if is_worktree is None:
            # Probe failed rather than answered; don't memoize the blank.
            return {}
        if not is_worktree:
            self.git_metadata_cache[cache_key] = (time.monotonic(), {})
            return {}

        checkout_path = self.git_probe(value, ["rev-parse", "--show-toplevel"], ssh_target=ssh_target)
        if checkout_path is None:
            # Probe failed rather than answered; don't memoize the blank.
            return {}
        if not checkout_path:
            self.git_metadata_cache[cache_key] = (time.monotonic(), {})
            return {}

        common_dir = self.git_run(value, ["rev-parse", "--git-common-dir"], ssh_target=ssh_target)
        if common_dir and not common_dir.startswith("/"):
            common_dir = str(PurePath(checkout_path) / common_dir)
        repo_root = common_dir or checkout_path
        if repo_root.endswith("/.git"):
            repo_root = repo_root[:-5]
        origin = self.git_run(value, ["config", "--get", "remote.origin.url"], ssh_target=ssh_target)
        repo_key = self.normalize_repo_url(origin) or repo_root
        repo_name = self.derive_repo_name(
            repo_key=repo_key,
            repo_root=repo_root,
            checkout_path=checkout_path,
        )
        metadata = {
            "repo_key": repo_key,
            "repo_name": repo_name,
            "repo_root": repo_root,
            "checkout_path": checkout_path,
            "is_linked_worktree": False,
            "branch_label": self.git_branch(value, ssh_target=ssh_target),
        }
        self.git_metadata_cache[cache_key] = (time.monotonic(), metadata)
        return dict(metadata)

    _WORKTREE_METADATA_TEXT_FIELDS = (
        "repo_key",
        "repoKey",
        "repo_name",
        "repoName",
        "repo_root",
        "repoRoot",
        "checkout_path",
        "checkoutPath",
        "branch_label",
        "branchLabel",
        "branch",
    )

    def space_needs_local_git_probe(self, item: Dict[str, Any]) -> bool:
        """Whether build_spaces would run local git commands to enrich this row."""
        if bool(item.get("is_remote_herdr", False)) or str(item.get("execution_mode") or "") == "ssh":
            return False
        nested = item.get("worktree")
        sources = [item, nested] if isinstance(nested, dict) else [item]
        for source in sources:
            for key in self._WORKTREE_METADATA_TEXT_FIELDS:
                if str(source.get(key) or "").strip():
                    return False
        return True

    def prewarm_space_git_metadata(
        self,
        snapshot: Dict[str, Any],
        *,
        normalize_connection_key: Callable[[str], str],
    ) -> None:
        """Warm the git caches for cwds the sync build_spaces pass will probe.

        build_spaces runs on the event loop, so its git enrichment must find
        every local cwd already cached; this runs inside the snapshot's
        to_thread enrichment pass.

        `panes` is walked alongside the other collections because it is the
        only collection that reliably carries a cwd: Herdr workspace rows carry
        none at all, and a pane without an agent never becomes a session row.
        A space whose panes are all agentless therefore had nothing to probe
        and rendered with empty repo/branch/checkout (verified live), which
        build_spaces now repairs from these same pane cwds.
        """
        for collection_name in ("workspaces", "sessions", "panes", "worktrees"):
            for item in snapshot.get(collection_name, []) or []:
                if not isinstance(item, dict) or not self.space_needs_local_git_probe(item):
                    continue
                cwd = self.effective_cwd(item)
                if cwd:
                    self.git_space_metadata(
                        cwd,
                        normalize_connection_key=normalize_connection_key,
                    )

    @staticmethod
    def normalize_agent_status(value: Any, *, preserve_raw: bool = False) -> str:
        """Return Herdr's status label without collapsing it to a local bucket."""
        raw = str(value or "").strip()
        return raw or "unknown"

    @staticmethod
    def agent_status_state(value: Any) -> str:
        """Map Herdr and display status variants to dashboard status states."""
        raw = str(value or "").strip().lower()
        normalized = re.sub(r"[^a-z0-9]+", "_", raw).strip("_")
        if normalized in {"blocked", "needs_input", "needsinput", "waiting_input", "waiting_for_input"}:
            return "blocked"
        if normalized in {"done", "complete", "completed", "success", "succeeded", "finished"}:
            return "done"
        if normalized in {"working", "running", "thinking", "streaming", "tool_running", "busy"}:
            return "working"
        if normalized in {"idle", "ready"}:
            return "idle"
        return "unknown"

    @classmethod
    def agent_status_rank(cls, value: Any) -> int:
        """Return display priority for a Herdr agent status."""
        priority = {
            "unknown": 0,
            "idle": 1,
            "working": 2,
            "done": 3,
            "blocked": 4,
        }
        return priority.get(cls.agent_status_state(value), 0)

    @staticmethod
    def normalize_text_field(value: Any) -> str:
        """Normalize optional Herdr text fields."""
        return str(value or "").strip()

    @staticmethod
    def sanitize_session_row(row: Dict[str, Any]) -> Dict[str, Any]:
        """Remove retired terminal/tmux lifecycle fields from a Herdr session row."""
        return {
            key: value
            for key, value in dict(row).items()
            if key not in RETIRED_SESSION_UI_STATE_FIELDS
        }

    @classmethod
    def sanitize_session_rows(cls, rows: Any) -> List[Dict[str, Any]]:
        """Return sanitized Herdr session rows from an arbitrary runtime payload."""
        if not isinstance(rows, list):
            return []
        return [
            cls.sanitize_session_row(row)
            for row in rows
            if isinstance(row, dict)
        ]

    @classmethod
    def normalize_state_labels(cls, value: Any) -> Dict[str, str]:
        """Preserve Herdr state label maps with trimmed string keys and values."""
        if not isinstance(value, dict):
            return {}
        labels: Dict[str, str] = {}
        for key, label in value.items():
            state = cls.normalize_text_field(key)
            text = cls.normalize_text_field(label)
            if not state or not text:
                continue
            labels[state] = text
        return labels

    def annotate_rows(
        self,
        rows: List[Dict[str, Any]],
        *,
        host: str,
        execution_mode: str,
        connection_key: str,
        ssh_target: str = "",
        is_remote: bool = False,
        normalize_connection_key: Callable[[str], str],
        overwrite_context: bool = False,
    ) -> List[Dict[str, Any]]:
        """Add normalized host/execution fields to Herdr rows."""
        annotated: List[Dict[str, Any]] = []
        host_key = self.normalize_host_key(host)
        normalized_connection = normalize_connection_key(connection_key)
        for row in rows:
            item = dict(row)
            context_fields = {
                "host_name": host_key,
                "herdr_host": host_key,
                "target_host": host_key,
                "execution_mode": execution_mode,
                "connection_key": normalized_connection,
                "ssh_target": ssh_target,
                "remote_target": ssh_target,
                "is_remote_herdr": bool(is_remote),
                "is_current_host": not bool(is_remote),
            }
            if overwrite_context:
                item.update(context_fields)
            else:
                for key, value in context_fields.items():
                    item.setdefault(key, value)
            annotated.append(item)
        return annotated

    @staticmethod
    def session_key(row: Dict[str, Any], host: str = "") -> str:
        """Build the stable dashboard session key for a Herdr row."""
        prefix = "herdr"
        normalized_host = re.sub(r"[^a-z0-9._:-]+", "-", str(host or "").strip().lower()).strip("-")
        if normalized_host:
            prefix = f"{prefix}:{normalized_host}"
        pane_id = str(row.get("pane_id") or "").strip()
        if pane_id:
            return f"{prefix}:pane:{pane_id}"
        terminal_id = str(row.get("terminal_id") or "").strip()
        if terminal_id:
            return f"{prefix}:terminal:{terminal_id}"
        tab_id = str(row.get("tab_id") or "").strip()
        if tab_id:
            return f"{prefix}:tab:{tab_id}"
        workspace_id = str(row.get("workspace_id") or "").strip()
        if workspace_id:
            return f"{prefix}:workspace:{workspace_id}"
        return f"{prefix}:unknown"

    def normalize_session_row(
        self,
        row: Dict[str, Any],
        *,
        remote_target: Optional[Dict[str, str]] = None,
        local_host: str,
        normalize_connection_key: Callable[[str], str],
        project_for_cwd: Callable[[str], Dict[str, str]],
    ) -> Dict[str, Any]:
        """Normalize one Herdr pane or agent row into the dashboard session model."""
        pane_id = str(row.get("pane_id") or "").strip()
        tab_id = str(row.get("tab_id") or "").strip()
        workspace_id = str(row.get("workspace_id") or "").strip()
        terminal_id = str(row.get("terminal_id") or "").strip()
        cwd = str(row.get("cwd") or "").strip()
        foreground_cwd = str(row.get("foreground_cwd") or "").strip()
        agent = str(row.get("agent") or "").strip()
        is_remote = isinstance(remote_target, dict)
        host_key = self.normalize_host_key(
            remote_target.get("host") if is_remote and remote_target else local_host
        )
        ssh_target = str(remote_target.get("ssh_target") or "").strip() if is_remote and remote_target else ""
        effective_cwd = self.effective_cwd(row, ssh_target=ssh_target)
        git_metadata = self.git_space_metadata(
            effective_cwd,
            ssh_target=ssh_target,
            normalize_connection_key=normalize_connection_key,
        )
        # This row's own metadata names it: it was probed with this row's
        # ssh_target, so a remote pane is described by the remote checkout
        # rather than by whatever happens to sit at the same path locally. The
        # injected resolver is consulted only when git could not answer at all.
        project = (
            self.project_identity_from_git_metadata(git_metadata, effective_cwd)
            if git_metadata
            else project_for_cwd(effective_cwd)
        )
        project_name = str(project.get("project_name") or "global").strip() or "global"
        connection_key = (
            str(remote_target.get("connection_key") or "").strip()
            if is_remote and remote_target
            else normalize_connection_key(f"local@{self.normalize_host_key(local_host)}")
        )
        agent_status = self.normalize_agent_status(row.get("agent_status"))
        agent_status_state = self.agent_status_state(agent_status)
        display_agent = self.normalize_text_field(row.get("display_agent"))
        custom_status = self.normalize_text_field(row.get("custom_status"))
        state_labels = self.normalize_state_labels(row.get("state_labels"))
        session_key = self.session_key(row, host_key if is_remote else "")

        normalized = self.sanitize_session_row(row)
        normalized.update({
            "schema": "herdr.ai_session.v1",
            "source": "herdr",
            "herdr_session": session_key,
            "session_key": session_key,
            "render_session_key": session_key,
            "agent": agent,
            "tool": agent,
            "display_tool": agent or "herdr",
            "display_agent": display_agent,
            "custom_status": custom_status,
            "state_labels": state_labels,
            "agent_status": agent_status,
            "agent_status_state": agent_status_state,
            "focused": bool(row.get("focused", False)),
            # Verbatim copy of Herdr's own per-pane focus flag, kept beside the
            # sway-authoritative fields below rather than instead of them.
            # Downstream, `focused`/`is_current_window`/`window_active`/
            # `pane_active` are re-derived from sway focus, which goes false the
            # moment the user focuses any non-Herdr window — but Herdr still
            # knows which pane the user would return to, and that flag also
            # moves on pane switches INSIDE the terminal (which emit no sway
            # event). This is the single point where the raw flag is still
            # authoritative: upstream of both dashboard flatteners and of the
            # remote-proxy hop.
            "herdr_focused": bool(row.get("focused", False)),
            "is_current_window": bool(row.get("focused", False)),
            "window_active": bool(row.get("focused", False)),
            "pane_active": bool(row.get("focused", False)),
            "workspace_id": workspace_id,
            "tab_id": tab_id,
            "pane_id": pane_id,
            "terminal_id": terminal_id,
            "cwd": cwd,
            "foreground_cwd": foreground_cwd,
            "working_dir": effective_cwd,
            "project_name": project_name,
            "project": project_name,
            "project_path": str(project.get("project_path") or "").strip(),
            "project_label": project_name.rsplit("/", 1)[-1] if project_name != "global" else "global",
            "repo_key": str(git_metadata.get("repo_key") or "").strip(),
            "repo_name": str(git_metadata.get("repo_name") or "").strip(),
            "repo_root": str(git_metadata.get("repo_root") or "").strip(),
            "checkout_path": str(git_metadata.get("checkout_path") or "").strip(),
            "is_linked_worktree": bool(git_metadata.get("is_linked_worktree", False)),
            "branch_label": str(git_metadata.get("branch_label") or "").strip(),
            "execution_mode": "ssh" if is_remote else "local",
            "connection_key": normalize_connection_key(connection_key),
            "host_name": host_key,
            "herdr_host": host_key,
            "ssh_target": ssh_target,
            "remote_target": ssh_target,
            "target_host": host_key,
            "is_remote_herdr": bool(is_remote),
            "is_current_host": not bool(is_remote),
            "focus_mode": "remote_herdr_attach" if is_remote else "herdr_pane",
            "availability_state": "remote_herdr_attachable" if is_remote else "local_window",
            "pane_label": pane_id,
            "pane_title": agent or pane_id,
            "focus_target": {
                "method": "herdr.remote.pane.focus",
                "params": {
                    "pane_id": pane_id,
                    "host": host_key,
                    "ssh_target": ssh_target,
                    "connection_key": normalize_connection_key(connection_key),
                    "app_name": self.herdr_remote_app_name(host_key),
                },
            } if is_remote else ({
                "method": "herdr.pane.focus",
                "params": {"pane_id": pane_id},
            } if pane_id else {}),
            "close_target": {} if is_remote else ({
                "method": "herdr.pane.close",
                "params": {"pane_id": pane_id},
            } if pane_id else {}),
            "workspace_focus_target": {
                "method": "herdr.workspace.focus",
                "params": {"workspace_id": workspace_id},
            } if workspace_id and not is_remote else {},
            "tab_focus_target": {
                "method": "herdr.tab.focus",
                "params": {"tab_id": tab_id},
            } if tab_id and not is_remote else {},
        })
        return normalized

    def normalize_sessions(
        self,
        snapshot: Dict[str, Any],
        *,
        remote_target: Optional[Dict[str, str]] = None,
        local_host: str,
        normalize_connection_key: Callable[[str], str],
        project_for_cwd: Callable[[str], Dict[str, str]],
    ) -> List[Dict[str, Any]]:
        """Normalize Herdr agents and panes into dashboard session rows."""
        panes_by_id = {
            str(item.get("pane_id") or "").strip(): dict(item)
            for item in snapshot.get("panes", [])
            if isinstance(item, dict) and str(item.get("pane_id") or "").strip()
        }
        agents = [
            item for item in snapshot.get("agents", [])
            if isinstance(item, dict)
        ]
        rows: List[Dict[str, Any]] = []
        seen: set[str] = set()
        for agent in agents:
            pane_id = str(agent.get("pane_id") or "").strip()
            merged = dict(panes_by_id.get(pane_id, {}))
            merged.update(agent)
            session = self.normalize_session_row(
                merged,
                remote_target=remote_target,
                local_host=local_host,
                normalize_connection_key=normalize_connection_key,
                project_for_cwd=project_for_cwd,
            )
            key = str(session.get("session_key") or "").strip()
            if key and key not in seen:
                seen.add(key)
                rows.append(session)

        for pane_id, pane in panes_by_id.items():
            if pane_id in seen:
                continue
            if not str(pane.get("agent") or "").strip():
                continue
            session = self.normalize_session_row(
                pane,
                remote_target=remote_target,
                local_host=local_host,
                normalize_connection_key=normalize_connection_key,
                project_for_cwd=project_for_cwd,
            )
            key = str(session.get("session_key") or "").strip()
            if key and key not in seen:
                seen.add(key)
                rows.append(session)

        focused_hosts: set[str] = set()
        for session in rows:
            host_key = str(session.get("herdr_host") or session.get("host_name") or "").strip().lower()
            if not bool(session.get("focused", False)):
                continue
            if host_key in focused_hosts:
                session["focused"] = False
                session["herdr_focused"] = False
                session["is_current_window"] = False
                session["window_active"] = False
                session["pane_active"] = False
                continue
            focused_hosts.add(host_key)

        rows.sort(key=lambda item: (
            not bool(item.get("focused", False)),
            str(item.get("herdr_host") or ""),
            str(item.get("project_name") or ""),
            str(item.get("agent") or ""),
            str(item.get("pane_id") or ""),
        ))
        return rows

    async def remote_snapshot(
        self,
        target: Dict[str, str],
        *,
        local_host: str,
        normalize_connection_key: Callable[[str], str],
        project_for_cwd: Callable[[str], Dict[str, str]],
    ) -> Dict[str, Any]:
        """Fetch and normalize one remote Herdr host snapshot through its i3pm proxy."""
        proxy_payload = await self.run_proxy_json(
            target,
            ["snapshot", "--json"],
            timeout=HERDR_PROXY_SNAPSHOT_TIMEOUT,
        )
        host = str(target.get("host") or "").strip()
        ssh_target = str(target.get("ssh_target") or "").strip()
        connection_key = str(target.get("connection_key") or "").strip()
        if not bool(proxy_payload.get("success", False)):
            error_entry = {
                "remote": True,
                "host": host,
                "ssh_target": ssh_target,
                "connection_key": connection_key,
                "command": proxy_payload.get("command"),
                "error": proxy_payload.get("error") or proxy_payload.get("stderr") or proxy_payload.get("stdout"),
                "returncode": proxy_payload.get("returncode"),
            }
            return {
                "success": False,
                "remote": True,
                "host": host,
                "ssh_target": ssh_target,
                "connection_key": connection_key,
                "herdr_generation": self.remote_generation_for(host),
                "status": proxy_payload,
                "agents": [],
                "panes": [],
                "workspaces": [],
                "tabs": [],
                "worktrees": [],
                "sessions": [],
                "errors": [error_entry],
            }

        snapshot = {
            "success": True,
            "remote": True,
            "host": host,
            "ssh_target": ssh_target,
            "connection_key": connection_key,
            "herdr_generation": self.bump_remote_generation(host),
            "proxy_schema_version": str(proxy_payload.get("schema_version") or ""),
            "proxy_protocol_version": int(proxy_payload.get("protocol_version") or 0),
            "status": proxy_payload.get("status", {}),
            "agents": self.annotate_rows(
                [item for item in proxy_payload.get("agents", []) or [] if isinstance(item, dict)],
                host=host,
                execution_mode="ssh",
                connection_key=connection_key,
                ssh_target=ssh_target,
                is_remote=True,
                normalize_connection_key=normalize_connection_key,
                overwrite_context=True,
            ),
            "panes": self.annotate_rows(
                [item for item in proxy_payload.get("panes", []) or [] if isinstance(item, dict)],
                host=host,
                execution_mode="ssh",
                connection_key=connection_key,
                ssh_target=ssh_target,
                is_remote=True,
                normalize_connection_key=normalize_connection_key,
                overwrite_context=True,
            ),
            "workspaces": self.annotate_rows(
                [item for item in proxy_payload.get("workspaces", []) or [] if isinstance(item, dict)],
                host=host,
                execution_mode="ssh",
                connection_key=connection_key,
                ssh_target=ssh_target,
                is_remote=True,
                normalize_connection_key=normalize_connection_key,
                overwrite_context=True,
            ),
            "tabs": self.annotate_rows(
                [item for item in proxy_payload.get("tabs", []) or [] if isinstance(item, dict)],
                host=host,
                execution_mode="ssh",
                connection_key=connection_key,
                ssh_target=ssh_target,
                is_remote=True,
                normalize_connection_key=normalize_connection_key,
                overwrite_context=True,
            ),
            "worktrees": self.annotate_rows(
                [item for item in proxy_payload.get("worktrees", []) or [] if isinstance(item, dict)],
                host=host,
                execution_mode="ssh",
                connection_key=connection_key,
                ssh_target=ssh_target,
                is_remote=True,
                normalize_connection_key=normalize_connection_key,
                overwrite_context=True,
            ),
            "errors": [
                item for item in proxy_payload.get("errors", []) or []
                if isinstance(item, dict)
            ],
        }
        # Session normalization forks bounded git subprocesses (over SSH for
        # remote rows); keep that off the event loop.
        snapshot["sessions"] = await asyncio.to_thread(
            self.normalize_sessions,
            snapshot,
            remote_target=target,
            local_host=local_host,
            normalize_connection_key=normalize_connection_key,
            project_for_cwd=project_for_cwd,
        )
        return snapshot

    def _local_collection_with_fallback(
        self,
        key: str,
        payload: Dict[str, Any],
        rows: List[Dict[str, Any]],
        *,
        herdr_available: bool,
        now: float,
    ) -> List[Dict[str, Any]]:
        """Reuse the last-known-good local rows when one herdr list call fails.

        A single timed-out ``herdr agent list`` must not blank the panel for a
        full cache TTL; the failure stays recorded in the snapshot's errors.
        The fallback is deliberately bounded: when herdr itself is unreachable,
        or the last good rows are older than the fallback TTL, the real (empty)
        rows are returned so a dead herd empties the panel instead of showing
        ghost sessions forever.
        """
        if bool(payload.get("success", False)):
            self.local_collection_fallbacks[key] = (now, copy.deepcopy(rows))
            return rows
        if not herdr_available:
            self.local_collection_fallbacks.pop(key, None)
            return rows
        entry = self.local_collection_fallbacks.get(key)
        if entry is None:
            return rows
        stored_at, fallback = entry
        if now - stored_at > self.local_collection_fallback_ttl:
            self.local_collection_fallbacks.pop(key, None)
            return rows
        return copy.deepcopy(fallback)

    async def local_snapshot(
        self,
        *,
        local_host: str,
        normalize_connection_key: Callable[[str], str],
        project_for_cwd: Callable[[str], Dict[str, str]],
    ) -> Dict[str, Any]:
        """Fetch and normalize the local Herdr host snapshot."""
        status_payload, agent_payload, pane_payload, workspace_payload, tab_payload, worktree_payload = await asyncio.gather(
            self.run_json(["status", "--json"]),
            self.run_json(["agent", "list"]),
            self.run_json(["pane", "list"]),
            self.run_json(["workspace", "list"]),
            self.run_json(["tab", "list"]),
            self.run_json(["worktree", "list"]),
        )
        host_key = self.normalize_host_key(local_host)
        local_connection_key = normalize_connection_key(f"local@{host_key}")
        generations = self.generations_snapshot()
        payloads = [
            status_payload,
            agent_payload,
            pane_payload,
            workspace_payload,
            tab_payload,
            worktree_payload,
        ]
        snapshot = {
            "success": bool(status_payload.get("success", False)),
            "herdr_generation": generations["local_herdr_generation"],
            "local_herdr_generation": generations["local_herdr_generation"],
            "remote_herdr_generation": generations["remote_herdr_generation"],
            "status": status_payload,
            "agents": self.annotate_rows(
                self.result_array(agent_payload, "agents"),
                host=host_key,
                execution_mode="local",
                connection_key=local_connection_key,
                normalize_connection_key=normalize_connection_key,
            ),
            "panes": self.annotate_rows(
                self.result_array(pane_payload, "panes"),
                host=host_key,
                execution_mode="local",
                connection_key=local_connection_key,
                normalize_connection_key=normalize_connection_key,
            ),
            "workspaces": self.annotate_rows(
                self.result_array(workspace_payload, "workspaces"),
                host=host_key,
                execution_mode="local",
                connection_key=local_connection_key,
                normalize_connection_key=normalize_connection_key,
            ),
            "tabs": self.annotate_rows(
                self.result_array(tab_payload, "tabs"),
                host=host_key,
                execution_mode="local",
                connection_key=local_connection_key,
                normalize_connection_key=normalize_connection_key,
            ),
            "worktrees": self.annotate_rows(
                self.worktree_result_array(worktree_payload),
                host=host_key,
                execution_mode="local",
                connection_key=local_connection_key,
                normalize_connection_key=normalize_connection_key,
            ),
            "errors": [
                {
                    "command": payload.get("command"),
                    "error": payload.get("error") or payload.get("stderr") or payload.get("stdout"),
                    "returncode": payload.get("returncode"),
                }
                for payload in payloads
                if not bool(payload.get("success", False))
            ],
        }
        for key, payload in (
            ("agents", agent_payload),
            ("panes", pane_payload),
            ("workspaces", workspace_payload),
            ("tabs", tab_payload),
            ("worktrees", worktree_payload),
        ):
            snapshot[key] = self._local_collection_with_fallback(
                key,
                payload,
                snapshot[key],
                herdr_available=snapshot["success"],
                now=time.monotonic(),
            )

        def enrich() -> None:
            snapshot["sessions"] = self.normalize_sessions(
                snapshot,
                local_host=host_key,
                normalize_connection_key=normalize_connection_key,
                project_for_cwd=project_for_cwd,
            )
            self.prewarm_space_git_metadata(
                snapshot,
                normalize_connection_key=normalize_connection_key,
            )

        # Git enrichment forks bounded git subprocesses; keep it off the loop.
        await asyncio.to_thread(enrich)
        if bool(agent_payload.get("success", False)) and bool(pane_payload.get("success", False)):
            self.reconcile_status_subscriptions(
                self.pane_ids_from_rows(snapshot.get("panes"))
                + self.pane_ids_from_rows(snapshot.get("agents"))
            )
        return snapshot

    async def proxy_snapshot(
        self,
        params: Optional[Dict[str, Any]] = None,
        *,
        local_host: Optional[str] = None,
        normalize_connection_key: Optional[Callable[[str], str]] = None,
        project_for_cwd: Optional[Callable[[str], Dict[str, str]]] = None,
    ) -> Dict[str, Any]:
        """Return a local-only compact snapshot for remote i3pm Herdr proxy clients."""
        resolved_local_host = local_host or self.configured_local_host()
        resolved_normalize_connection_key = normalize_connection_key or self._normalize_connection_key
        resolved_project_for_cwd = project_for_cwd or self.configured_project_for_cwd()
        snapshot = await self.local_snapshot(
            local_host=resolved_local_host,
            normalize_connection_key=resolved_normalize_connection_key,
            project_for_cwd=resolved_project_for_cwd,
        )
        snapshot.update({
            "schema_version": "i3pm.herdr_proxy.v1",
            "protocol_version": 1,
            "proxy_host": self.normalize_host_key(resolved_local_host),
            "generated_at": int(time.time()),
            "refresh": bool((params or {}).get("refresh", False)),
        })
        return snapshot

    async def proxy_pane_focus(
        self,
        params: Dict[str, Any],
        *,
        local_host: Optional[str] = None,
    ) -> Dict[str, Any]:
        """Focus a local Herdr pane for remote proxy clients."""
        resolved_local_host = local_host or self.configured_local_host()
        result = await self.pane_focus(params)
        result["schema_version"] = "i3pm.herdr_proxy.v1"
        result["protocol_version"] = 1
        result["proxy_host"] = self.normalize_host_key(resolved_local_host)
        return result

    async def snapshot(
        self,
        params: Optional[Dict[str, Any]] = None,
        *,
        remote_targets: Optional[List[Dict[str, str]]] = None,
        local_host: Optional[str] = None,
        normalize_connection_key: Optional[Callable[[str], str]] = None,
        project_for_cwd: Optional[Callable[[str], Dict[str, str]]] = None,
    ) -> Dict[str, Any]:
        """Return local Herdr state merged with configured remote hosts."""
        params = params or {}
        resolved_remote_targets = remote_targets if remote_targets is not None else self.configured_remote_targets()
        resolved_local_host = local_host or self.configured_local_host()
        resolved_normalize_connection_key = normalize_connection_key or self._normalize_connection_key
        resolved_project_for_cwd = project_for_cwd or self.configured_project_for_cwd()
        use_cache = not bool(params.get("refresh", False))
        if use_cache:
            cached_snapshot = self.cached_snapshot(
                now=time.time(),
                has_remote_targets=bool(resolved_remote_targets),
            )
            if cached_snapshot is not None:
                return cached_snapshot

        async with self.snapshot_build_lock:
            # Another caller may have finished a build while this one awaited.
            if use_cache:
                cached_snapshot = self.cached_snapshot(
                    now=time.time(),
                    has_remote_targets=bool(resolved_remote_targets),
                )
                if cached_snapshot is not None:
                    return cached_snapshot
            return await self._build_snapshot(
                remote_targets=resolved_remote_targets,
                local_host=resolved_local_host,
                normalize_connection_key=resolved_normalize_connection_key,
                project_for_cwd=resolved_project_for_cwd,
            )

    async def _build_snapshot(
        self,
        *,
        remote_targets: List[Dict[str, str]],
        local_host: str,
        normalize_connection_key: Callable[[str], str],
        project_for_cwd: Callable[[str], Dict[str, str]],
    ) -> Dict[str, Any]:
        """Build and cache one merged Herdr snapshot (caller holds the lock)."""
        build_generation = self.herdr_event_generation
        now = time.time()

        snapshot = await self.local_snapshot(
            local_host=local_host,
            normalize_connection_key=normalize_connection_key,
            project_for_cwd=project_for_cwd,
        )

        remote_snapshots = await asyncio.gather(
            *(
                self.remote_snapshot(
                    target,
                    local_host=local_host,
                    normalize_connection_key=normalize_connection_key,
                    project_for_cwd=project_for_cwd,
                )
                for target in remote_targets
            ),
            return_exceptions=True,
        )

        normalized_remote_snapshots: List[Dict[str, Any]] = []
        for index, remote_snapshot in enumerate(remote_snapshots):
            target = remote_targets[index]
            if isinstance(remote_snapshot, Exception):
                error_entry = {
                    "remote": True,
                    "host": str(target.get("host") or "").strip(),
                    "ssh_target": str(target.get("ssh_target") or "").strip(),
                    "connection_key": str(target.get("connection_key") or "").strip(),
                    "command": [
                        "ssh",
                        str(target.get("ssh_target") or "").strip(),
                        "i3pm",
                        "herdr-proxy",
                        "snapshot",
                        "--json",
                    ],
                    "error": str(remote_snapshot),
                    "returncode": None,
                }
                snapshot["errors"].append(error_entry)
                normalized_remote_snapshots.append({
                    "success": False,
                    "remote": True,
                    "host": error_entry["host"],
                    "ssh_target": error_entry["ssh_target"],
                    "connection_key": error_entry["connection_key"],
                    "herdr_generation": self.remote_generation_for(error_entry["host"]),
                    "errors": [error_entry],
                    "sessions": [],
                })
                continue
            if not isinstance(remote_snapshot, dict):
                continue
            normalized_remote_snapshots.append(remote_snapshot)
            snapshot["agents"].extend(remote_snapshot.get("agents", []) or [])
            snapshot["panes"].extend(remote_snapshot.get("panes", []) or [])
            snapshot["workspaces"].extend(remote_snapshot.get("workspaces", []) or [])
            snapshot["tabs"].extend(remote_snapshot.get("tabs", []) or [])
            snapshot["worktrees"].extend(remote_snapshot.get("worktrees", []) or [])
            snapshot["sessions"].extend([
                session for session in remote_snapshot.get("sessions", []) or []
                if isinstance(session, dict)
            ])
            snapshot["errors"].extend(remote_snapshot.get("errors", []) or [])

        snapshot["remote_targets"] = remote_targets
        snapshot["remote_snapshots"] = normalized_remote_snapshots
        snapshot["remote_herdr_generation"] = self.remote_generations_snapshot()
        snapshot["remote_errors"] = [
            error for error in snapshot.get("errors", [])
            if isinstance(error, dict) and bool(error.get("remote", False))
        ]
        snapshot["sessions"].sort(key=lambda item: (
            not bool(item.get("focused", False)),
            0 if bool(item.get("is_current_host", False)) else 1,
            str(item.get("herdr_host") or ""),
            str(item.get("project_name") or ""),
            str(item.get("agent") or ""),
            str(item.get("pane_id") or ""),
        ))
        if self.herdr_event_generation != build_generation:
            # Herdr events landed mid-build, so this data may already be one
            # event behind. Cache it only for the short TTL: discarding it
            # outright would make every read during an event burst pay a full
            # rebuild, while a normal TTL would serve it over the events.
            return self.store_snapshot(snapshot, now=now, provisional=True)
        return self.store_snapshot(snapshot, now=now)

    async def _resolve_pane_tab_id(self, pane_id: str) -> str:
        """Resolve a pane's tab_id via the Herdr socket (CLI fallback)."""
        info = await self.run_socket_json(
            method="pane.get",
            params={"pane_id": pane_id},
        )
        if bool(info.get("transport_error", False)):
            info = await self.run_json(["pane", "get", pane_id])
        result = info.get("result") if isinstance(info, dict) else None
        pane = result.get("pane") if isinstance(result, dict) else None
        if not isinstance(pane, dict):
            return ""
        return str(pane.get("tab_id") or "").strip()

    async def _focus_pane_via_tab(self, pane_id: str) -> Optional[Dict[str, Any]]:
        """Focus a pane's tab as an agent-independent fallback for pane_focus.

        ``agent.focus`` only resolves panes that Herdr currently binds to an
        agent, so a pane whose agent has gone ``unknown`` (exited/restarted)
        reports ``agent_not_found`` and the click is silently swallowed.
        ``tab.focus`` switches to the pane's tab regardless of agent state.
        Returns ``None`` when the tab_id can't be resolved so the caller keeps
        the original ``agent.focus`` failure.
        """
        tab_id = await self._resolve_pane_tab_id(pane_id)
        if not tab_id:
            return None
        result = await self.run_socket_json(
            method="tab.focus",
            params={"tab_id": tab_id},
        )
        if bool(result.get("transport_error", False)):
            result = await self.run_json(["tab", "focus", tab_id])
        return result

    async def pane_focus(
        self,
        params: Dict[str, Any],
        *,
        launch_open: Optional[Callable[[Dict[str, Any]], Awaitable[Dict[str, Any]]]] = None,
    ) -> Dict[str, Any]:
        """Focus a local Herdr pane, raise its Ghostty window, invalidate state.

        Prefers ``agent.focus`` for precise pane targeting, but falls back to
        ``tab.focus`` when the pane has no live agent binding so a row whose
        agent has gone idle/unknown still reliably switches.
        """
        pane_id = str(params.get("pane_id") or "").strip()
        if not pane_id:
            raise ValueError("pane_id is required")
        raise_task = (
            asyncio.create_task(self._raise_herdr_window(
                self.herdr_local_app_name(),
                launch_open,
                intent_epoch=int(params.get("__intent_epoch") or 0),
            ))
            if launch_open is not None
            else None
        )
        result = await self.run_socket_json(
            method="agent.focus",
            params={"target": pane_id},
        )
        if bool(result.get("transport_error", False)):
            result = await self.run_json(["agent", "focus", pane_id])
        focus_via = "agent"
        if not bool(result.get("success", False)):
            tab_result = await self._focus_pane_via_tab(pane_id)
            if tab_result is not None:
                focus_via = "tab"
                result = tab_result
        if bool(result.get("success", False)):
            self.bump_local_generation()
            self.invalidate_snapshot_cache()
        launch_result = await raise_task if raise_task is not None else {}
        return {
            "success": bool(result.get("success", False)),
            "pane_id": pane_id,
            "focus_via": focus_via,
            "herdr": result,
            "launch": launch_result,
        }

    async def pane_close(self, params: Dict[str, Any]) -> Dict[str, Any]:
        """Close a local Herdr pane and invalidate local Herdr state."""
        pane_id = str(params.get("pane_id") or "").strip()
        if not pane_id:
            raise ValueError("pane_id is required")
        result = await self.run_socket_json(
            method="pane.close",
            params={"pane_id": pane_id},
        )
        if bool(result.get("transport_error", False)):
            result = await self.run_json(["pane", "close", pane_id])
        if bool(result.get("success", False)):
            self.bump_local_generation()
        self.invalidate_snapshot_cache()
        return {"success": bool(result.get("success", False)), "pane_id": pane_id, "herdr": result}

    async def workspace_focus(
        self,
        params: Dict[str, Any],
        *,
        launch_open: Optional[Callable[[Dict[str, Any]], Awaitable[Dict[str, Any]]]] = None,
    ) -> Dict[str, Any]:
        """Focus a local Herdr workspace, raise its Ghostty window, invalidate state."""
        workspace_id = str(params.get("workspace_id") or "").strip()
        if not workspace_id:
            raise ValueError("workspace_id is required")
        raise_task = (
            asyncio.create_task(self._raise_herdr_window(
                self.herdr_local_app_name(),
                launch_open,
                intent_epoch=int(params.get("__intent_epoch") or 0),
            ))
            if launch_open is not None
            else None
        )
        result = await self.run_socket_json(
            method="workspace.focus",
            params={"workspace_id": workspace_id},
        )
        if bool(result.get("transport_error", False)):
            result = await self.run_json(["workspace", "focus", workspace_id])
        if bool(result.get("success", False)):
            self.bump_local_generation()
            self.invalidate_snapshot_cache()
        launch_result = await raise_task if raise_task is not None else {}
        return {
            "success": bool(result.get("success", False)),
            "workspace_id": workspace_id,
            "herdr": result,
            "launch": launch_result,
        }

    async def tab_focus(
        self,
        params: Dict[str, Any],
        *,
        launch_open: Optional[Callable[[Dict[str, Any]], Awaitable[Dict[str, Any]]]] = None,
    ) -> Dict[str, Any]:
        """Focus a local Herdr tab, raise its Ghostty window, invalidate state."""
        tab_id = str(params.get("tab_id") or "").strip()
        if not tab_id:
            raise ValueError("tab_id is required")
        raise_task = (
            asyncio.create_task(self._raise_herdr_window(
                self.herdr_local_app_name(),
                launch_open,
                intent_epoch=int(params.get("__intent_epoch") or 0),
            ))
            if launch_open is not None
            else None
        )
        result = await self.run_socket_json(
            method="tab.focus",
            params={"tab_id": tab_id},
        )
        if bool(result.get("transport_error", False)):
            result = await self.run_json(["tab", "focus", tab_id])
        if bool(result.get("success", False)):
            self.bump_local_generation()
            self.invalidate_snapshot_cache()
        launch_result = await raise_task if raise_task is not None else {}
        return {
            "success": bool(result.get("success", False)),
            "tab_id": tab_id,
            "herdr": result,
            "launch": launch_result,
        }

    async def remote_pane_focus(
        self,
        params: Dict[str, Any],
        *,
        targets: Optional[List[Dict[str, str]]] = None,
        parse_remote_target: Optional[Callable[[str], Tuple[str, str, int]]] = None,
        normalize_connection_key: Optional[Callable[[str], str]] = None,
        launch_open: Callable[[Dict[str, Any]], Awaitable[Dict[str, Any]]],
        set_focus_overrides: Callable[..., None],
    ) -> Dict[str, Any]:
        """Focus a remote Herdr pane and reuse the configured local Herdr app."""
        resolved_targets = targets if targets is not None else self.configured_remote_targets()
        normalize_key = normalize_connection_key or self._normalize_connection_key
        pane_id = str(params.get("pane_id") or "").strip()
        if not pane_id:
            raise ValueError("pane_id is required")

        target = self.resolve_remote_action_target(
            params,
            targets=resolved_targets,
            parse_remote_target=parse_remote_target,
            normalize_connection_key=normalize_key,
        )
        # Raise the Ghostty window attached to THIS remote host (e.g. herdr-ryzen),
        # not the generic local herdr window — so the panel jumps to the correct
        # instance. Falls back to the row-supplied app_name, then plain "herdr".
        remote_app_name = (
            self.herdr_remote_app_name(str(target.get("host") or ""))
            or str(params.get("app_name") or "").strip()
            or "herdr"
        )
        # Defensive: _raise_herdr_window swallows a missing-app RuntimeError (the
        # generic herdr-<host> name may have no registered app for an arbitrary
        # remote target) so the remote pane focus itself still succeeds.
        launch_task = asyncio.create_task(self._raise_herdr_window(
            remote_app_name,
            launch_open,
            intent_epoch=int(params.get("__intent_epoch") or 0),
        ))
        focus_result = await self.run_proxy_json(
            target,
            ["focus", pane_id, "--json"],
            timeout=HERDR_PROXY_ACTION_TIMEOUT,
        )
        if bool(focus_result.get("success", False)):
            self.bump_remote_generation(target.get("host"))
            cache_result = self.apply_remote_focus_cache(
                target=target,
                pane_id=pane_id,
                normalize_connection_key=normalize_key,
                now=time.time(),
            )
            focused_session_key = str(cache_result.get("focused_session_key") or "").strip()
            if not focused_session_key:
                focused_session_key = self.session_key(
                    {"pane_id": pane_id},
                    self.normalize_host_key(target.get("host") or target.get("ssh_target")),
                )
            if focused_session_key:
                set_focus_overrides(
                    session_key=focused_session_key,
                    window_id=0,
                    connection_key=str(
                        cache_result.get("connection_key")
                        or target.get("connection_key")
                        or ""
                    ).strip(),
                )
                await self._notify_state_change("focus_changed")

        launch_result = await launch_task
        await self._notify_state_change("ai_session_herdr_changed")

        return {
            "success": bool(focus_result.get("success", False)) and bool(launch_result.get("success", False)),
            "pane_id": pane_id,
            "host": str(target.get("host") or "").strip(),
            "ssh_target": str(target.get("ssh_target") or "").strip(),
            "connection_key": str(target.get("connection_key") or "").strip(),
            "herdr": focus_result,
            "launch": launch_result,
        }

    async def remote_window_focus(
        self,
        params: Dict[str, Any],
        *,
        launch_open: Callable[[Dict[str, Any]], Awaitable[Dict[str, Any]]],
    ) -> Dict[str, Any]:
        """Raise the local Ghostty window hosting a remote host's Herdr (the
        per-host herdr-<host> app) WITHOUT focusing a specific remote pane.

        Used by remote workspace/space rows: the i3pm herdr proxy only exposes
        pane focus, so a remote *workspace* can't be precisely switched from here,
        but the row should still be clickable and bring the ryzen Herdr window
        forward. Precise pane focus stays on remote agent (session) rows.
        """
        host = str(params.get("host") or params.get("herdr_host") or "").strip()
        app_name = (
            str(params.get("app_name") or "").strip()
            or self.herdr_remote_app_name(host)
        )
        launch_result = await self._raise_herdr_window(
            app_name,
            launch_open,
            intent_epoch=int(params.get("__intent_epoch") or 0),
        )
        return {
            "success": bool((launch_result or {}).get("success", True)),
            "host": host,
            "app_name": app_name,
            "launch": launch_result,
        }

    def build_spaces(
        self,
        herdr_snapshot: Dict[str, Any],
        sessions: List[Dict[str, Any]],
        *,
        local_host: Optional[str] = None,
        normalize_connection_key: Optional[Callable[[str], str]] = None,
    ) -> List[Dict[str, Any]]:
        """Build Herdr workspace/project rows for the persistent sidebar."""
        resolved_normalize_connection_key = normalize_connection_key or self._normalize_connection_key
        local_host = self.normalize_host_key(local_host or self.configured_local_host())
        spaces: Dict[str, Dict[str, Any]] = {}

        def host_key_for(item: Dict[str, Any]) -> str:
            return str(
                item.get("herdr_host")
                or item.get("host_name")
                or item.get("host")
                or local_host
            ).strip().lower() or local_host

        def workspace_id_for(item: Dict[str, Any]) -> str:
            return str(
                item.get("workspace_id")
                or item.get("workspace")
                or item.get("id")
                or ""
            ).strip()

        def text_field(item: Dict[str, Any], *keys: str) -> str:
            for key in keys:
                value = str(item.get(key) or "").strip()
                if value:
                    return value
            return ""

        def bool_field(item: Dict[str, Any], *keys: str) -> bool:
            for key in keys:
                if key in item:
                    return bool(item.get(key, False))
            return False

        def int_field(item: Dict[str, Any], *keys: str) -> int:
            for key in keys:
                value = item.get(key)
                if value is None:
                    continue
                try:
                    return int(value)
                except (TypeError, ValueError):
                    continue
            return 0

        def copy_git_fields(target: Dict[str, Any], source: Dict[str, Any], *, prefer: bool = False) -> None:
            for field in HERDR_GIT_SPACE_FIELDS:
                if field not in source:
                    continue
                value = source.get(field)
                if value in (None, ""):
                    continue
                if prefer or target.get(field) in (None, ""):
                    target[field] = copy.deepcopy(value)

        def worktree_metadata_for(item: Dict[str, Any]) -> Dict[str, Any]:
            is_remote = bool(item.get("is_remote_herdr", False)) or str(item.get("execution_mode") or "") == "ssh"
            ssh_target = text_field(item, "ssh_target", "remote_target") if is_remote else ""
            nested = item.get("worktree")
            if not isinstance(nested, dict):
                nested = {}

            effective_cwd = (
                self.effective_cwd(item, ssh_target=ssh_target)
                if self.space_needs_local_git_probe(item)
                else ""
            )
            computed = self.git_space_metadata(
                effective_cwd,
                normalize_connection_key=resolved_normalize_connection_key,
            ) if effective_cwd else {}
            merged = dict(computed)
            merged.update(nested)
            for key in [
                "repo_key",
                "repoKey",
                "repo_name",
                "repoName",
                "repo_root",
                "repoRoot",
                "checkout_path",
                "checkoutPath",
                "is_linked_worktree",
                "isLinkedWorktree",
                "branch",
                "branch_label",
                "branchLabel",
                "path",
                "workspace_id",
            ]:
                if key in item:
                    merged[key] = item.get(key)

            checkout_path = text_field(
                merged,
                "checkout_path",
                "checkoutPath",
                "path",
                "worktree_path",
                "worktreePath",
            )
            metadata = {
                "repo_key": text_field(merged, "repo_key", "repoKey", "repository_key", "repositoryKey"),
                "repo_name": text_field(merged, "repo_name", "repoName", "repository", "repository_name"),
                "repo_root": text_field(merged, "repo_root", "repoRoot", "root", "repository_root"),
                "checkout_path": checkout_path,
                "is_linked_worktree": bool_field(merged, "is_linked_worktree", "isLinkedWorktree", "linked", "is_linked"),
                "branch_label": text_field(merged, "branch_label", "branchLabel", "branch"),
            }
            copy_git_fields(metadata, merged, prefer=True)
            return metadata

        def workspace_label_for(item: Dict[str, Any], workspace_id: str) -> str:
            label = str(
                item.get("label")
                or item.get("name")
                or item.get("title")
                or item.get("workspace_name")
                or ""
            ).strip()
            return label or workspace_id or "Workspace"

        def worktree_enrichment_index() -> Dict[Tuple[str, str], Dict[str, Any]]:
            index: Dict[Tuple[str, str], Dict[str, Any]] = {}
            for raw in herdr_snapshot.get("worktrees", []) or []:
                if not isinstance(raw, dict):
                    continue
                host_key = host_key_for(raw)
                workspace_id = workspace_id_for(raw)
                metadata = worktree_metadata_for(raw)
                branch_label = text_field(raw, "branch_label", "branchLabel", "branch") or metadata["branch_label"]
                enriched = {**metadata, "branch_label": branch_label}
                for key in [
                    workspace_id,
                    metadata["checkout_path"],
                    f"{metadata['repo_key']}::{metadata['checkout_path']}",
                    f"{metadata['repo_key']}::{branch_label}",
                ]:
                    normalized_key = str(key or "").strip()
                    if normalized_key:
                        index[(host_key, normalized_key)] = enriched
            return index

        worktree_index = worktree_enrichment_index()

        def enrich_worktree(host_key: str, workspace_id: str, metadata: Dict[str, Any]) -> Dict[str, Any]:
            enriched = dict(metadata)
            for key in [
                workspace_id,
                metadata.get("checkout_path", ""),
                f"{metadata.get('repo_key', '')}::{metadata.get('checkout_path', '')}",
                f"{metadata.get('repo_key', '')}::{metadata.get('branch_label', '')}",
            ]:
                candidate = worktree_index.get((host_key, str(key or "").strip()))
                if not candidate:
                    continue
                for field, value in candidate.items():
                    if value and not enriched.get(field):
                        enriched[field] = value
            return enriched

        def ensure_space(
            *,
            host_key: str,
            workspace_id: str,
            label: str,
            execution_mode: str,
            is_current_host: bool,
            focused: bool = False,
            focus_target: Optional[Dict[str, Any]] = None,
            label_source: str = "fallback",
            workspace_number: int = 0,
            active_tab_id: str = "",
            worktree_metadata: Optional[Dict[str, Any]] = None,
        ) -> Dict[str, Any]:
            normalized_workspace = workspace_id or "unknown"
            space_key = f"herdr:{host_key}:workspace:{normalized_workspace}"
            metadata = worktree_metadata or {}
            existing = spaces.get(space_key)
            if existing is None:
                existing = {
                    "space_key": space_key,
                    "host_key": host_key,
                    "host_label": host_key,
                    "workspace_id": workspace_id,
                    "workspace_number": int(workspace_number or 0),
                    "active_tab_id": str(active_tab_id or "").strip(),
                    "label": label,
                    "focused": bool(focused),
                    "agent_status": "unknown",
                    "agent_status_state": "unknown",
                    "agent_count": 0,
                    "pane_count": 0,
                    "tab_count": 0,
                    "project_name": "global",
                    "execution_mode": execution_mode,
                    "is_current_host": bool(is_current_host),
                    "group_key": "",
                    "repo_key": str(metadata.get("repo_key") or "").strip(),
                    "repo_name": str(metadata.get("repo_name") or "").strip(),
                    "repo_root": str(metadata.get("repo_root") or "").strip(),
                    "checkout_path": str(metadata.get("checkout_path") or "").strip(),
                    "is_linked_worktree": bool(metadata.get("is_linked_worktree", False)),
                    "is_group_parent": False,
                    "group_member_count": 1,
                    "branch_label": str(metadata.get("branch_label") or "").strip(),
                    "_label_source": label_source,
                }
                copy_git_fields(existing, metadata, prefer=True)
                if focus_target:
                    existing["focus_target"] = focus_target
                spaces[space_key] = existing
            else:
                existing["focused"] = bool(existing.get("focused", False)) or bool(focused)
                existing_label_source = str(existing.get("_label_source") or "fallback")
                label_is_workspace = label_source == "workspace"
                existing_is_workspace = existing_label_source == "workspace"
                if label and (
                    not str(existing.get("label") or "").strip()
                    or (label_is_workspace and not existing_is_workspace)
                ):
                    existing["label"] = label
                    existing["_label_source"] = label_source
                if focus_target and not existing.get("focus_target"):
                    existing["focus_target"] = focus_target
                if workspace_number and not int(existing.get("workspace_number") or 0):
                    existing["workspace_number"] = int(workspace_number)
                if active_tab_id and not str(existing.get("active_tab_id") or "").strip():
                    existing["active_tab_id"] = active_tab_id
                for key in ["repo_key", "repo_name", "repo_root", "checkout_path", "branch_label"]:
                    value = str(metadata.get(key) or "").strip()
                    if value and not str(existing.get(key) or "").strip():
                        existing[key] = value
                if metadata.get("is_linked_worktree"):
                    existing["is_linked_worktree"] = True
                copy_git_fields(existing, metadata)
            return existing

        workspaces = [
            item for item in herdr_snapshot.get("workspaces", []) or []
            if isinstance(item, dict)
        ]
        for workspace in workspaces:
            host_key = host_key_for(workspace)
            workspace_id = workspace_id_for(workspace)
            is_remote = bool(workspace.get("is_remote_herdr", False))
            execution_mode = str(workspace.get("execution_mode") or ("ssh" if is_remote else "local")).strip() or "local"
            focus_target = None
            if workspace_id and not is_remote:
                focus_target = {
                    "method": "herdr.workspace.focus",
                    "params": {"workspace_id": workspace_id},
                }
            elif is_remote:
                # Remote workspaces can't be precisely switched from here (the
                # proxy only exposes pane focus), but make the row clickable by
                # raising the per-host Herdr window (e.g. the com.herdr.ryzen
                # Ghostty window). Precise pane focus stays on remote agent rows.
                focus_target = {
                    "method": "herdr.remote.window.focus",
                    "params": {
                        "host": host_key,
                        "app_name": self.herdr_remote_app_name(host_key),
                    },
                }
            metadata = enrich_worktree(host_key, workspace_id, worktree_metadata_for(workspace))
            ensure_space(
                host_key=host_key,
                workspace_id=workspace_id,
                label=workspace_label_for(workspace, workspace_id),
                execution_mode=execution_mode,
                is_current_host=not is_remote,
                focused=bool(workspace.get("focused", False)),
                focus_target=focus_target,
                label_source="workspace",
                workspace_number=int_field(workspace, "workspace_number", "number", "index"),
                active_tab_id=text_field(workspace, "active_tab_id", "activeTabId", "current_tab_id", "focused_tab_id"),
                worktree_metadata=metadata,
            )

        herdr_sessions = [
            session for session in sessions
            if isinstance(session, dict)
            and (
                str(session.get("source") or "").strip() == "herdr"
                or str(session.get("pane_id") or "").strip()
            )
        ]
        for session in herdr_sessions:
            host_key = host_key_for(session)
            workspace_id = workspace_id_for(session)
            project_name = str(session.get("project_name") or session.get("project") or "global").strip() or "global"
            label = project_name.rsplit("/", 1)[-1] if project_name != "global" else workspace_id or "Workspace"
            is_remote = bool(session.get("is_remote_herdr", False))
            metadata = enrich_worktree(host_key, workspace_id, worktree_metadata_for(session))
            space = ensure_space(
                host_key=host_key,
                workspace_id=workspace_id,
                label=label,
                execution_mode=str(session.get("execution_mode") or ("ssh" if is_remote else "local")).strip() or "local",
                is_current_host=bool(session.get("is_current_host", not is_remote)),
                focused=bool(session.get("focused", False)),
                label_source="session",
                worktree_metadata=metadata,
            )
            current_status = str(space.get("agent_status_state") or space.get("agent_status") or "unknown").strip()
            candidate_status = str(session.get("agent_status") or "unknown").strip() or "unknown"
            candidate_status_state = self.agent_status_state(session.get("agent_status_state") or candidate_status)
            if self.agent_status_rank(candidate_status_state) > self.agent_status_rank(current_status):
                space["agent_status"] = candidate_status
                space["agent_status_state"] = candidate_status_state
            copy_git_fields(space, session, prefer=bool(session.get("focused", False)))
            if bool(session.get("focused", False)) or str(space.get("project_name") or "global") == "global":
                space["project_name"] = project_name

        for space in spaces.values():
            host_key = str(space.get("host_key") or "").strip().lower()
            workspace_id = str(space.get("workspace_id") or "").strip()

            matching_sessions = [
                session for session in herdr_sessions
                if host_key_for(session) == host_key and workspace_id_for(session) == workspace_id
            ]
            matching_panes = [
                pane for pane in herdr_snapshot.get("panes", []) or []
                if isinstance(pane, dict)
                and host_key_for(pane) == host_key
                and workspace_id_for(pane) == workspace_id
            ]
            matching_tabs = [
                tab for tab in herdr_snapshot.get("tabs", []) or []
                if isinstance(tab, dict)
                and host_key_for(tab) == host_key
                and workspace_id_for(tab) == workspace_id
            ]
            matching_agents = [
                agent for agent in herdr_snapshot.get("agents", []) or []
                if isinstance(agent, dict)
                and host_key_for(agent) == host_key
                and workspace_id_for(agent) == workspace_id
            ]

            space["agent_count"] = max(len(matching_sessions), len(matching_agents))
            space["pane_count"] = len(matching_panes)
            space["tab_count"] = len(matching_tabs)

            if not str(space.get("checkout_path") or "").strip():
                # Herdr workspace rows carry no cwd of their own, and a pane
                # with no agent never becomes a session row, so a space whose
                # panes are all agentless ended up with empty repo/branch/
                # checkout even though its panes sat in a real worktree
                # (verified live on the workflow-builder space). The panes do
                # carry cwd/foreground_cwd; adopt the first one that resolves.
                # prewarm_space_git_metadata warms these exact cwds off the
                # event loop, so this stays a cache read here.
                for pane in matching_panes:
                    pane_metadata = enrich_worktree(
                        host_key,
                        workspace_id,
                        worktree_metadata_for(pane),
                    )
                    if not str(pane_metadata.get("checkout_path") or "").strip():
                        continue
                    for key in ["repo_key", "repo_name", "repo_root", "checkout_path", "branch_label"]:
                        value = str(pane_metadata.get(key) or "").strip()
                        if value and not str(space.get(key) or "").strip():
                            space[key] = value
                    if pane_metadata.get("is_linked_worktree"):
                        space["is_linked_worktree"] = True
                    copy_git_fields(space, pane_metadata)
                    break

            if str(space.get("project_name") or "").strip() in ("", "global"):
                # No agent session means nothing named this space, but its own
                # git metadata composes the identical identity a session would
                # have carried — so an agentless space in a real checkout stops
                # reading 'global'.
                space["project_name"] = self.project_identity_from_git_metadata(space)["project_name"]

        # Show ALL herdr workspaces in the panel (local + remote, agent or idle).
        # Previously, as soon as ANY space had an agent this collapsed the list to
        # only agent spaces (+ their repo-group siblings) and dropped every idle
        # workspace — so the moment a single remote (ryzen) agent appeared, all of
        # the local-host spaces vanished from the panel. We intentionally keep the
        # full set so every workspace stays listed.

        group_counts: Dict[str, int] = {}
        group_has_parent: Dict[str, bool] = {}
        group_has_child: Dict[str, bool] = {}
        for space in spaces.values():
            repo_key = str(space.get("repo_key") or "").strip()
            checkout_path = str(space.get("checkout_path") or "").strip()
            if not repo_key or not checkout_path:
                continue
            candidate_group = f"{space.get('host_key')}:{repo_key}"
            group_counts[candidate_group] = group_counts.get(candidate_group, 0) + 1
            if bool(space.get("is_linked_worktree", False)):
                group_has_child[candidate_group] = True
            else:
                group_has_parent[candidate_group] = True

        for space in spaces.values():
            repo_key = str(space.get("repo_key") or "").strip()
            checkout_path = str(space.get("checkout_path") or "").strip()
            candidate_group = f"{space.get('host_key')}:{repo_key}" if repo_key and checkout_path else ""
            if (
                candidate_group
                and group_counts.get(candidate_group, 0) > 1
                and group_has_parent.get(candidate_group, False)
                and group_has_child.get(candidate_group, False)
            ):
                space["group_key"] = candidate_group
                space["group_member_count"] = group_counts[candidate_group]
                space["is_group_parent"] = not bool(space.get("is_linked_worktree", False))
            else:
                space["group_key"] = ""
                space["group_member_count"] = 1
                space["is_group_parent"] = False

        focused_session_space_keys = []
        for session in herdr_sessions:
            if not bool(session.get("focused", False)):
                continue
            host_key = host_key_for(session)
            workspace_id = workspace_id_for(session)
            normalized_workspace = workspace_id or "unknown"
            focused_session_space_keys.append(f"herdr:{host_key}:workspace:{normalized_workspace}")

        # Prefer a LOCAL focused session's space before any remote one. A remote
        # host independently reports focused=True for its own active pane, and the
        # primary selection must not let that override this host's focus (it used
        # to depend implicitly on upstream session sort order). Fall back to the
        # first remote focused session, then to any focused space (local-first).
        candidate_session_spaces = [
            space_key for space_key in focused_session_space_keys if space_key in spaces
        ]
        selected_focused_space = next(
            (
                space_key for space_key in candidate_session_spaces
                if bool(spaces.get(space_key, {}).get("is_current_host", False))
            ),
            next(iter(candidate_session_spaces), None),
        )
        if selected_focused_space is None:
            focused_spaces = [
                str(space.get("space_key") or "")
                for space in spaces.values()
                if bool(space.get("focused", False))
            ]
            selected_focused_space = next(
                (
                    space_key for space_key in focused_spaces
                    if bool(spaces.get(space_key, {}).get("is_current_host", False))
                ),
                focused_spaces[0] if focused_spaces else None,
            )

        for space in spaces.values():
            space["focused"] = (
                bool(selected_focused_space)
                and str(space.get("space_key") or "") == selected_focused_space
            )
            space.pop("_label_source", None)

        return sorted(spaces.values(), key=lambda item: (
            not bool(item.get("focused", False)),
            0 if bool(item.get("is_current_host", False)) else 1,
            str(item.get("host_key") or ""),
            str(item.get("group_key") or str(item.get("space_key") or "")),
            1 if bool(item.get("is_linked_worktree", False)) else 0,
            str(item.get("label") or ""),
            str(item.get("workspace_id") or ""),
        ))


    @staticmethod
    def ssh_command_prefix(ssh_target: str) -> List[str]:
        """Return the deterministic SSH transport prefix for remote Herdr calls."""
        raw = ssh_target.strip()
        if raw.startswith("ssh://"):
            raw = raw[6:]
        user_part = ""
        host_port = raw
        if "@" in raw:
            user_part, host_port = raw.split("@", 1)
        host = host_port
        port = None
        if ":" in host_port:
            host, port_text = host_port.rsplit(":", 1)
            try:
                port = int(port_text)
            except ValueError:
                pass
        destination = f"{user_part}@{host}" if user_part else host

        cmd = [
            "ssh",
            "-o", "BatchMode=yes",
            "-o", "Compression=yes",
            # Interactive remote pane-focus goes through this prefix. The old
            # values (ConnectTimeout=1, ConnectionAttempts=1, ServerAlive 1/1)
            # made a cold connect or a single ~1s tailnet blip drop the command,
            # producing "every other click works" laggy focus. Soften them so a
            # cold connect has room to complete and a transient stall does not
            # tear down the session, while still failing within a few seconds
            # when a host is genuinely unreachable. ControlPersist=300s keeps the
            # master warm across the daemon's poll interval so focus stays hot.
            "-o", "ConnectTimeout=3",
            "-o", "ConnectionAttempts=1",
            "-o", "ServerAliveInterval=5",
            "-o", "ServerAliveCountMax=3",
            "-o", "ControlMaster=auto",
            "-o", "ControlPersist=300s",
            "-o", "ControlPath=/tmp/i3pm-herdr-ssh-%C",
        ]
        if port is not None:
            cmd.extend(["-p", str(port)])
        cmd.append(destination)
        return cmd

    @staticmethod
    def _json_payload_from_completed_process(
        result: subprocess.CompletedProcess[str],
        *,
        command: List[str],
    ) -> Dict[str, Any]:
        stdout = str(result.stdout or "").strip()
        stderr = str(result.stderr or "").strip()
        payload: Dict[str, Any] = {}
        if stdout:
            try:
                parsed = json.loads(stdout)
                if isinstance(parsed, dict):
                    payload = parsed
            except json.JSONDecodeError:
                payload = {}

        # A herdr CLI command can exit 0 while reporting a top-level error object
        # (e.g. `herdr agent focus <missing>` -> {"error":{...}} with rc 0). Treat
        # that as failure, mirroring run_socket_json, so the focus/close CLI
        # fallbacks don't report phantom success.
        if isinstance(payload.get("error"), dict):
            payload["success"] = False
        payload.setdefault("success", result.returncode == 0)
        payload.setdefault("returncode", result.returncode)
        payload.setdefault("stdout", stdout)
        payload.setdefault("stderr", stderr)
        payload.setdefault("command", command)
        return payload

    async def run_json(self, args: List[str], timeout: float = 2.0) -> Dict[str, Any]:
        """Run a local Herdr CLI command that returns a single JSON object."""
        command = ["herdr", *args]
        # Resolve the binary once and cache the hit; keep re-probing on a miss
        # so installing herdr later does not require a daemon restart.
        if not self._herdr_binary_path:
            self._herdr_binary_path = shutil.which("herdr") or ""
        if not self._herdr_binary_path:
            return {
                "success": False,
                "error": "herdr_not_found",
                "command": command,
            }

        def run() -> subprocess.CompletedProcess[str]:
            return subprocess.run(
                command,
                capture_output=True,
                text=True,
                timeout=timeout,
                check=False,
            )

        try:
            result = await asyncio.to_thread(run)
        except subprocess.TimeoutExpired:
            return {
                "success": False,
                "error": "timeout",
                "command": command,
            }

        return self._json_payload_from_completed_process(result, command=command)

    async def run_socket_json(
        self,
        *,
        method: str,
        params: Optional[Dict[str, Any]] = None,
        timeout: float = 0.5,
    ) -> Dict[str, Any]:
        """Call the local Herdr API socket without spawning the Herdr CLI."""
        socket_path = self.socket_path()
        request_id = f"i3pm-{method}-{time.monotonic_ns()}"
        request = {
            "id": request_id,
            "method": method,
            "params": params or {},
        }
        if not socket_path.exists():
            return {
                "success": False,
                "transport_error": True,
                "error": "herdr_socket_not_found",
                "socket_path": str(socket_path),
                "method": method,
            }

        writer: Optional[asyncio.StreamWriter] = None
        try:
            reader, writer = await asyncio.wait_for(
                asyncio.open_unix_connection(str(socket_path)),
                timeout=timeout,
            )
            await self.write_json_line(writer, request)
            response = await self.read_json_line(reader, timeout=timeout)
        except Exception as exc:
            return {
                "success": False,
                "transport_error": True,
                "error": type(exc).__name__,
                "message": str(exc),
                "socket_path": str(socket_path),
                "method": method,
            }
        finally:
            if writer is not None:
                writer.close()
                await self._close_writer(writer)

        error = response.get("error") if isinstance(response, dict) else None
        if isinstance(error, dict):
            return {
                "success": False,
                "socket": True,
                "error": str(error.get("code") or "herdr_error"),
                "message": str(error.get("message") or ""),
                "method": method,
                "response": response,
            }
        return {
            "success": True,
            "socket": True,
            "method": method,
            "result": response.get("result") if isinstance(response, dict) else None,
            "response": response,
        }

    async def run_proxy_json(
        self,
        target: Dict[str, str],
        args: List[str],
        timeout: float = HERDR_PROXY_ACTION_TIMEOUT,
    ) -> Dict[str, Any]:
        """Run the remote host's i3pm Herdr proxy over one bounded SSH command."""
        ssh_target = str(target.get("ssh_target") or "").strip()
        fallback_command = ["ssh", ssh_target, "i3pm", "herdr-proxy", *args]
        if not ssh_target:
            return {
                "success": False,
                "error": "missing_ssh_target",
                "command": ["ssh", "", "i3pm", "herdr-proxy", *args],
            }
        if not shutil.which("ssh"):
            return {
                "success": False,
                "error": "ssh_not_found",
                "command": fallback_command,
            }

        command = self.ssh_command_prefix(ssh_target) + ["i3pm", "herdr-proxy", *args]

        def run() -> subprocess.CompletedProcess[str]:
            return subprocess.run(
                command,
                capture_output=True,
                text=True,
                timeout=timeout,
                check=False,
            )

        try:
            result = await asyncio.to_thread(run)
        except subprocess.TimeoutExpired:
            return {
                "success": False,
                "error": "timeout",
                "command": fallback_command,
            }

        payload = self._json_payload_from_completed_process(
            result,
            command=fallback_command,
        )
        payload.setdefault("herdr_host", str(target.get("host") or "").strip())
        payload.setdefault("ssh_target", ssh_target)
        payload.setdefault("connection_key", str(target.get("connection_key") or "").strip())
        return payload

    def socket_path(self) -> Path:
        """Return the local Herdr API socket path."""
        override = str(os.environ.get(self._socket_env_var) or "").strip()
        if override:
            return Path(os.path.expanduser(override))
        return Path.home() / ".config" / "herdr" / "herdr.sock"

    @staticmethod
    def pane_ids_from_rows(rows: Any) -> List[str]:
        """Return stable non-empty Herdr pane ids from row dictionaries."""
        if not isinstance(rows, list):
            return []
        pane_ids: List[str] = []
        seen: Set[str] = set()
        for row in rows:
            if not isinstance(row, dict):
                continue
            pane_id = str(row.get("pane_id") or "").strip()
            if not pane_id or pane_id in seen:
                continue
            seen.add(pane_id)
            pane_ids.append(pane_id)
        return pane_ids

    def cached_subscription_pane_ids(self) -> List[str]:
        """Return local pane ids already known to the Herdr snapshot cache."""
        pane_ids: List[str] = []
        seen: Set[str] = set()
        for collection_name in ("agents", "sessions", "panes"):
            for pane_id in self.pane_ids_from_rows(self.snapshot_cache.get(collection_name)):
                if pane_id in seen:
                    continue
                seen.add(pane_id)
                pane_ids.append(pane_id)
        return pane_ids

    async def subscription_pane_ids(self) -> List[str]:
        """Return pane ids that need explicit Herdr status-change subscriptions."""
        cached = self.cached_subscription_pane_ids()
        if cached:
            return cached
        payload = await self.run_json(["agent", "list"], timeout=1.0)
        return self.pane_ids_from_rows(self.result_array(payload, "agents"))

    def event_subscribe_payload(self, pane_ids: Optional[List[str]] = None) -> Dict[str, Any]:
        """Return the JSON-RPC payload for Herdr's event stream API."""
        subscriptions = [
            {"type": event_type}
            for event_type in HERDR_EVENT_SUBSCRIPTION_TYPES
        ]
        seen_pane_ids: Set[str] = set()
        for pane_id in pane_ids or []:
            normalized_pane_id = str(pane_id or "").strip()
            if not normalized_pane_id or normalized_pane_id in seen_pane_ids:
                continue
            seen_pane_ids.add(normalized_pane_id)
            subscriptions.append({
                "type": HERDR_STATUS_EVENT_TYPE,
                "pane_id": normalized_pane_id,
            })
        return {
            "id": "i3pm-herdr-events",
            "method": "events.subscribe",
            "params": {
                "subscriptions": subscriptions,
            },
        }

    def status_event_subscribe_payload(self, pane_id: str) -> Dict[str, Any]:
        """Return a Herdr event stream payload for one pane's status changes."""
        return {
            "id": f"i3pm-herdr-status-{pane_id}",
            "method": "events.subscribe",
            "params": {
                "subscriptions": [{
                    "type": HERDR_STATUS_EVENT_TYPE,
                    "pane_id": pane_id,
                }],
            },
        }

    async def write_json_line(
        self,
        writer: asyncio.StreamWriter,
        payload: Dict[str, Any],
    ) -> None:
        writer.write(json.dumps(payload, separators=(",", ":")).encode("utf-8") + b"\n")
        await writer.drain()

    def _warn_malformed_stream_line(self, source: str) -> None:
        """Rate-limited warning for skipped malformed Herdr stream lines."""
        now = time.monotonic()
        if now - self._malformed_line_warn_time < 5.0:
            return
        self._malformed_line_warn_time = now
        logger.warning("Skipping malformed JSON line on %s", source)

    async def read_json_line(
        self,
        reader: asyncio.StreamReader,
        *,
        timeout: Optional[float] = None,
    ) -> Dict[str, Any]:
        while True:
            if timeout:
                line = await asyncio.wait_for(reader.readline(), timeout=timeout)
            else:
                line = await reader.readline()
            if not line:
                raise ConnectionError("Herdr event stream closed")
            # A malformed or non-object line must not tear down the stream.
            try:
                payload = json.loads(line.decode("utf-8"))
            except (json.JSONDecodeError, UnicodeDecodeError):
                self._warn_malformed_stream_line("the Herdr event stream")
                continue
            if not isinstance(payload, dict):
                self._warn_malformed_stream_line("the Herdr event stream")
                continue
            return payload

    async def connect_subscription_once(self) -> None:
        """Connect once to the local Herdr event stream and process events until close."""
        socket_path = self.socket_path()
        reader, writer = await asyncio.open_unix_connection(
            str(socket_path),
            limit=HERDR_STREAM_READER_LIMIT,
        )
        try:
            pane_ids = await self.subscription_pane_ids()
            request = self.event_subscribe_payload(pane_ids=pane_ids)
            await self.write_json_line(writer, request)
            ack = await self.read_json_line(reader, timeout=3.0)
            result = ack.get("result") if isinstance(ack, dict) else {}
            if (
                ack.get("id") != request["id"]
                or not isinstance(result, dict)
                or result.get("type") != "subscription_started"
            ):
                raise RuntimeError(f"Herdr event subscription failed: {ack}")
            logger.info("Subscribed to local Herdr events at %s", socket_path)

            while True:
                event = await self.read_json_line(reader)
                await self.handle_subscription_event(event)
        finally:
            writer.close()
            await self._close_writer(writer)

    async def _run_reconnect_loop(
        self,
        connect: Callable[[], Awaitable[None]],
        *,
        describe: str,
    ) -> None:
        """Reconnect ``connect`` forever with bounded backoff.

        Backoff resets after a connection that survived longer than the max
        backoff (a healthy stream that eventually dropped), not only on the
        unreachable clean-return path, so one outage does not pin the daemon
        at the max reconnect delay forever.
        """
        backoff = self.subscription_initial_backoff
        consecutive_failures = 0
        while True:
            connected_at = time.monotonic()
            try:
                await connect()
                backoff = self.subscription_initial_backoff
                consecutive_failures = 0
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                if time.monotonic() - connected_at > self.subscription_max_backoff:
                    backoff = self.subscription_initial_backoff
                    consecutive_failures = 0
                consecutive_failures += 1
                if consecutive_failures == 5:
                    logger.warning(
                        "%s unavailable after %d consecutive failures: %s",
                        describe,
                        consecutive_failures,
                        exc,
                    )
                else:
                    logger.debug("%s unavailable: %s", describe, exc)
            await asyncio.sleep(backoff)
            backoff = min(backoff * 2, self.subscription_max_backoff)

    async def run_subscription(self) -> None:
        """Maintain a local Herdr event subscription with bounded reconnect backoff."""
        await self._run_reconnect_loop(
            self.connect_subscription_once,
            describe="Local Herdr event subscription",
        )

    async def connect_status_subscription_once(self, pane_id: str) -> None:
        """Connect once to one local Herdr pane status stream and process until close."""
        socket_path = self.socket_path()
        reader, writer = await asyncio.open_unix_connection(
            str(socket_path),
            limit=HERDR_STREAM_READER_LIMIT,
        )
        try:
            request = self.status_event_subscribe_payload(pane_id)
            await self.write_json_line(writer, request)
            ack = await self.read_json_line(reader, timeout=3.0)
            result = ack.get("result") if isinstance(ack, dict) else {}
            if (
                ack.get("id") != request["id"]
                or not isinstance(result, dict)
                or result.get("type") != "subscription_started"
            ):
                raise RuntimeError(f"Herdr pane status subscription failed: {ack}")
            logger.debug("Subscribed to Herdr status events for pane %s", pane_id)

            while True:
                event = await self.read_json_line(reader)
                await self.handle_subscription_event(event)
        finally:
            writer.close()
            await self._close_writer(writer)

    async def run_status_subscription(self, pane_id: str) -> None:
        """Maintain one pane-specific status subscription with bounded reconnect backoff."""
        await self._run_reconnect_loop(
            lambda: self.connect_status_subscription_once(pane_id),
            describe=f"Herdr status subscription for pane {pane_id}",
        )

    def ensure_status_subscription(self, pane_id: str) -> None:
        """Ensure a pane-specific status event subscription is running."""
        normalized_pane_id = str(pane_id or "").strip()
        if not normalized_pane_id:
            return
        existing = self.status_subscription_tasks.get(normalized_pane_id)
        if existing is not None and not existing.done():
            return
        self.status_subscription_tasks[normalized_pane_id] = asyncio.create_task(
            self.run_status_subscription(normalized_pane_id),
            name=f"i3pm-herdr-status-{normalized_pane_id}",
        )

    def cancel_status_subscription(self, pane_id: str) -> None:
        """Cancel a pane-specific status event subscription."""
        normalized_pane_id = str(pane_id or "").strip()
        if not normalized_pane_id:
            return
        task = self.status_subscription_tasks.pop(normalized_pane_id, None)
        if task is not None and not task.done():
            task.cancel()

    def reconcile_status_subscriptions(self, pane_ids: List[str]) -> None:
        """Cancel status tasks for panes no longer present in the local snapshot.

        A missed pane.closed event would otherwise leak an immortal retry task.
        """
        active = set(pane_ids)
        for pane_id in list(self.status_subscription_tasks.keys()):
            if pane_id in active:
                continue
            self.cancel_status_subscription(pane_id)

    def start_subscription(self) -> None:
        """Start local and configured remote Herdr event subscription tasks."""
        self._subscription_started = True
        if self.subscription_task and not self.subscription_task.done():
            pass
        else:
            self.subscription_task = asyncio.create_task(
                self.run_subscription(),
                name="i3pm-herdr-event-subscription",
            )
        self.sync_remote_proxy_subscriptions(self.load_remote_targets())

    def sync_remote_proxy_subscriptions(self, targets: List[Dict[str, str]]) -> None:
        """Ensure one remote Herdr proxy event stream task per configured target."""
        desired_keys: Set[str] = set()
        for target in targets:
            key = self.remote_subscription_key(target)
            if not key:
                continue
            desired_keys.add(key)
            existing = self.remote_subscription_tasks.get(key)
            if existing is not None and not existing.done():
                continue
            self.remote_subscription_tasks[key] = asyncio.create_task(
                self.run_remote_proxy_subscription(dict(target)),
                name=f"i3pm-herdr-remote-proxy-{key}",
            )

        for key, task in list(self.remote_subscription_tasks.items()):
            if key in desired_keys:
                continue
            self.remote_subscription_tasks.pop(key, None)
            if not task.done():
                task.cancel()

    async def stop_subscription(self) -> None:
        """Cancel Herdr event subscription and pending notification tasks."""
        self._subscription_started = False
        notify_task = self.notify_task
        self.notify_task = None
        if notify_task and not notify_task.done():
            notify_task.cancel()
            await asyncio.gather(notify_task, return_exceptions=True)

        task = self.subscription_task
        self.subscription_task = None
        if not task or task.done():
            pass
        else:
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)

        status_tasks = list(self.status_subscription_tasks.values())
        self.status_subscription_tasks = {}
        for status_task in status_tasks:
            if not status_task.done():
                status_task.cancel()
        if status_tasks:
            await asyncio.gather(*status_tasks, return_exceptions=True)

        remote_tasks = list(self.remote_subscription_tasks.values())
        self.remote_subscription_tasks = {}
        for remote_task in remote_tasks:
            if not remote_task.done():
                remote_task.cancel()
        if remote_tasks:
            await asyncio.gather(*remote_tasks, return_exceptions=True)

    async def connect_remote_proxy_subscription_once(self, target: Dict[str, str]) -> None:
        """Connect once to a remote i3pm Herdr proxy event stream over SSH."""
        ssh_target = str(target.get("ssh_target") or "").strip()
        if not ssh_target:
            raise ValueError("ssh_target is required for remote Herdr proxy events")
        command = self.ssh_command_prefix(ssh_target) + ["i3pm", "herdr-proxy", "events", "--jsonl"]
        process = await asyncio.create_subprocess_exec(
            *command,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.DEVNULL,
            limit=HERDR_STREAM_READER_LIMIT,
        )
        try:
            if process.stdout is None:
                raise RuntimeError("remote Herdr proxy stream missing stdout")
            while True:
                line = await process.stdout.readline()
                if not line:
                    break
                try:
                    payload = json.loads(line.decode("utf-8"))
                except (json.JSONDecodeError, UnicodeDecodeError):
                    self._warn_malformed_stream_line(
                        f"the remote Herdr proxy stream for {ssh_target}"
                    )
                    continue
                if not isinstance(payload, dict):
                    continue
                await self.handle_remote_proxy_event(target, payload)
            returncode = await process.wait()
            if returncode != 0:
                raise RuntimeError(f"remote Herdr proxy stream exited with {returncode}")
        finally:
            # The stream is gone, so the next payload will be a fresh full
            # snapshot rather than a diff. Drop the seed marker so the notifier
            # re-seeds from it instead of announcing every agent that changed
            # state while the link was down.
            host_key = self.normalize_host_key(target.get("host") or target.get("ssh_target"))
            self.agent_notifier.forget_host(host_key)
            self._remote_proxy_material_signatures.pop(host_key, None)
            if process.returncode is None:
                process.terminate()
                try:
                    await asyncio.wait_for(process.wait(), timeout=1.0)
                except TimeoutError:
                    process.kill()
                    await process.wait()

    async def run_remote_proxy_subscription(self, target: Dict[str, str]) -> None:
        """Maintain one remote Herdr proxy event stream with bounded reconnect backoff."""
        host = self.normalize_host_key(target.get("host") or target.get("ssh_target"))
        await self._run_reconnect_loop(
            lambda: self.connect_remote_proxy_subscription_once(target),
            describe=f"Remote Herdr proxy subscription for {host}",
        )

    async def handle_remote_proxy_event(self, target: Dict[str, str], event: Dict[str, Any]) -> None:
        """Apply or recover from a remote Herdr proxy event."""
        if not isinstance(event, dict):
            return
        if str(event.get("schema_version") or "") != "i3pm.herdr_proxy.event.v1":
            return
        result = self.apply_remote_proxy_payload_cache(
            target=target,
            event=event,
            now=time.time(),
            normalize_connection_key=self._normalize_connection_key,
        )
        if bool(result.get("stale", False)) or bool(result.get("unchanged", False)):
            return
        remote_sessions = result.get("remote_sessions")
        if remote_sessions is not None:
            self.agent_notifier.sync_remote_rows(
                host=str(result.get("host_key") or ""),
                rows=remote_sessions,
            )
        if not bool(result.get("applied", False)):
            self.bump_remote_generation(target.get("host") or target.get("ssh_target"))
            self.invalidate_snapshot_cache()
        else:
            # Fence in-flight snapshot builds so they do not store over the
            # freshly patched remote rows with pre-event data. Bump even when
            # the patch found no cache to update: during a build the cache is
            # empty, and without the fence the build stores pre-event rows
            # while the event's generation is already consumed, so a
            # re-delivery is rejected as stale and the update is lost outright.
            self.herdr_event_generation += 1
        self.schedule_state_change_notification()

    @staticmethod
    def subscription_event_name(event: Dict[str, Any]) -> str:
        """Return a normalized Herdr event name from subscription or event envelopes."""
        raw_event = str(event.get("event") or "").strip()
        data = event.get("data")
        if not raw_event and isinstance(data, dict):
            raw_event = str(data.get("type") or "").strip()
        return raw_event

    @staticmethod
    def subscription_event_pane_id(event: Dict[str, Any]) -> str:
        """Return the pane id carried by a Herdr event envelope, if any."""
        data = event.get("data")
        if isinstance(data, dict):
            return str(data.get("pane_id") or "").strip()
        return ""

    async def handle_subscription_event(self, event: Dict[str, Any]) -> None:
        """Invalidate Herdr-derived dashboard state after a local Herdr event."""
        if not isinstance(event, dict):
            return
        event_name = self.subscription_event_name(event)
        pane_id = self.subscription_event_pane_id(event)
        if event_name in {"pane.closed", "pane_closed"}:
            self.cancel_status_subscription(pane_id)
        elif event_name in {"pane.created", "pane_created", "pane.agent_detected", "pane_agent_detected"}:
            self.ensure_status_subscription(pane_id)
        self.bump_local_generation()
        applied_status_cache = False
        if event_name in {HERDR_STATUS_EVENT_TYPE, "pane_agent_status_changed"}:
            result = self.apply_status_event_cache(event)
            applied_status_cache = bool(result.get("applied", False) and result.get("cache_updated", False))
            if result.get("applied", False):
                self.agent_notifier.note_local_status(
                    row=result.get("session_row") or self.status_event_fallback_row(event),
                    status_state=str(result.get("status_state") or ""),
                )
        if applied_status_cache:
            # Fence in-flight snapshot builds: they must not store over this
            # cache patch with pre-event data (invalidation bumps on its own).
            self.herdr_event_generation += 1
        else:
            self.invalidate_snapshot_cache()
        self.schedule_state_change_notification()

    def schedule_state_change_notification(self) -> None:
        """Coalesce bursts of local Herdr socket events into one dashboard update."""
        task = self.notify_task
        if task is not None and not task.done():
            return

        async def notify_later() -> None:
            try:
                delay = max(0.0, float(self.notify_delay))
                if delay > 0:
                    await asyncio.sleep(delay)
                await self._notify_state_change("ai_session_herdr_changed")
            except asyncio.CancelledError:
                raise
            finally:
                current = self.notify_task
                if current is task_ref:
                    self.notify_task = None

        task_ref = asyncio.create_task(
            notify_later(),
            name="i3pm-herdr-event-notify",
        )
        self.notify_task = task_ref

    @staticmethod
    async def _close_writer(writer: asyncio.StreamWriter) -> None:
        try:
            await asyncio.wait_for(writer.wait_closed(), timeout=0.5)
        except TimeoutError:
            logger.debug("Timed out waiting for Herdr event socket to close; continuing")
