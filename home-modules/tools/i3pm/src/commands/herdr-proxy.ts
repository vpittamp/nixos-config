import { parseArgs } from "@std/cli/parse-args";
import { DaemonClient } from "../services/daemon-client.ts";

interface CommandOptions {
  verbose?: boolean;
  debug?: boolean;
}

type StateChangeEvent = {
  event_type?: string;
  generation?: number;
  changed_keys?: unknown[];
  payload?: Record<string, unknown>;
  timestamp?: number;
  snapshot_version?: number;
  session_generation?: number;
  display_generation?: number;
  focus_generation?: number;
};

const HERDR_PROXY_PAYLOAD_KEYS = [
  "schema_version",
  "generation",
  "snapshot_version",
  "session_generation",
  "focus_generation",
  "active_ai_sessions",
  "focus_state",
  "focus_intent",
  "herdr",
] as const;

function asRecord(value: unknown): Record<string, unknown> {
  return value && typeof value === "object" && !Array.isArray(value)
    ? value as Record<string, unknown>
    : {};
}

function nonEmptyString(value: unknown): boolean {
  return typeof value === "string" && value.trim().length > 0;
}

function hasHerdrFocusPayload(payload: Record<string, unknown>): boolean {
  const focusState = asRecord(payload.focus_state);
  if (nonEmptyString(focusState.current_herdr_pane_id) || nonEmptyString(focusState.current_session_key)) {
    return true;
  }
  const activeSession = asRecord(focusState.active_session);
  return nonEmptyString(activeSession.herdr_session) ||
    nonEmptyString(activeSession.pane_id) ||
    activeSession.source === "herdr";
}

function showHelp(): void {
  console.log(`i3pm herdr-proxy <snapshot|events|focus> [--json|--jsonl]

Ryzen-side Herdr proxy used by remote dashboard aggregation.

Commands:
  snapshot [--refresh] [--json]       Emit one local-only Herdr proxy snapshot
  events [--jsonl]                    Stream Herdr proxy event envelopes
  focus <pane_id> [--json]            Focus one local Herdr pane through the daemon`);
}

function printResult(result: unknown, json: boolean): void {
  console.log(JSON.stringify(result, null, json ? 0 : 2));
}

export function buildHerdrProxyEvent(
  event: StateChangeEvent,
): Record<string, unknown> | null {
  const changedKeys = Array.isArray(event.changed_keys)
    ? event.changed_keys.map((key) => String(key)).filter(Boolean)
    : [];
  const eventType = String(event.event_type || "");
  const sourcePayload = asRecord(event.payload);
  const isFocusOnly = changedKeys.length > 0 && changedKeys.every((key) => key === "focus_state");
  const isHerdrEvent = eventType === "herdr.changed" ||
    eventType === "session.changed" ||
    changedKeys.includes("herdr") ||
    changedKeys.includes("active_ai_sessions") ||
    (changedKeys.includes("focus_state") && (!isFocusOnly || hasHerdrFocusPayload(sourcePayload)));
  if (!isHerdrEvent) {
    return null;
  }

  const payload: Record<string, unknown> = {};
  for (const key of HERDR_PROXY_PAYLOAD_KEYS) {
    if (sourcePayload[key] !== undefined) {
      payload[key] = sourcePayload[key];
    }
  }

  // The proxy contract is "THIS host's local herdr view". This daemon may
  // itself aggregate remotes (herdr-remote-targets.json), in which case its
  // dashboard active_ai_sessions is a MERGED list. Forwarding it wholesale
  // makes the receiving daemon attribute other hosts' rows to us (sessions
  // duplicated under the wrong host group downstream). Rows this daemon
  // considers remote carry is_current_host=false — drop them. Rows without
  // the field (legacy peers) are kept.
  if (Array.isArray(payload.active_ai_sessions)) {
    payload.active_ai_sessions = payload.active_ai_sessions.filter((row) =>
      !row || typeof row !== "object" || Array.isArray(row)
        ? true
        : (row as Record<string, unknown>).is_current_host !== false
    );
  }

  // Strip remote peer entries from payload.herdr as well so peer-only
  // generations, hosts, spaces, and remote errors are not reflected back to
  // remote subscribers.
  if (payload.herdr && typeof payload.herdr === "object" && !Array.isArray(payload.herdr)) {
    const localHerdr: Record<string, unknown> = {
      ...(payload.herdr as Record<string, unknown>),
    };
    delete localHerdr.remote_herdr_generation;
    if (Array.isArray(localHerdr.spaces)) {
      localHerdr.spaces = localHerdr.spaces.filter((row) =>
        !row || typeof row !== "object" || Array.isArray(row)
          ? true
          : (row as Record<string, unknown>).is_current_host !== false
      );
    }
    if (Array.isArray(localHerdr.hosts)) {
      localHerdr.hosts = localHerdr.hosts.filter((row) =>
        !row || typeof row !== "object" || Array.isArray(row)
          ? true
          : (row as Record<string, unknown>).is_current_host !== false
      );
    }
    if (Array.isArray(localHerdr.errors)) {
      localHerdr.errors = localHerdr.errors.filter((row) =>
        !row || typeof row !== "object" || Array.isArray(row)
          ? true
          : (row as Record<string, unknown>).remote !== true
      );
    }
    payload.herdr = localHerdr;
  }

  return {
    schema_version: "i3pm.herdr_proxy.event.v1",
    protocol_version: 1,
    event_type: eventType || "herdr.changed",
    generation: event.generation ?? event.snapshot_version ?? 0,
    snapshot_version: event.snapshot_version ?? event.generation ?? 0,
    session_generation: event.session_generation ?? 0,
    focus_generation: event.focus_generation ?? 0,
    changed_keys: changedKeys,
    timestamp: event.timestamp || Date.now(),
    payload,
  };
}

