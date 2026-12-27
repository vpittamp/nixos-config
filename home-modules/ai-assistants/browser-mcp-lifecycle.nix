{ config, pkgs, lib, ... }:

let
  shared = import ./browser-mcp-shared.nix { inherit config lib pkgs; };
  chromeFlags = import ../../shared/chrome-flags.nix { inherit lib; };
  enableBrowserMcpServices = shared.enableBrowserMcpServers;

  managedBrowserServiceName = "mcp-chrome-devtools-browser.service";
  managedWebmcpBrowserServiceName = "mcp-chrome-beta-webmcp-browser.service";
  reaperServiceName = "mcp-browser-orphan-reaper.service";
  reaperTimerName = "mcp-browser-orphan-reaper.timer";

  managedBrowsers = [
    {
      name = "chrome-devtools";
      service = managedBrowserServiceName;
      host = shared.chromeDevtoolsBrowserHost;
      port = shared.chromeDevtoolsBrowserPort;
      endpoint_url = shared.chromeDevtoolsBrowserUrl;
      profile_dir = shared.chromeDevtoolsProfileDir;
      allow_headed_override = true;
    }
    {
      name = "chrome-beta-webmcp";
      service = managedWebmcpBrowserServiceName;
      host = shared.chromeBetaWebmcpBrowserHost;
      port = shared.chromeBetaWebmcpBrowserPort;
      endpoint_url = shared.chromeBetaWebmcpBrowserUrl;
      profile_dir = shared.chromeBetaWebmcpProfileDir;
      allow_headed_override = true;
    }
  ];

  mcpBrowserLifecycleScript = pkgs.writeText "mcp-browser-lifecycle.py" ''
    import json
    import os
    import re
    import signal
    import subprocess
    import sys
    import time

    ASSISTANT_NAMES = {
        "claude",
        ".claude-unwrapped",
        "codex",
        "codex-raw",
        "antigravity",
        "agy",
        "kimi",
        "kimi-code",
    }
    MANAGED_BROWSER_SERVICE = "${managedBrowserServiceName}"
    MANAGED_BROWSERS = json.loads(${builtins.toJSON (builtins.toJSON managedBrowsers)})
    REAPER_TIMER = "${reaperTimerName}"
    HOST = "${shared.chromeDevtoolsBrowserHost}"
    PORT = ${toString shared.chromeDevtoolsBrowserPort}
    ENDPOINT_URL = "${shared.chromeDevtoolsBrowserUrl}"
    MANAGED_PROFILE_DIR = "${shared.chromeDevtoolsProfileDir}"
    PROFILE_DIRS = ${builtins.toJSON shared.assistantBrowserProfileDirs}
    LEGACY_PROFILE_DIRS = ${builtins.toJSON shared.legacyBrowserProfileDirs}
    MIN_STALE_AGE_SECONDS = 180
    LISTENER_RE = re.compile(r"pid=(\d+)")


    def service_is_active(name: str) -> bool:
        result = subprocess.run(
            ["systemctl", "--user", "is-active", "--quiet", name],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
        return result.returncode == 0


    def list_processes():
        processes = {}
        clk_tck = os.sysconf(os.sysconf_names["SC_CLK_TCK"])
        with open("/proc/uptime", "r", encoding="utf-8") as handle:
            uptime_seconds = float(handle.read().split()[0])

        for entry in os.listdir("/proc"):
            if not entry.isdigit():
                continue
            pid = int(entry)
            try:
                with open(f"/proc/{pid}/cmdline", "rb") as handle:
                    raw_cmdline = handle.read().replace(b"\x00", b" ").decode("utf-8").strip()
                if not raw_cmdline:
                    continue

                with open(f"/proc/{pid}/stat", "r", encoding="utf-8") as handle:
                    stat_payload = handle.read().strip()
                rparen = stat_payload.rfind(")")
                if rparen == -1:
                    continue
                fields = stat_payload[rparen + 2 :].split()
                ppid = int(fields[1])
                start_ticks = int(fields[19])
                age_seconds = max(0, int(uptime_seconds - (start_ticks / clk_tck)))

                token0 = raw_cmdline.split()[0]
                processes[pid] = {
                    "pid": pid,
                    "ppid": ppid,
                    "cmdline": raw_cmdline,
                    "age_seconds": age_seconds,
                    "exe_name": os.path.basename(token0),
                }
            except (FileNotFoundError, ProcessLookupError, PermissionError, IndexError, ValueError):
                continue
        return processes


    def is_assistant_process(proc) -> bool:
        if proc["exe_name"] in ASSISTANT_NAMES:
            return True
        cmdline = proc["cmdline"]
        return any(f"/{name} " in cmdline or cmdline.endswith(f"/{name}") for name in ASSISTANT_NAMES)


    def has_assistant_ancestor(pid: int, processes) -> bool:
        seen = set()
        current = processes.get(pid)
        while current:
            parent_pid = current["ppid"]
            if parent_pid <= 1 or parent_pid in seen:
                return False
            seen.add(parent_pid)
            parent = processes.get(parent_pid)
            if not parent:
                return False
            if is_assistant_process(parent):
                return True
            current = parent
        return False


    def is_candidate_process(proc) -> bool:
        cmdline = proc["cmdline"]
        if any(marker in cmdline for marker in ("chrome-devtools-mcp", "@playwright/mcp", "playwright-mcp", "agent-browser")):
            return True
        if any(profile_dir in cmdline for profile_dir in PROFILE_DIRS):
            return True
        return any(legacy_dir in cmdline for legacy_dir in LEGACY_PROFILE_DIRS)


    def detect_listener(processes, host=HOST, port=PORT, profile_dir=MANAGED_PROFILE_DIR, ss_lines=None):
        if ss_lines is None:
            try:
                result = subprocess.run(
                    ["ss", "-ltnpH"],
                    capture_output=True,
                    text=True,
                    check=False,
                )
                ss_lines = result.stdout.splitlines()
            except FileNotFoundError:
                ss_lines = []

        listener_line = ""
        for line in ss_lines:
            if f"{host}:{port}" in line:
                listener_line = line.strip()
                break

        pid = None
        cmdline = ""
        matches_expected_profile = False
        if listener_line:
            match = LISTENER_RE.search(listener_line)
            if match:
                pid = int(match.group(1))
                proc = processes.get(pid)
                if proc:
                    cmdline = proc["cmdline"]
                    matches_expected_profile = profile_dir in cmdline

        return {
            "line": listener_line,
            "pid": pid,
            "cmdline": cmdline,
            "matches_expected_profile": matches_expected_profile,
        }


    def collect_managed_browser_states(processes):
        try:
            result = subprocess.run(
                ["ss", "-ltnpH"],
                capture_output=True,
                text=True,
                check=False,
            )
            ss_lines = result.stdout.splitlines()
        except FileNotFoundError:
            ss_lines = []

        states = []
        for entry in MANAGED_BROWSERS:
            active = service_is_active(entry["service"])
            listener = detect_listener(
                processes,
                host=entry["host"],
                port=entry["port"],
                profile_dir=entry["profile_dir"],
                ss_lines=ss_lines,
            )
            states.append(
                {
                    **entry,
                    "active": active,
                    "listener": listener,
                }
            )
        return states


    def is_protected_managed_browser(proc, managed_states) -> bool:
        cmdline = proc["cmdline"]
        for state in managed_states:
            if state["profile_dir"] in cmdline:
                if state["active"]:
                    return True
                if state.get("allow_headed_override") and state["listener"]["matches_expected_profile"]:
                    return True
        return False


    def collect_candidates(
        *,
        processes,
        include_live_ancestors: bool,
        include_managed_browser: bool,
        min_age_seconds: int,
        managed_states=None,
    ):
        if managed_states is None:
            managed_states = collect_managed_browser_states(processes)
        stale = []
        for proc in processes.values():
            if not is_candidate_process(proc):
                continue
            if proc["age_seconds"] < min_age_seconds:
                continue
            if not include_live_ancestors and has_assistant_ancestor(proc["pid"], processes):
                continue
            if not include_managed_browser and is_protected_managed_browser(proc, managed_states):
                continue
            stale.append(
                {
                    "pid": proc["pid"],
                    "ppid": proc["ppid"],
                    "age_seconds": proc["age_seconds"],
                    "cmdline": proc["cmdline"],
                }
            )
        stale.sort(key=lambda item: (item["age_seconds"], item["pid"]), reverse=True)
        return stale


    def terminate_processes(candidates):
        for sig in (signal.SIGTERM, signal.SIGKILL):
            for proc in candidates:
                try:
                    os.kill(proc["pid"], sig)
                except ProcessLookupError:
                    continue
                except PermissionError:
                    continue
            if sig == signal.SIGTERM:
                time.sleep(1)


    def health_payload():
        processes = list_processes()
        managed_states = collect_managed_browser_states(processes)
        stale_candidates = collect_candidates(
            processes=processes,
            include_live_ancestors=False,
            include_managed_browser=False,
            min_age_seconds=MIN_STALE_AGE_SECONDS,
            managed_states=managed_states,
        )
        primary = managed_states[0]
        listener = primary["listener"]
        browser_service_active = primary["active"]
        reaper_timer_active = service_is_active(REAPER_TIMER)

        issues = []
        if not reaper_timer_active:
            issues.append(f"{REAPER_TIMER} is not active")
        for state in managed_states:
            state_listener = state["listener"]
            headed_override_healthy = (
                state.get("allow_headed_override")
                and state_listener["matches_expected_profile"]
            )
            if not state["active"] and not headed_override_healthy:
                issues.append(f"{state['service']} is not active")
            if state_listener["pid"] is None:
                issues.append(f"no listener found on {state['endpoint_url']}")
            elif not state_listener["matches_expected_profile"]:
                issues.append(f"{state['endpoint_url']} is owned by an unexpected process")
        if stale_candidates:
            issues.append(f"{len(stale_candidates)} stale MCP/browser processes detected")

        return {
            "healthy": not issues,
            "issues": issues,
            "endpoint_url": ENDPOINT_URL,
            "managed_browser_service": {
                "name": MANAGED_BROWSER_SERVICE,
                "active": browser_service_active,
                "profile_dir": MANAGED_PROFILE_DIR,
                "port": PORT,
            },
            "managed_browsers": [
                {
                    "name": state["name"],
                    "service": state["service"],
                    "active": state["active"],
                    "endpoint_url": state["endpoint_url"],
                    "profile_dir": state["profile_dir"],
                    "port": state["port"],
                    "listener": state["listener"],
                }
                for state in managed_states
            ],
            "reaper_timer": {
                "name": REAPER_TIMER,
                "active": reaper_timer_active,
            },
            "listener": listener,
            "stale_candidates": stale_candidates,
        }


    def main():
        command = sys.argv[1] if len(sys.argv) > 1 else "health"

        if command == "health":
            print(json.dumps(health_payload()))
            return 0

        processes = list_processes()
        if command == "reap":
            candidates = collect_candidates(
                processes=processes,
                include_live_ancestors=False,
                include_managed_browser=False,
                min_age_seconds=MIN_STALE_AGE_SECONDS,
            )
        elif command == "cleanup-session":
            candidates = collect_candidates(
                processes=processes,
                include_live_ancestors=True,
                include_managed_browser=True,
                min_age_seconds=0,
            )
        else:
            print(f"unknown command: {command}", file=sys.stderr)
            return 1

        terminate_processes(candidates)
        print(
            json.dumps(
                {
                    "command": command,
                    "killed": len(candidates),
                    "candidates": candidates,
                }
            )
        )
        return 0


    if __name__ == "__main__":
        raise SystemExit(main())
  '';

  mcpBrowserLifecycle = pkgs.writeShellScriptBin "mcp-browser-lifecycle" ''
    exec ${pkgs.python3}/bin/python3 ${mcpBrowserLifecycleScript} "$@"
  '';

  chromeDevtoolsBrowserLauncher = pkgs.writeShellScriptBin "mcp-chrome-devtools-browser" ''
    set -euo pipefail

    mkdir -p "${shared.chromeDevtoolsProfileDir}"
    chmod 700 "${shared.chromeDevtoolsProfileDir}"

    cmd=(
      ${pkgs.google-chrome-beta}/bin/google-chrome-beta
      --headless=new
      ${lib.concatStringsSep "\n      " (map (arg: lib.escapeShellArg arg) chromeFlags.webmcpDevtoolsArgs)}
      --remote-debugging-address=${shared.chromeDevtoolsBrowserHost}
      --remote-debugging-port=${toString shared.chromeDevtoolsBrowserPort}
      --user-data-dir="${shared.chromeDevtoolsProfileDir}"
      --no-first-run
      --disable-extensions
      --disable-component-extensions-with-background-pages
      --disable-background-networking
      --disable-component-update
      --disable-features=MediaRouter,OptimizationHints,Translate
      --password-store=basic
      about:blank
    )
    exec "''${cmd[@]}"
  '';

  chromeBetaWebmcpBrowserLauncher = pkgs.writeShellScriptBin "mcp-chrome-beta-webmcp-browser" ''
    set -euo pipefail

    mkdir -p "${shared.chromeBetaWebmcpProfileDir}"
    chmod 700 "${shared.chromeBetaWebmcpProfileDir}"

    cmd=(
      ${pkgs.google-chrome-beta}/bin/google-chrome-beta
      --headless=new
      ${lib.concatStringsSep "\n      " (map (arg: lib.escapeShellArg arg) chromeFlags.webmcpDevtoolsArgs)}
      --remote-debugging-address=${shared.chromeBetaWebmcpBrowserHost}
      --remote-debugging-port=${toString shared.chromeBetaWebmcpBrowserPort}
      --user-data-dir="${shared.chromeBetaWebmcpProfileDir}"
      --no-first-run
      --disable-background-networking
      --disable-component-update
      --disable-features=MediaRouter,OptimizationHints,Translate
      --password-store=basic
      about:blank
    )
    exec "''${cmd[@]}"
  '';
in
{
  config = lib.mkIf enableBrowserMcpServices {
    home.packages = [
      mcpBrowserLifecycle
      chromeDevtoolsBrowserLauncher
      chromeBetaWebmcpBrowserLauncher
    ];

    home.activation.setupSharedBrowserMcpRuntimeDirs =
      lib.hm.dag.entryAfter ["writeBoundary"] ''
        set -euo pipefail

        for dir in \
          "${shared.chromeDevtoolsProfileDir}" \
          "${shared.chromeBetaWebmcpProfileDir}"
        do
          $DRY_RUN_CMD mkdir -p "$dir"
          $DRY_RUN_CMD chmod 700 "$dir"
        done
      '';

    systemd.user.services.mcp-chrome-devtools-browser = {
      Unit = {
        Description = "Managed Chrome DevTools browser for assistant MCP servers";
        After = [ "sway-session.target" ];
        BindsTo = [ "sway-session.target" ];
        PartOf = [ "sway-session.target" ];
      };

      Service = {
        Type = "simple";
        ExecStart = "${chromeDevtoolsBrowserLauncher}/bin/mcp-chrome-devtools-browser";
        Restart = "on-failure";
        RestartSec = "5s";
      };

      Install = {
        WantedBy = [ "sway-session.target" ];
      };
    };

    systemd.user.services.mcp-chrome-beta-webmcp-browser = {
      Unit = {
        Description = "Managed Chrome Beta WebMCP browser for assistant MCP servers";
        After = [ "sway-session.target" ];
        BindsTo = [ "sway-session.target" ];
        PartOf = [ "sway-session.target" ];
      };

      Service = {
        Type = "simple";
        ExecStart = "${chromeBetaWebmcpBrowserLauncher}/bin/mcp-chrome-beta-webmcp-browser";
        Restart = "on-failure";
        RestartSec = "5s";
      };

      Install = {
        WantedBy = [ "sway-session.target" ];
      };
    };

    systemd.user.services.mcp-browser-orphan-reaper = {
      Unit = {
        Description = "Reap stale assistant MCP browser processes";
        After = [ "sway-session.target" ];
      };

      Service = {
        Type = "oneshot";
        ExecStart = "${mcpBrowserLifecycle}/bin/mcp-browser-lifecycle reap";
      };
    };

    systemd.user.timers.mcp-browser-orphan-reaper = {
      Unit = {
        Description = "Periodic stale assistant MCP browser cleanup";
        After = [ "sway-session.target" ];
        PartOf = [ "sway-session.target" ];
      };

      Timer = {
        OnBootSec = "5m";
        OnUnitActiveSec = "15m";
        Unit = reaperServiceName;
      };

      Install = {
        WantedBy = [ "sway-session.target" ];
      };
    };

    systemd.user.services.mcp-browser-session-cleanup = {
      Unit = {
        Description = "Cleanup assistant MCP browser state on sway session stop";
        After = [ "sway-session.target" ];
        BindsTo = [ "sway-session.target" ];
        PartOf = [ "sway-session.target" ];
        X-RestartIfChanged = false;
      };

      Service = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${pkgs.coreutils}/bin/true";
        ExecStop = "${mcpBrowserLifecycle}/bin/mcp-browser-lifecycle cleanup-session";
      };

      Install = {
        WantedBy = [ "sway-session.target" ];
      };
    };
  };
}