const VOLATILE_SNAPSHOT_KEYS = new Set([
  "age_seconds",
  "freshness",
  "git_freshness",
  "git_tooltip",
  "snapshot_at",
  "status_tooltip",
]);

function stripVolatileFields(value: unknown): unknown {
  if (Array.isArray(value)) {
    return value.map((item) => stripVolatileFields(item));
  }
  if (value && typeof value === "object") {
    const out: Record<string, unknown> = {};
    for (const key of Object.keys(value as Record<string, unknown>).sort()) {
      if (VOLATILE_SNAPSHOT_KEYS.has(key)) {
        continue;
      }
      out[key] = stripVolatileFields((value as Record<string, unknown>)[key]);
    }
    return out;
  }
  return value;
}

function localProxyMaterialSignature(proxyEvent: Record<string, unknown>): string | null {
  const payload = asRecord(proxyEvent.payload);
  const hasSessions = Array.isArray(payload.active_ai_sessions);
  const hasHerdr = payload.herdr !== undefined && typeof payload.herdr === "object" && !Array.isArray(payload.herdr);
  const hasFocus = payload.focus_state !== undefined && typeof payload.focus_state === "object" && !Array.isArray(payload.focus_state);
  if (!hasSessions && !hasHerdr && !hasFocus) {
    return null;
  }
  const herdr = asRecord(payload.herdr);
  const focusState = asRecord(payload.focus_state);
  const statusObj = asRecord(herdr.status);
  const serverObj = asRecord(statusObj.server);
  return JSON.stringify({
    local_herdr_generation: Number(herdr.local_herdr_generation ?? 0),
    active_ai_sessions: hasSessions ? stripVolatileFields(payload.active_ai_sessions) : null,
    spaces: Array.isArray(herdr.spaces) ? stripVolatileFields(herdr.spaces) : null,
    server_running: serverObj.running ?? null,
    status_success: statusObj.success ?? null,
    errors: Array.isArray(herdr.errors) ? stripVolatileFields(herdr.errors) : null,
    focus: hasFocus
      ? {
        current_herdr_pane_id: String(focusState.current_herdr_pane_id || ""),
        current_herdr_host: String(focusState.current_herdr_host || ""),
        current_session_key: String(focusState.current_session_key || ""),
        active_session: stripVolatileFields(focusState.active_session ?? null),
      }
      : null,
  });
}

/**
 * Stateful stream filter for `i3pm herdr-proxy events`.
 *
 * When a daemon aggregates remote hosts (full mesh), receiving a remote update
 * triggers a local dashboard event even though THIS host's own Herdr state did
 * not change. Without suppressing those remote-only events, peers bounce
 * `herdr.changed` back and forth in an infinite amplification loop.
 */
export function createHerdrProxyEventFilter(): (event: StateChangeEvent) => Record<string, unknown> | null {
  let lastSignature: string | null = null;
  return (event: StateChangeEvent): Record<string, unknown> | null => {
    const proxyEvent = buildHerdrProxyEvent(event);
    if (!proxyEvent) {
      return null;
    }
    const signature = localProxyMaterialSignature(proxyEvent);
    if (signature !== null && signature === lastSignature) {
      return null;
    }
    if (signature !== null) {
      lastSignature = signature;
    }
    return proxyEvent;
  };
}

export async function herdrProxyCommand(args: string[], _flags: CommandOptions): Promise<number> {
  const parsed = parseArgs(args, {
    boolean: ["help", "json", "jsonl", "refresh"],
    alias: { h: "help" },
  });
  const subcommand = String(parsed._[0] || "");
  if (parsed.help || !subcommand) {
    showHelp();
    return 0;
  }

  const client = new DaemonClient();
  try {
    if (subcommand === "snapshot") {
      const result = await client.request("herdr.proxy.snapshot", {
        refresh: Boolean(parsed.refresh),
      });
      printResult(result, Boolean(parsed.json));
      return 0;
    }

    if (subcommand === "focus") {
      const paneId = String(parsed._[1] || "").trim();
      if (!paneId) {
        console.error("Usage: i3pm herdr-proxy focus <pane_id> [--json]");
        return 1;
      }
      const result = await client.request("herdr.proxy.pane.focus", {
        pane_id: paneId,
      });
      printResult(result, Boolean(parsed.json));
      return Boolean((result as { success?: boolean }).success) ? 0 : 1;
    }

    if (subcommand === "events") {
      await client.connect();

      // Prevent orphaned processes when ssh session or parent dies
      const initialPpid = Deno.ppid;
      const ppidInterval = setInterval(() => {
        if (Deno.ppid !== initialPpid) {
          clearInterval(ppidInterval);
          client.disconnect();
          Deno.exit(0);
        }
      }, 5000);
      Deno.unrefTimer(ppidInterval);

      const filterProxyEvent = createHerdrProxyEventFilter();
      for await (const event of client.subscribeToStateChanges()) {
        const proxyEvent = filterProxyEvent(event);
        if (!proxyEvent) {
          continue;
        }
        console.log(JSON.stringify(proxyEvent));
      }
      return 0;
    }
  } finally {
    client.disconnect();
  }

  showHelp();
  return 1;
}
