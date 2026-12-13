# Sway Wayland Compositor Home Manager Configuration
# Works with Sway native Wayland session (no XRDP)
#
# ╔══════════════════════════════════════════════════════════════════════════════╗
# ║                  CONFIGURATION MANAGEMENT ARCHITECTURE                       ║
# ║                    (Feature 047 - User Story 2)                              ║
# ╚══════════════════════════════════════════════════════════════════════════════╝
#
# This module provides NIX-MANAGED (static) Sway configuration.
# For runtime-managed (hot-reloadable) settings, use the dynamic config system.
#
# ┌─────────────────────────────────────────────────────────────────────────────┐
# │ CONFIGURATION PRECEDENCE (from lowest to highest priority):                 │
# │                                                                              │
# │  1. Nix Config (this file)         → System defaults, stable settings       │
# │  2. Runtime Config                  → ~/.config/sway/*.{toml,json}          │
# │  3. Project Overrides               → ~/.config/sway/projects/<name>.json   │
# │                                                                              │
# │ Higher precedence levels override lower ones. Runtime changes take effect   │
# │ via `i3pm config reload` without NixOS rebuild.                             │
# └─────────────────────────────────────────────────────────────────────────────┘
#
# ┌─────────────────────────────────────────────────────────────────────────────┐
# │ DECISION TREE: Where should I put my configuration?                         │
# │                                                                              │
# │ ┌─ Is this setting system-wide and STABLE (rarely changes)?                 │
# │ │                                                                            │
# │ ├─ YES → Use this Nix file                                                  │
# │ │  Examples:                                                                │
# │ │    • Package installation (pkgs.sway, pkgs.terminal)                      │
# │ │    • Service configuration (systemd units, startup commands)              │
# │ │    • Display/output configuration (resolution, scaling)                   │
# │ │    • Base keybindings that never change (Mod+Return for terminal)         │
# │ │                                                                            │
# │ └─ NO → Does it CHANGE FREQUENTLY during development/testing?               │
# │    │                                                                         │
# │    ├─ YES → Use runtime config (hot-reloadable)                             │
# │    │  Location: ~/.config/sway/keybindings.toml or window-rules.json        │
# │    │  Command: i3pm config reload (no rebuild needed!)                      │
# │    │  Examples:                                                             │
# │    │    • Custom keybindings you're experimenting with                      │
# │    │    • Window rules for floating/sizing/positioning                      │
# │    │    • Workspace-to-output assignments (if you have multiple monitors)   │
# │    │                                                                         │
# │    └─ NO → Does it apply ONLY to specific projects?                         │
# │       │                                                                      │
# │       └─ YES → Use project overrides                                        │
# │          Location: ~/.config/sway/projects/<project-name>.json              │
# │          Command: pswitch <project> (auto-applies overrides)                │
# │          Examples:                                                          │
# │            • Project-specific keybindings (Mod+n → edit project file)       │
# │            • Project-aware window rules (calculator bigger in data-science) │
# │            • Workspace layouts for specific workflows                       │
# └─────────────────────────────────────────────────────────────────────────────┘
#
# ┌─────────────────────────────────────────────────────────────────────────────┐
# │ WHAT'S IN THIS FILE (Nix-managed):                                          │
# │                                                                              │
# │  ✓ Package installation (sway, terminal emulator, compositor packages)      │
# │  ✓ System services (daemon startup, systemd units)                          │
# │  ✓ Display configuration (resolution, scaling, output setup)                │
# │  ✓ Input devices (touchpad, keyboard base settings)                         │
# │  ✓ Base keybindings (stable shortcuts that never change)                    │
# │  ✓ Essential window rules (for system UI like walker, fzf)                  │
# │  ✓ Startup commands (service initialization)                                │
# │  ✓ Bar configuration (swaybar via separate module)                          │
# └─────────────────────────────────────────────────────────────────────────────┘
#
# ┌─────────────────────────────────────────────────────────────────────────────┐
# │ WHAT'S NOT IN THIS FILE (Runtime-managed via Feature 047):                  │
# │                                                                              │
# │  ✗ Custom user keybindings         → ~/.config/sway/keybindings.toml        │
# │  ✗ User window rules                → ~/.config/sway/window-rules.json      │
# │  ✗ Workspace assignments            → ~/.config/sway/workspace-assignments. │
# │  ✗ Project-specific overrides       → ~/.config/sway/projects/*.json        │
# │  ✗ Color schemes (user preference)  → Runtime config                        │
# │  ✗ Font size tweaks                 → Runtime config                        │
# └─────────────────────────────────────────────────────────────────────────────┘
#
# ┌─────────────────────────────────────────────────────────────────────────────┐
# │ HOW TO MODIFY SETTINGS:                                                      │
# │                                                                              │
# │ For Nix-managed settings (this file):                                       │
# │   1. Edit this file: nvim /etc/nixos/home-modules/desktop/sway.nix          │
# │   2. Test: sudo nixos-rebuild dry-build --flake .#thinkpad                   │
# │   3. Apply: sudo nixos-rebuild switch --flake .#thinkpad                     │
# │   4. Restart Sway (Mod+Shift+r) to apply changes                             │
# │                                                                              │
# │ For runtime-managed settings (Feature 047):                                 │
# │   1. Edit config: i3pm config edit keybindings  (or manual)                 │
# │   2. Validate: i3pm config validate                                          │
# │   3. Apply: i3pm config reload  (changes take effect immediately!)           │
# │   4. Rollback if needed: i3pm config rollback <commit-hash>                  │
# │                                                                              │
# │ See documentation: /etc/nixos/specs/047-create-a-new/quickstart.md          │
# └─────────────────────────────────────────────────────────────────────────────┘
#
{ config, lib, pkgs, osConfig ? null, ... }:

let
  # Feature 125: Pass hostName for host-specific parameterization
  hostName = if osConfig ? networking && osConfig.networking ? hostName then osConfig.networking.hostName else "";

  # Python with evdev, for the long-press-to-right-click daemon. It reads the
  # touch devices directly (the user is in the "input" group) and shells out to
  # dotool to place the click.
  touchLongpressPython = pkgs.python3.withPackages (ps: [ ps.evdev ]);

  # wvkbd with a backtick key added to the main QWERTY layers. Backtick is the
  # tmux/herdr prefix, so it must be reachable without switching to the symbols
  # layer. We add a 1.0-wide grave key left of the spacebar and shrink the
  # spacebar 4.0 -> 3.0 so each affected row's total width is unchanged.
  wvkbdWithBacktick = pkgs.wvkbd.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      # Portrait main layers (full/full_wide/special) use a 4.0-wide spacebar;
      # the landscape layers (shown on a wide external monitor) use 5.0. Patch
      # both: insert a backtick key and shrink the spacebar by 1.0 so each row's
      # total width is unchanged.
      substituteInPlace layout.mobintl.h \
        --replace-fail '{"", "Tab", 4.0, Code, KEY_SPACE},' \
          '{"`", "~", 1.0, Code, KEY_GRAVE},  {"", "Tab", 3.0, Code, KEY_SPACE},'
      substituteInPlace layout.mobintl.h \
        --replace-fail '{"", "Tab", 5.0, Code, KEY_SPACE},' \
          '{"`", "~", 1.0, Code, KEY_GRAVE},  {"", "Tab", 4.0, Code, KEY_SPACE},'
    '';
  });

  # Sway runtime profile mode:
  # - auto: infer from host
  # - headless: force virtual/headless setup
  # - laptop: single-output laptop defaults
  # - desktop4: 4-monitor desktop layout (Ryzen)
  detectedSwayProfileMode =
    if hostName == "hetzner" then "headless"
    else if hostName == "ryzen" then "desktop4"
    else "laptop";

  # Built-in panels dense enough to want 1.5 rather than the 1.25 default:
  # Surface Laptop 2 (2256x1504, ~201 PPI) and Surface Pro 3 (2160x1440, ~216 PPI).
  hiDpiPanel = builtins.elem hostName [ "surface" "surface-pro3" ];
  swayProfileMode =
    if config.programs.sway-profile.mode == "auto"
    then detectedSwayProfileMode
    else config.programs.sway-profile.mode;

  # Detect headless Sway configuration (Feature 046)
  isHeadless = swayProfileMode == "headless";
  # Detect physical + virtual hybrid display configuration
  isHybrid = swayProfileMode == "hybrid";
  # Detect Ryzen multi-monitor desktop (Feature 001 extension for 4-tier system)
  isRyzen = swayProfileMode == "desktop4";
  # A laptop with a lid + built-in panel (eDP-1) — covers both the "laptop" and
  # "hybrid" profiles (the ThinkPad runs "hybrid": physical panel only). Gates the
  # lid/clamshell display automation (lid bindswitch, exec_always re-layout,
  # monitor-layout-watch). Excluded: Ryzen's "desktop4"
  # (no lid/eDP-1; the handler would mis-tile its monitors) and headless.
  isLaptop = !isHeadless && !isRyzen;
  tailscaleAudioCfg = if osConfig != null then lib.attrByPath [ "services" "tailscaleAudio" ] { } osConfig else { };
  tailscaleAudioEnabled = tailscaleAudioCfg.enable or false;
  tailscaleSinkName = tailscaleAudioCfg.sinkName or "tailscale-rtp";
  nativeQuickshellNotifications =
    (lib.attrByPath [ "programs" "quickshell-runtime-shell" "enable" ] false config)
    && ((lib.attrByPath [ "programs" "quickshell-runtime-shell" "notifications" "backend" ] "native" config) == "native");
  # Single source of truth: maps a monitor role ("primary"/"secondary"/"tertiary"/"quaternary")
  # to a physical output name for the current host. Used by both the daemon-facing
  # workspace-assignments.json (workspaceAssignments below) and the static sway
  # `workspace N output X` directives (workspaceOutputAssign below). Adding a new host
  # or changing role→output mapping happens here in ONE place.
  hostRoleToOutput = role:
    if isRyzen then
      # Physical layout: HDMI-A-1 (left), DP-1 (center), DP-2 (right), DP-3 (optional bottom)
      if role == "primary" then "DP-1"
      else if role == "secondary" then "HDMI-A-1"
      else if role == "tertiary" then "DP-2"
      else "DP-3"
    else if hostName == "surface" then
      if role == "secondary" then "DP-3" else "eDP-1"
    else
      # Laptop default: everything on eDP-1, optional HDMI for secondary
      if role == "secondary" then "HDMI-A-1" else "eDP-1";
  ryzenMonitorProfiles = {
    default = {
      name = "default";
      description = "Full Ryzen desktop layout (HDMI-A-1, DP-1, DP-2)";
      default = true;
      outputs = [
        {
          name = "HDMI-A-1";
          enabled = true;
          scale = 1.0;
          position = {
            x = 0;
            y = 0;
            width = 1920;
            height = 1200;
          };
        }
        {
          name = "DP-1";
          enabled = true;
          scale = 1.0;
          position = {
            x = 1920;
            y = 0;
            width = 1920;
            height = 1200;
          };
        }
        {
          name = "DP-2";
          enabled = true;
          scale = 1.0;
          position = {
            x = 3840;
            y = 0;
            width = 1920;
            height = 1200;
          };
        }
      ];
    };
    dual = {
      name = "dual";
      description = "Dual monitor mode (HDMI-A-1 + DP-1, DP-2 disabled)";
      outputs = [
        {
          name = "HDMI-A-1";
          enabled = true;
          scale = 1.0;
          position = {
            x = 0;
            y = 0;
            width = 1920;
            height = 1200;
          };
        }
        {
          name = "DP-1";
          enabled = true;
          scale = 1.0;
          position = {
            x = 1920;
            y = 0;
            width = 1920;
            height = 1200;
          };
        }
        {
          name = "DP-2";
          enabled = false;
          scale = 1.0;
          position = {
            x = 0;
            y = 0;
            width = 1920;
            height = 1200;
          };
        }
      ];
    };
    single = {
      name = "single";
      description = "Manual single-monitor mode (DP-1 only)";
      outputs = [
        {
          name = "HDMI-A-1";
          enabled = false;
          scale = 1.0;
          position = {
            x = 0;
            y = 0;
            width = 1920;
            height = 1200;
          };
        }
        {
          name = "DP-1";
          enabled = true;
          scale = 1.25;
          position = {
            x = 0;
            y = 0;
            width = 1920;
            height = 1200;
          };
        }
        {
          name = "DP-2";
          enabled = false;
          scale = 1.0;
          position = {
            x = 3840;
            y = 0;
            width = 1920;
            height = 1200;
          };
        }
      ];
    };
    ipad = {
      name = "ipad";
      description = "iPad Pro 12.9\" 5th gen via Moonlight (DP-1 @ 1600x1200 4:3 @ 1.25x — fills iPad screen)";
      outputs = [
        {
          name = "HDMI-A-1";
          enabled = false;
          scale = 1.0;
          position = {
            x = 0;
            y = 0;
            width = 1920;
            height = 1200;
          };
        }
        {
          name = "DP-1";
          enabled = true;
          scale = 1.25;
          position = {
            x = 0;
            y = 0;
            width = 1600;
            height = 1200;
          };
        }
        {
          name = "DP-2";
          enabled = false;
          scale = 1.0;
          position = {
            x = 3840;
            y = 0;
            width = 1920;
            height = 1200;
          };
        }
      ];
    };
  };
  surfaceMonitorProfiles = {
    extended = {
      name = "extended";
      description = "Extended desktop (HP E202 above Surface Laptop)";
      default = true;
      outputs = [
        {
          name = "DP-3";
          enabled = true;
          scale = 1.0;
          position = {
            x = 0;
            y = 0;
            width = 1600;
            height = 900;
          };
        }
        {
          name = "eDP-1";
          enabled = true;
          scale = 1.5;
          position = {
            x = 0;
            y = 900;
            width = 2256;
            height = 1504;
          };
        }
      ];
    };
    clamshell = {
      name = "clamshell";
      description = "External HP monitor only (DP-3)";
      outputs = [
        {
          name = "DP-3";
          enabled = true;
          scale = 1.0;
          position = {
            x = 0;
            y = 0;
            width = 1600;
            height = 900;
          };
        }
        {
          name = "eDP-1";
          enabled = false;
          scale = 1.5;
          position = {
            x = 0;
            y = 900;
            width = 2256;
            height = 1504;
          };
        }
      ];
    };
    laptop = {
      name = "laptop";
      description = "Surface Laptop built-in display only (eDP-1)";
      outputs = [
        {
          name = "eDP-1";
          enabled = true;
          scale = 1.5;
          position = {
            x = 0;
            y = 0;
            width = 2256;
            height = 1504;
          };
        }
        {
          name = "DP-3";
          enabled = false;
          scale = 1.0;
          position = {
            x = 0;
            y = 0;
            width = 1600;
            height = 900;
          };
        }
      ];
    };
  };
  managedMonitorProfiles =
    if isRyzen then ryzenMonitorProfiles
    else if hostName == "surface" then surfaceMonitorProfiles
    else { };
  managedProfileDefault =
    if isRyzen then "default"
    else if hostName == "surface" then "extended"
    else "";
  hasManagedMonitorProfiles = (builtins.length (builtins.attrNames managedMonitorProfiles)) > 0;

  # Generate profile files for headless mode
  monitorProfileFiles =
    lib.listToAttrs (map (name: {
      name = "sway/monitor-profiles/${name}.json";
      value = {
        text = builtins.toJSON (managedMonitorProfiles.${name});
        force = true;
      };
    }) (builtins.attrNames managedMonitorProfiles));
  # Feature 001: Import validated application definitions with monitor role preferences
  appRegistryData = import ./app-registry-data.nix { inherit lib hostName; };

  # Feature 001: Generate workspace-to-monitor assignments from app registry
  # This creates the declarative workspace-assignments.json that the daemon reads
  # to determine which monitor role (primary/secondary/tertiary) each workspace should use
  workspaceAssignments = let
    # Single source of truth lives at the top of this file (hostRoleToOutput)
    monitorRoleToOutput = hostRoleToOutput;

    # Fallback outputs (avoid including primary in the list)
    fallbackOutputs = primary:
      if isRyzen then
        builtins.filter (o: o != primary) [ "DP-1" "HDMI-A-1" "DP-2" "DP-3" ]
      else if hostName == "surface" then
        builtins.filter (o: o != primary) [ "eDP-1" "DP-3" ]
      else
        builtins.filter (o: o != primary) [ "eDP-1" "HDMI-A-1" ];

    # Resolve monitor role: use explicit value or infer from workspace number
    # Feature 001 US1: WS 1-2 → primary, WS 3-5 → secondary, WS 6+ → tertiary
    resolveMonitorRole = entry:
      if entry ? preferred_monitor_role && entry.preferred_monitor_role != null
      then entry.preferred_monitor_role
      else if entry.preferred_workspace <= 2 then "primary"
      else if entry.preferred_workspace <= 5 then "secondary"
      else "tertiary";

    # Build a workspace assignment entry from an app or PWA
    mkAssignment = name: entry: let
      role = resolveMonitorRole entry;
      output = monitorRoleToOutput role;
    in {
      workspace_number = entry.preferred_workspace;
      app_name = name;
      monitor_role = role;
      primary_output = output;
      fallback_outputs = fallbackOutputs output;
      auto_reassign = true;
      source = "nix";
    };

    assignableApps = builtins.filter (
      app: app ? preferred_workspace && app.preferred_workspace > 0
    ) appRegistryData.workspaceOwningApplications;
  in {
    version = "1.0";
    # Feature 001: Explicit output preferences to ensure deterministic role→output mapping
    # Without this, the daemon falls back to connection order which can vary
    output_preferences =
      if isRyzen then {
        # Physical layout: HDMI-A-1 (left), DP-1 (center), DP-2 (right), DP-3 (bottom)
        primary = [ "DP-1" ];
        secondary = [ "HDMI-A-1" ];
        tertiary = [ "DP-2" ];
      }
      else {
        # Standard laptop with optional external monitor
        primary = [ "eDP-1" ];
        secondary = [ "HDMI-A-1" "DP-1" "DP-2" ];
        tertiary = [ ];
      };
    assignments =
      # App registry assignments
      (map (app: mkAssignment app.name app) assignableApps);
  };
in
{
  # Import keybindings from separate module (moved from dynamic config to static Nix)
  imports = [
    ({ lib, ... }: {
      options.programs.sway-profile.mode = lib.mkOption {
        type = lib.types.enum [ "auto" "headless" "hybrid" "laptop" "desktop4" ];
        default = "auto";
        description = ''
          Select Sway layout/runtime profile.
          `auto` preserves existing hostname-based behavior.
          `laptop` forces single-display defaults.
          `desktop4` forces the 4-monitor desktop layout.
        '';
      };
    })
    ./sway-keybindings.nix
  ];
  # Sway window manager configuration via home-manager
  wayland.windowManager.sway = {
    enable = true;
    package = pkgs.sway;

    # Sway uses identical config syntax to i3 (FR-023)
    config = {
      # Modifier key (Mod4 = Super/Command key on Mac)
      modifier = "Mod4";

      # Terminal (Meta+Return) - using the daemon-owned launcher for project context
      terminal = "i3pm launch open terminal";

      # Application menu (Meta+D) - QuickShell primary launcher, Walker fallback on Alt+Space
      menu = "toggle-app-launcher";

      # Font with Font Awesome icons - reduced size for compact status bar
      fonts = {
        names = [ "monospace" "Font Awesome 6 Free" ];
        size = 8.0;
      };

      # Border settings - keep titlebars disabled; border width handled by sway-config-manager
      window = {
        titlebar = false;
      };

      floating = {
        titlebar = false;
      };

      # Focus behavior - must be in config block to override home-manager defaults
      # (extraConfig settings come after home-manager defaults and don't override them)
      focus = {
        # Focus only changes on mouse click, not hover. follow-mouse ("yes") was
        # tried in commit fecea752 to make pointer-driven overlays (swipe-up
        # exposé, launcher) open on the cursor's monitor, but with the Quickshell
        # Top-layer bars it caused hover "pulsation": the cursor over a bar drove
        # rapid pointer enter/leave churn, flipping each chip's containsMouse on
        # and off so buttons flickered "as if clicked" and ate real clicks.
        # Reverted to "no".
        followMouse = "no";
        mouseWarping = "output";  # Move cursor to output center on keyboard focus change
      };

      # Output configuration (FR-005, FR-006)
      output = if isRyzen then {
        # Ryzen multi-monitor desktop layout (Feature 001).
        # Physical layout (left → right): HDMI-A-1 | DP-1 (primary) | DP-2,
        # with DP-3 below DP-1 when present. Full/dual/single layouts remain
        # selectable through the managed monitor profiles.
        "DP-1" = {
          mode = "1920x1200@60Hz";
          position = "1920,0";
          scale = "1.0";
        };
        "HDMI-A-1" = {
          mode = "1920x1200@60Hz";
          position = "0,0";
          scale = "1.0";
        };
        "DP-2" = {
          mode = "1920x1200@60Hz";
          position = "3840,0";
          scale = "1.0";
        };
        "DP-3" = {
          mode = "1920x1080@60Hz";
          position = "1920,1200";
          scale = "1.0";
        };
      } else if isHybrid then {
        # External monitors are configured dynamically by the lid-clamshell
        # handler (connector-agnostic — the dock/port assigns DP-5/6/7/HDMI
        # unpredictably), so no external is hardcoded here. eDP-1 defaults to the
        # origin; the handler tiles externals and repositions the panel on lid
        # open/close.
        "eDP-1" = {
          scale = "1.25";
          position = "0,0";
        };
      } else ({
        # Standard laptop display.
        # ThinkPad: 1920x1200 @ ~162 PPI — 1.25 gives comfortable UI size.
        # Surface Laptop 2: 2256x1504 @ ~201 PPI — at 1.25 the effective density
        # is still ~161 DPI so everything reads small. 1.5 (1504x1003 logical,
        # ~134 effective DPI) is the comfort/quality sweet spot: fractional-
        # scale-v1 keeps native Wayland clients (Firefox 146+, Chrome/Ozone)
        # pixel-sharp, so quality is preserved.
        # Surface Pro 3: 2160x1440 @ ~216 PPI — denser still than the Laptop 2,
        # so it takes the same 1.5 (1440x960 logical, ~144 effective DPI).
        "eDP-1" = {
          scale = if hiDpiPanel then "1.5" else "1.25";
          position = if hostName == "surface" then "0,900" else "0,0";
        };

        # External monitor (auto-detect, 1:1 scaling), right of the built-in
        # panel (1920/1.25 = 1536, 2256/1.5 = 1504, 2160/1.5 = 1440 logical px).
        "HDMI-A-1" = {
          scale = "1.0";
          mode = "1920x1080@60Hz";
          position =
            if hostName == "surface" then "1504,0"
            else if hostName == "surface-pro3" then "1440,0"
            else "1536,0";
        };
      } // lib.optionalAttrs (hostName == "surface") {
        # HP E202 external monitor directly above the Surface Laptop panel (1600x900 @ 1.0x native)
        "DP-3" = {
          scale = "1.0";
          mode = "1600x900@60Hz";
          position = "0,0";
        };
      });

      # Input configuration (FR-006)
      input =
        {
        # Touchpad configuration
        "type:touchpad" = {
          natural_scroll = "enabled";   # Natural scrolling
          scroll_method = "two_finger";  # Enable two-finger scrolling
          tap = "enabled";               # Tap-to-click
          tap_button_map = "lrm";        # Two-finger right-click
          dwt = "enabled";               # Disable while typing
          middle_emulation = "enabled";  # Three-finger middle-click
        };

        # Keyboard configuration
        "type:keyboard" = {
          xkb_layout = "us";
          repeat_delay = "300";
          repeat_rate = "50";
        };
      } // lib.optionalAttrs (hostName == "thinkpad") {
        # Sunshine exposes uinput mouse passthrough devices while the host
        # service is running. On the local ThinkPad session those virtual
        # pointers can race the real touchpad/TrackPoint and make client hover
        # state oscillate, especially in Wayland Chrome and layer-shell UI.
        # Keep keyboard passthrough available, but quarantine the mouse sources.
        "48879:57005:Mouse_passthrough" = {
          events = "disabled";
        };
        "48879:57005:Mouse_passthrough_(absolute)" = {
          events = "disabled";
        };
      };

      # Feature 001: Declarative workspace-to-monitor assignments
      # Generates `workspace N output X` directives from app registry data.
      # Role→output mapping comes from hostRoleToOutput at the top of this file.
      # Replaces Feature 049's hardcoded assignments (workspaces 1-9 only) with
      # a complete declarative system for all workspaces (1-70+).
      workspaceOutputAssign = map (assignment: {
        workspace = toString assignment.workspace_number;
        output = hostRoleToOutput assignment.monitor_role;
      }) workspaceAssignments.assignments;

      # ═══════════════════════════════════════════════════════════════════════════
      # KEYBINDINGS (Static Nix Configuration)
      # ═══════════════════════════════════════════════════════════════════════════
      #
      # Keybindings are now defined in sway-keybindings.nix and managed statically.
      # This simplifies the configuration stack by removing the dynamic keybinding
      # layer while keeping window rules and projects fully dynamic.
      #
      # To edit keybindings:
      #   • Edit: /etc/nixos/home-modules/desktop/sway-keybindings.nix
      #   • Test: home-manager build
      #   • Apply: home-manager switch (or nixos-rebuild switch for system changes)
      #
      # Keybindings are imported via the imports section at the top of this file.
      # ═══════════════════════════════════════════════════════════════════════════
      # (Keybindings defined in sway-keybindings.nix)

      # ORIGINAL home-manager keybindings (commented out for Feature 047):
      # All keybindings below have been moved to ~/.local/share/sway-config-manager/templates/keybindings.toml
      # and are now managed dynamically. To restore static keybindings, remove lib.mkForce above.
      #
      # keybindings = let
      #   mod = config.wayland.windowManager.sway.config.modifier;
      # in lib.mkOptionDefault {
      #   # Terminal (uses config.terminal which calls app-launcher-wrapper)
      #   "${mod}+Return" = "exec $terminal";

      #   # Application launcher (rofi for headless, walker for M1)
      #   "${mod}+d" = "exec $menu";
      #   "Mod1+space" = "exec $menu";  # Alternative: Alt+Space

      #         # Window management
      #         "${mod}+Shift+q" = "kill";
      #         "${mod}+Escape" = "kill";  # Alternative kill binding
      # 
      #         # Focus movement (arrow keys)
      #         "${mod}+Left" = "focus left";
      #         "${mod}+Down" = "focus down";
      #         "${mod}+Up" = "focus up";
      #         "${mod}+Right" = "focus right";
      # 
      #         # Move focused window (arrow keys)
      #         "${mod}+Shift+Left" = "move left";
      #         "${mod}+Shift+Down" = "move down";
      #         "${mod}+Shift+Up" = "move up";
      #         "${mod}+Shift+Right" = "move right";
      # 
      #         # Split orientation
      #         "${mod}+h" = "split h";
      #         "${mod}+Shift+bar" = "split v";
      # 
      #         # Fullscreen
      #         "${mod}+f" = "fullscreen toggle";
      # 
      #         # Container layout
      #         "${mod}+s" = "layout stacking";
      #         "${mod}+w" = "layout tabbed";
      #         "${mod}+e" = "layout toggle split";
      # 
      #         # Toggle floating
      #         "${mod}+Shift+space" = "floating toggle";
      #         "${mod}+space" = "focus mode_toggle";
      # 
      #         # Scratchpad
      #         "${mod}+Shift+minus" = "move scratchpad";
      #         "${mod}+minus" = "scratchpad show";
      # 
      #         # Workspace switching (Ctrl+1-9) - parallel to Hetzner
      #         "Control+1" = "workspace number 1";
      #         "Control+2" = "workspace number 2";
      #         "Control+3" = "workspace number 3";
      #         "Control+4" = "workspace number 4";
      #         "Control+5" = "workspace number 5";
      #         "Control+6" = "workspace number 6";
      #         "Control+7" = "workspace number 7";
      #         "Control+8" = "workspace number 8";
      #         "Control+9" = "workspace number 9";
      # 
      #         # Move container to workspace
      #         "${mod}+Shift+1" = "move container to workspace number 1";
      #         "${mod}+Shift+2" = "move container to workspace number 2";
      #         "${mod}+Shift+3" = "move container to workspace number 3";
      #         "${mod}+Shift+4" = "move container to workspace number 4";
      #         "${mod}+Shift+5" = "move container to workspace number 5";
      #         "${mod}+Shift+6" = "move container to workspace number 6";
      #         "${mod}+Shift+7" = "move container to workspace number 7";
      #         "${mod}+Shift+8" = "move container to workspace number 8";
      #         "${mod}+Shift+9" = "move container to workspace number 9";
      # 
      #         # Application launchers (Feature 035: Registry-based)
      #         "${mod}+c" = "exec i3pm launch open code";
      #         "${mod}+g" = "exec ~/.local/bin/app-launcher-wrapper.sh lazygit";
      #         "${mod}+y" = "exec ~/.local/bin/app-launcher-wrapper.sh yazi";
      #         "${mod}+b" = "exec ~/.local/bin/app-launcher-wrapper.sh btop";
      #         "${mod}+k" = "exec ~/.local/bin/app-launcher-wrapper.sh k9s";
      #         "${mod}+Shift+Return" = "exec ~/.local/bin/app-launcher-wrapper.sh terminal";
      # 
      #         # Monitor detection/workspace reassignment
      #         "${mod}+Shift+m" = "exec ~/.config/i3/scripts/reassign-workspaces.sh";
      # 
      #         # Reload/restart
      #         "${mod}+Shift+c" = "reload";
      #         "${mod}+Shift+r" = "restart";
      #         "${mod}+Shift+e" = "exec swaymsg exit";
      # 
      #         # Screenshots (grim + slurp for Wayland)
      #         "Print" = "exec grim -o $(swaymsg -t get_outputs | ${pkgs.jq}/bin/jq -r '.[] | select(.focused) | .name') - | wl-copy";
      #         "${mod}+Print" = "exec grim -g \"$(swaymsg -t get_tree | ${pkgs.jq}/bin/jq -r '.. | select(.focused?) | .rect | \"\\(.x),\\(.y) \\(.width)x\\(.height)\"')\" - | wl-copy";
      #         "${mod}+Shift+x" = "exec grim -g \"$(slurp)\" - | wl-copy";
      #       };

      # ═══════════════════════════════════════════════════════════════════════════
      # WINDOW RULES (Nix-Managed - Essential System UI Only)
      # ═══════════════════════════════════════════════════════════════════════════
      #
      # NOTE: Only SYSTEM UI window rules belong here (launcher, system dialogs).
      # These are essential for the window manager to function correctly.
      #
      # For USER-DEFINED window rules (floating, sizing, positioning), use runtime config:
      #   • Edit: ~/.config/sway/window-rules.json
      #   • Reload: i3pm config reload
      #   • Examples: Calculator floating, Firefox on workspace 3, etc.
      #
      # ═══════════════════════════════════════════════════════════════════════════
      window.commands = [
        # Walker launcher - floating, centered, no border
        {
          criteria = { app_id = "walker"; };
          command = "floating enable, border pixel 0, move position center, mark _global_ui";
        }

        # Floating terminal
        {
          criteria = { app_id = "floating_terminal"; };
          command = "floating enable";
        }

        # FZF launcher - floating, centered, no border
        {
          criteria = { instance = "fzf-launcher"; };
          command = "floating enable, border pixel 0, move position center, mark _global_ui";
        }

        # FZF file search - floating with preview
        # Note: Ghostty app_id is always com.mitchellh.ghostty, so we match by title
        # Large size for comfortable preview pane
        {
          criteria = { app_id = "com.mitchellh.ghostty"; title = "^FZF File Search$"; };
          command = "floating enable, border pixel 2, mark _file_search, resize set width 1800 px height 1000 px, move position center";
        }

        # Blueman Bluetooth Manager - floating window
        {
          criteria = { app_id = ".blueman-manager-wrapped"; };
          command = "floating enable";
        }

        # PulseAudio Volume Control - floating window
        {
          criteria = { app_id = "pavucontrol"; };
          command = "floating enable";
        }

        # Network Manager Connection Editor - floating window
        {
          criteria = { app_id = "nm-connection-editor"; };
          command = "floating enable";
        }

        # GNOME Calendar - floating window
        {
          criteria = { app_id = "org.gnome.Calendar"; };
          command = "floating enable";
        }

        # System-UI floating rules — migrated from the retired sway-config-manager
        # daemon (which applied them at window::new via a JSON rules file). Static
        # for_window rules apply at map time, so no tile-then-float jump.
        # 1Password 8 on native Wayland reports app_id "com.onepassword.OnePassword"
        # and maps with an empty initial title. Float and center all 1Password
        # windows/prompts on the current workspace (without forcing a move to WS 22)
        # so authorization dialogs appear over the active app and return focus back
        # to it when dismissed. Explicit `i3pm launch open 1password` launches are
        # routed to WS 22 by i3-project-event-daemon via launch-notification correlation.
        {
          criteria = { app_id = "^(com\\.onepassword\\.OnePassword|1[Pp]assword)$"; };
          command = "floating enable, move position center";
        }
        {
          criteria = { app_id = "^(com\\.onepassword\\.OnePassword|1[Pp]assword)$"; title = "^Quick Access"; };
          command = "floating enable, sticky enable, move position center";
        }
        {
          criteria = { app_id = "^(com\\.onepassword\\.OnePassword|1[Pp]assword)$"; title = "^Unlock"; };
          command = "floating enable, sticky enable, move position center, focus";
        }
        {
          criteria = { app_id = "^lxqt-policykit-agent$"; };
          command = "floating enable, sticky enable, move position center, focus";
        }
        {
          criteria = { app_id = "^scratchpad-terminal(-[a-z0-9-]+)?$"; };
          command = "floating enable, resize set width 1200 px height 600 px, move position center, move scratchpad";
        }

      ];

      # Startup commands (FR-015)
      startup = [
        # D-Bus activation environment for portals and Wayland-aware user services.
        { command = "XDG_CURRENT_DESKTOP=sway XDG_SESSION_TYPE=wayland ${pkgs.dbus}/bin/dbus-update-activation-environment --systemd WAYLAND_DISPLAY DISPLAY SWAYSOCK XDG_CURRENT_DESKTOP XDG_SESSION_TYPE"; }

        # Import Wayland/Sway environment for systemd services and shells
        # SWAYSOCK is needed for swaymsg commands in terminals
        { command = "systemctl --user set-environment XDG_CURRENT_DESKTOP=sway XDG_SESSION_TYPE=wayland"; }
        { command = "systemctl --user import-environment WAYLAND_DISPLAY DISPLAY SWAYSOCK"; }

        # Export Wayland environment to tmux global environment for clipboard access
        # This ensures clipboard scripts can find WAYLAND_DISPLAY even in sessions
        # started before Sway or from processes without inherited environment
        { command = "${pkgs.tmux}/bin/tmux set-environment -g WAYLAND_DISPLAY \"$WAYLAND_DISPLAY\" 2>/dev/null || true"; }
        { command = "${pkgs.tmux}/bin/tmux set-environment -g XDG_RUNTIME_DIR \"$XDG_RUNTIME_DIR\" 2>/dev/null || true"; }
        { command = "${pkgs.tmux}/bin/tmux set-environment -g SWAYSOCK \"$SWAYSOCK\" 2>/dev/null || true"; }
      ] ++ lib.optionals isRyzen [
        # Re-apply the selected daemon monitor profile after sway reloads. Ryzen
        # uses static desktop profiles, not the ThinkPad lid/clamshell handler.
        { command = "~/.local/bin/monitor-profile-reconcile --once"; always = true; }
      ] ++ lib.optionals isLaptop [
        # Re-apply the display layout on EVERY sway reload (exec_always). A reload
        # re-runs the static output config, which pins eDP-1 at 0,0 and leaves a
        # connected external also at 0,0 — i.e. mirrored. home-manager switch
        # reloads sway, so without this a rebuild silently reverts extended ->
        # duplicate. `auto` picks open/clamshell from the live lid state. The
        # hot-plug watcher (below) handles connect/disconnect separately.
        # Laptop-only — see isLaptop.
        { command = "~/.local/bin/lid-clamshell auto"; always = true; }
      ] ++ lib.optionals (!isHeadless) [
        # Re-bind touchscreens/styli to their outputs on EVERY sway reload.
        # touch-map applies its bindings over IPC, and a reload re-reads the
        # static config and drops them — so without exec_always, Mod+Shift+C (or
        # any home-manager switch) silently returns touch to spanning the whole
        # desktop. The sleep lets the display layout above settle first, so the
        # mapper sees the final set of active outputs; the hot-plug watcher
        # covers connect/disconnect, which a reload does not signal.
        { command = "sleep 2 && ~/.local/bin/touch-map"; always = true; }
      ];
      # NOTE: login-time + hot-plug display layout is handled by the
      # monitor-layout-watch user service (connector-agnostic), not a startup
      # exec — see systemd.user.services.monitor-layout-watch below.

      # Bar configuration will be provided by swaybar.nix
      bars = [];
    };

    # Extra Sway config for features not exposed by home-manager
    extraConfig = ''
      ${lib.optionalString isLaptop ''
        # Lid close/open -> clamshell handler. On close with an external display
        # connected AND power plugged in, the external becomes the sole/primary
        # monitor (laptop panel disabled, machine stays awake); on battery it
        # suspends; with no external the hidden panel is dropped and logind's lid
        # policy governs. On open the dual-monitor layout is restored. --locked so
        # it still runs while the session is locked. Laptop-only: a desktop has no
        # lid and the handler would mis-tile its monitors.
        bindswitch --locked lid:on exec ~/.local/bin/lid-clamshell close
        bindswitch --locked lid:off exec ~/.local/bin/lid-clamshell open
      ''}
      ${lib.optionalString (!isHeadless) ''
        # Dictation trigger reachable from the Magic Trackpad in clamshell mode
        # (laptop keyboard / Copilot key are closed). HOLDING 4 fingers still
        # toggles voxtype recording — a distinct gesture type (not a swipe, not a
        # pinch) so it can't be confused with the swipe gestures (keyboard /
        # window switcher). The dictation script prefers the Jabra mic when
        # connected. Works on any touchpad, so it also works with the lid open as
        # a hands-free alternative to the Copilot key.
        bindgesture hold:4 exec ~/.local/bin/dictation toggle

        # On-screen keyboard toggle for clamshell typing with the trackpad
        # (4-finger swipe down; the Quickshell bar also has a keyboard button).
        bindgesture swipe:4:down exec ~/.local/bin/osk-toggle

        # 3-finger swipe up toggles the full-screen window-switcher exposé: swipe
        # up to open, swipe up again to dismiss (plus the on-overlay Done pill,
        # Esc, and click-outside). Touchpad-only — the on-screen Done pill covers
        # the glass touchscreen, which sway bindgesture does not see.
        bindgesture swipe:3:up exec show-window-switcher-action toggle

        # 3-finger horizontal swipe = browser history navigation (macOS-style:
        # swipe right -> back, swipe left -> forward). Scoped to browser windows
        # by browser-nav, so it's a no-op in terminals/editors. 2-finger is left
        # to libinput as scroll; 3-finger is the free gesture slot on this pad.
        bindgesture swipe:3:right exec ~/.local/bin/browser-nav back
        bindgesture swipe:3:left exec ~/.local/bin/browser-nav forward

        # 4-finger horizontal swipe = window focus history (across windows),
        # mirroring the 3-finger browser history: swipe right -> previous (last)
        # window, swipe left -> forward again. Driven by the focus-history daemon.
        bindgesture swipe:4:right exec ~/.local/bin/focus-history back
        bindgesture swipe:4:left exec ~/.local/bin/focus-history forward

        # 3-finger swipe down = press Enter, to submit dictated text (or any
        # focused prompt/field) with no physical keyboard in clamshell mode.
        bindgesture swipe:3:down exec ~/.local/bin/tap-key enter
      ''}

      # Application menu launcher - QuickShell primary launcher, Walker fallback on Alt+Space
      set $menu toggle-app-launcher

      # Define modifier key for dynamic keybindings (Feature 047)
      set $mod Mod4

      # Focus settings - auto-focus newly launched windows
      # Feature: Auto-focus apps launched via Walker across all displays
      # Benefit: Provides immediate feedback when launching apps from Walker
      # Behavior: Workspace automatically switches to show newly launched app
      focus_on_window_activation focus

      # NOTE: focus_follows_mouse and mouse_warping are now set in config.focus block
      # to properly override home-manager defaults (see lines 415-420)

      # Cursor theme + base size. sway renders the cursor scaled by the scale of
      # whichever output it is currently over, so this 24px base becomes ~60px on
      # the Samsung 55" 4K TV (scale 2.5) and ~30px on the 1.25x panels — i.e. the
      # cursor is automatically proportional to each display. The explicit theme is
      # the real fix for the previously tiny/blurry default cursor; the 24px base
      # keeps it from being oversized. Keep in sync with XCURSOR_THEME/SIZE in env.
      seat * xcursor_theme Bibata-Modern-Classic 24

      # Workspace names - numbers only for clean display
      set $ws1 "1"
      set $ws2 "2"
      set $ws3 "3"
      set $ws4 "4"
      set $ws5 "5"
      set $ws6 "6"
      set $ws7 "7"
      set $ws8 "8"
      set $ws9 "9"

      # PWA Workspace Assignments - REMOVED (Feature 053)
      #
      # ═══════════════════════════════════════════════════════════════════════════
      # FEATURE 053: Event-Driven Workspace Assignment Enhancement
      # ═══════════════════════════════════════════════════════════════════════════
      #
      # ROOT CAUSE FIX: Native Sway `assign` rules suppress window creation events,
      # preventing the i3-project-event-daemon from receiving window::new IPC events.
      # This caused PWAs to appear without triggering event handlers for project
      # assignment and window tracking.
      #
      # SOLUTION: Remove ALL native assignment rules and consolidate to single
      # event-driven mechanism in i3-project-event-daemon. Workspace assignments
      # are now managed via:
      #   - Priority 0: Launch notification (matched_launch.workspace_number)
      #   - Priority 1: App-specific handlers (VS Code title parsing)
      #   - Priority 2: I3PM_TARGET_WORKSPACE environment variable
      #   - Priority 3: I3PM_APP_NAME registry lookup
      #   - Priority 4: Window class matching (exact → instance → normalized)
      #
      # All PWA workspace assignments remain in app-registry-data.nix with
      # preferred_workspace field. The daemon reads this and assigns windows
      # via IPC commands instead of Sway's internal assignment logic.
      #
      # Benefits:
      #   • 100% event delivery (no suppressed window::new events)
      #   • Unified assignment mechanism (no conflicts or race conditions)
      #   • Dynamic project-aware workspace assignment
      #   • <100ms assignment latency with launch notification Priority 0
      #
      # Removed rules (now handled by daemon):
      #   • YouTube PWA (FFPWA-01K666N2V6BQMDSBMX3AY74TY7) → workspace 4
      #   • Google AI PWA (FFPWA-01K665SPD8EPMP3JTW02JM1M0Z) → workspace 10
      #   • ChatGPT PWA (FFPWA-01K772ZBM45JD68HXYNM193CVW) → workspace 11
      #   • GitHub Codespaces PWA (FFPWA-01K772Z7AY5J36Q3NXHH9RYGC0) → workspace 2
      #
      # See: /etc/nixos/specs/053-workspace-assignment-enhancement/
      # ═══════════════════════════════════════════════════════════════════════════

      # Feature 062: Project-Scoped Scratchpad Terminal
      # Window rule for floating scratchpad terminal (sizing handled by daemon)
      # Matches by app_id (com.mitchellh.ghostty) AND title "Scratchpad Terminal"
      # Regular Ghostty terminals have different titles (e.g., "Ghostty") and won't match
      # Feature 125: Size/position now handled by daemon based on dock mode
      # - Docked mode: sized to fit available space (left of panel)
      # - Overlay mode: 1100x550 centered on full screen
      for_window [app_id="com.mitchellh.ghostty" title="^Scratchpad Terminal$"] floating enable

      # Feature 125: "📊 Panel" mode REMOVED
      # Focus mode functionality replaced by dock mode toggle (Mod+Shift+M)
      # See toggle-panel-dock-mode script for new implementation
    '';
  };

  # Install Wayland-specific utilities
  home.packages = with pkgs; [
    bibata-cursors   # Crisp HiDPI cursor theme (Bibata-Modern-Classic); scales per-output
    wl-clipboard     # Clipboard utilities (wl-copy, wl-paste)
    grim             # Screenshot tool
    slurp            # Screen area selection
    swaylock         # Screen locker
    swayidle         # Idle management
    wvkbdWithBacktick  # On-screen keyboard (wlroots/Wayland) for clamshell typing
    lisgd            # Touchscreen gesture daemon; sway's bindgesture is touchpad-only
    lxqt.lxqt-policykit  # Polkit authentication agent for fingerprint/password prompts
    # sway-easyfocus now managed by home-manager module (desktop/sway-easyfocus.nix)
  ] ++ lib.optionals isHeadless [
    pkgs.wireplumber  # Provides wpctl for default sink adjustments
  ];

  # Lid open/close handler: clamshell on AC + external, suspend on battery.
  home.file.".local/bin/lid-clamshell" = {
    source = ./scripts/lid-clamshell.sh;
    executable = true;
    force = true;
  };
  # Re-applies the display layout on monitor hot-plug/unplug (sway has no
  # on-output hook; the lid switch only fires on lid changes).
  home.file.".local/bin/monitor-layout-watch" = {
    source = ./scripts/monitor-layout-watch.sh;
    executable = true;
    force = true;
  };
  # Reconciles profile-managed desktop displays (Ryzen) after sway reload or
  # output hot-plug drift. This is intentionally separate from lid-clamshell.
  home.file.".local/bin/monitor-profile-reconcile" = {
    source = ./scripts/monitor-profile-reconcile.sh;
    executable = true;
  };
  # Wireless "extended display" over Chromecast: creates a headless sway output
  # that Chrome's Cast screen can capture (Google Cast has no native extend
  # mode, so a headless output + cast-of-that-output emulates one).
  home.file.".local/bin/cast-extend" = {
    source = ./scripts/cast-extend.sh;
    executable = true;
  };
  # Mic-aware voxtype front-end (prefers Jabra mic; trackpad/bar trigger).
  home.file.".local/bin/dictation" = {
    source = ./scripts/dictation.sh;
    executable = true;
  };
  # On-screen keyboard toggle (wvkbd) for clamshell typing with the trackpad.
  home.file.".local/bin/osk-toggle" = {
    source = ./scripts/osk-toggle.sh;
    executable = true;
  };
  # Trackpad browser history navigation (3-finger swipe -> Alt+Left/Right),
  # scoped to browser windows so it's a no-op elsewhere.
  home.file.".local/bin/browser-nav" = {
    source = ./scripts/browser-nav.sh;
    executable = true;
  };
  # Window focus-history back/forward (4-finger swipe). Daemon tracks focus
  # order; the CLI front-end signals it via a FIFO.
  home.file.".local/bin/focus-history-daemon" = {
    source = ./scripts/focus-history-daemon.sh;
    executable = true;
  };
  home.file.".local/bin/focus-history" = {
    source = ./scripts/focus-history.sh;
    executable = true;
  };
  # Inject keys via dotool for gestures (e.g. submit dictated text with `enter`
  # when there's no physical keyboard in clamshell mode).
  home.file.".local/bin/tap-key" = {
    source = ./scripts/tap-key.sh;
    executable = true;
  };
  # Binds each touchscreen/stylus to the output it physically is, so touch does
  # not span the whole multi-monitor desktop. Also silences the raw Surface
  # digitizer when iptsd is publishing its calibrated virtual twin.
  home.file.".local/bin/touch-map" = {
    source = ./scripts/touch-map.sh;
    executable = true;
  };
  home.file.".local/bin/touch-map-watch" = {
    source = ./scripts/touch-map-watch.sh;
    executable = true;
  };
  # Edge swipes on the glass (OSK, window switcher, browser back/forward).
  # Separate from the sway bindgesture set, which only sees the touchpad.
  home.file.".local/bin/touch-gestures" = {
    source = ./scripts/touch-gestures.sh;
    executable = true;
  };
  # Scales up the outputs that have a touchscreen bound, so the pointer-sized
  # controls in the bars and settings surfaces become finger-sized. Reversible
  # at runtime, unlike baking larger sizes into the Quickshell config.
  home.file.".local/bin/touch-mode" = {
    source = ./scripts/touch-mode.sh;
    executable = true;
  };

  # wvkbd on-screen keyboard, started hidden and toggled via SIGRTMIN. Themed to
  # match the dark Quickshell palette; landscape height tuned for the external
  # monitor. Pointer-driven, so every key is clickable with the Magic Trackpad.
  systemd.user.services.wvkbd = {
    Unit = {
      Description = "wvkbd on-screen keyboard (hidden until toggled)";
      PartOf = [ "graphical-session.target" ];
      After = [ "graphical-session.target" ];
    };
    Service = {
      Type = "simple";
      ExecStart = lib.concatStringsSep " " [
        "${wvkbdWithBacktick}/bin/wvkbd-mobintl"
        "--hidden"
        # Overlay instead of requesting an exclusive zone: the Quickshell bottom
        # bar already owns the bottom exclusive zone, which otherwise collapses
        # wvkbd to zero height so it never renders. Non-exclusive floats it over
        # the bottom of the screen, which is what we want for an OSK anyway.
        "--non-exclusive"
        "-L 240 -H 260 -R 6"
        "--fn 'FiraCode Nerd Font 16'"
        # Colors are rrggbbaa: the background and key fills are semi-transparent
        # so the window underneath shows through, while key text stays fully
        # opaque for readability. (wvkbd's exclusive-zone "push windows" mode does
        # not render here — the Quickshell bottom bar already owns the bottom
        # exclusive zone — so transparency is how we avoid hiding content.)
        "--bg 0d111766 --fg 161f2c99 --fg-sp 11182799"
        "--text e7edf5ff --text-sp e2e8f0ff"
        "--press 2dd4bfcc --press-sp 334155cc"
      ];
      Restart = "on-failure";
      RestartSec = "2";
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  # Watches sway output events and re-applies the display layout on monitor
  # hot-plug/unplug (so a newly-connected external is tiled, not mirrored at 0,0).
  # Also lays out the initial monitor set at login. Laptop-only: it drives the
  # lid-clamshell handler (eDP-1 panel + externals), which would mis-tile a
  # desktop's monitors.
  systemd.user.services.monitor-layout-watch = lib.mkIf isLaptop {
    Unit = {
      Description = "Re-apply display layout on monitor hot-plug (connector-agnostic)";
      PartOf = [ "graphical-session.target" ];
      After = [ "graphical-session.target" ];
      # Restart the watcher whenever its logic changes, so a rebuild re-runs its
      # initial apply_layout (re-extending the displays). The ExecStart points at
      # a stable ~/.local/bin symlink, so without this the unit text is unchanged
      # and home-manager would leave the old watcher running.
      X-Restart-Triggers = [
        "${./scripts/monitor-layout-watch.sh}"
        "${./scripts/lid-clamshell.sh}"
      ];
    };
    Service = {
      Type = "simple";
      ExecStart = "${config.home.homeDirectory}/.local/bin/monitor-layout-watch";
      Restart = "on-failure";
      RestartSec = "3";
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  # Keeps touchscreen/stylus→output bindings correct across monitor and USB
  # hot-plug. Not laptop-gated: a desktop with an external touchscreen (the
  # Verbatim panel on Ryzen) needs exactly the same binding, and the mapper
  # exits quietly on hosts that have no absolute pointing devices at all.
  systemd.user.services.touch-map-watch = lib.mkIf (!isHeadless) {
    Unit = {
      Description = "Bind touchscreens and styli to their own output on hot-plug";
      PartOf = [ "graphical-session.target" ];
      After = [ "graphical-session.target" ];
      # Re-run the initial mapping whenever the logic changes, for the same
      # reason as monitor-layout-watch: ExecStart points at a stable symlink, so
      # the unit text alone would not change on a rebuild.
      X-Restart-Triggers = [
        "${./scripts/touch-map.sh}"
        "${./scripts/touch-map-watch.sh}"
      ];
    };
    Service = {
      Type = "simple";
      ExecStart = "${config.home.homeDirectory}/.local/bin/touch-map-watch";
      Restart = "on-failure";
      RestartSec = "3";
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  # Hold a finger still to get a right click. A touchscreen has no second
  # button, so without this, context menus are simply unreachable by touch —
  # libinput does not synthesise one and neither does sway.
  #
  # Depends on touch-map's published state for which devices to watch and which
  # output each is bound to, since the click has to be placed in layout
  # coordinates.
  systemd.user.services.touch-longpress = lib.mkIf (!isHeadless) {
    Unit = {
      Description = "Long press to right click on touchscreens";
      PartOf = [ "graphical-session.target" ];
      After = [ "graphical-session.target" "touch-map-watch.service" ];
      Wants = [ "touch-map-watch.service" ];
      X-Restart-Triggers = [ "${./scripts/touch-longpress.py}" ];
    };
    Service = {
      Type = "simple";
      Environment = [ "DOTOOL_BIN=${pkgs.dotool}/bin/dotool" ];
      ExecStart = "${touchLongpressPython}/bin/python3 ${./scripts/touch-longpress.py}";
      Restart = "on-failure";
      RestartSec = "5";
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  # Touchscreen edge gestures. Depends on touch-map having published its
  # device→output state: the edge bands are sized to the output each screen is
  # bound to, so starting before that would size them to the wrong display.
  systemd.user.services.touch-gestures = lib.mkIf (!isHeadless) {
    Unit = {
      Description = "Edge swipe gestures on touchscreens (lisgd)";
      PartOf = [ "graphical-session.target" ];
      After = [ "graphical-session.target" "touch-map-watch.service" ];
      Wants = [ "touch-map-watch.service" ];
      X-Restart-Triggers = [ "${./scripts/touch-gestures.sh}" ];
    };
    Service = {
      Type = "simple";
      # The unit's PATH is minimal, so point at the store binary directly rather
      # than hoping lisgd is resolvable.
      Environment = [ "LISGD_BIN=${pkgs.lisgd}/bin/lisgd" ];
      ExecStart = "${config.home.homeDirectory}/.local/bin/touch-gestures";
      Restart = "on-failure";
      RestartSec = "3";
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  # Watches sway output events and reapplies the selected daemon monitor profile
  # for desktop profile-managed hosts. This replaces the accidental use of the
  # ThinkPad lid/clamshell watcher on Ryzen.
  systemd.user.services.monitor-profile-reconcile = lib.mkIf isRyzen {
    Unit = {
      Description = "Reconcile Sway outputs with selected monitor profile";
      PartOf = [ "graphical-session.target" ];
      After = [ "graphical-session.target" "i3-project-daemon.service" ];
      Wants = [ "i3-project-daemon.service" ];
      X-Restart-Triggers = [
        "${./scripts/monitor-profile-reconcile.sh}"
      ];
    };
    Service = {
      Type = "simple";
      ExecStart = "${config.home.homeDirectory}/.local/bin/monitor-profile-reconcile --watch";
      Restart = "on-failure";
      RestartSec = "3";
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  # Tracks window focus order so a 4-finger swipe can jump back/forward through
  # focus history (sway has no native focus history). Exits on EOF if its sway
  # subscription dies (e.g. sway restart); Restart=always brings it back fresh.
  systemd.user.services.focus-history = lib.mkIf (!isHeadless) {
    Unit = {
      Description = "Window focus history (back/forward navigation)";
      PartOf = [ "graphical-session.target" ];
      After = [ "graphical-session.target" ];
      X-Restart-Triggers = [ "${./scripts/focus-history-daemon.sh}" ];
    };
    Service = {
      Type = "simple";
      ExecStart = "${config.home.homeDirectory}/.local/bin/focus-history-daemon";
      Restart = "always";
      RestartSec = "2";
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  xdg.configFile =
    # Monitor profile files for daemon-backed display layouts
    (lib.optionalAttrs hasManagedMonitorProfiles monitorProfileFiles)
    // (lib.optionalAttrs hasManagedMonitorProfiles {
      "sway/monitor-profile.default" = {
        text = "${managedProfileDefault}\n";
        force = true;
      };
    })
    // {
      "sway/active-outputs".text =
        if isRyzen then ''
          HDMI-A-1
          DP-1
          DP-2
        ''
        else if hostName == "surface" then ''
          DP-3
          eDP-1
        ''
        else ''
          eDP-1
        '';
      "sway/workspace-assignments.json".text = builtins.toJSON workspaceAssignments;
    };
    # NOTE: the ThinkPad's physical external-monitor layout (clamshell + extended)
    # is handled at runtime by the connector-agnostic lid-clamshell script, not by
    # static profiles — the dock/port assigns the external's connector name
    # (DP-5/6/7/HDMI) unpredictably, so hardcoding it broke on every re-dock.

  # Ensure default monitor profile is recorded for new systems
  home.activation.ensureMonitorProfileCurrent = lib.mkIf hasManagedMonitorProfiles (lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    set -euo pipefail

    profile_dir="$HOME/.config/sway"
    current_file="$profile_dir/monitor-profile.current"
    default_file="$profile_dir/monitor-profile.default"

    mkdir -p "$profile_dir/monitor-profiles"

    available_profiles='${lib.concatStringsSep " " (builtins.attrNames managedMonitorProfiles)}'
    default_profile="${managedProfileDefault}"

    if [ -f "$default_file" ]; then
      default_profile="$(tr -d '\r[:space:]' < "$default_file" | head -n1)"
    fi

    current_profile=""
    if [ -f "$current_file" ]; then
      current_profile="$(tr -d '\r[:space:]' < "$current_file" | head -n1)"
      chmod u+rw "$current_file" >/dev/null 2>&1 || true
    fi

    current_valid=0
    for profile in $available_profiles; do
      if [ "$current_profile" = "$profile" ]; then
        current_valid=1
        break
      fi
    done

    if [ "$current_valid" -ne 1 ]; then
      if [ -z "$default_profile" ]; then
        default_profile="${managedProfileDefault}"
      fi
      echo "$default_profile" > "$current_file"
      chmod 600 "$current_file"
      if [ -n "$current_profile" ]; then
        echo "[sway] Replaced invalid monitor profile '$current_profile' with '$default_profile'" >&2
      fi
    fi
  '');

  # Native QuickShell notifications should be the only owner of org.freedesktop.Notifications.
  # Older generations may leave swaync enabled/running, so clean it up during activation.
  home.activation.disableLegacySwayncForNativeNotifications =
    lib.mkIf nativeQuickshellNotifications (lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      if ${pkgs.systemd}/bin/systemctl --user --quiet is-enabled swaync.service >/dev/null 2>&1; then
        ${pkgs.systemd}/bin/systemctl --user disable --now swaync.service >/dev/null 2>&1 || true
      else
        ${pkgs.systemd}/bin/systemctl --user stop swaync.service >/dev/null 2>&1 || true
      fi
    '');

  systemd.user.services."tailscale-rtp-default-sink" = lib.mkIf (isHeadless && tailscaleAudioEnabled) {
    Unit = {
      Description = "Set PipeWire default sink to Tailscale RTP";
      After = [ "pipewire.service" "wireplumber.service" "sway-session.target" ];
      PartOf = [ "sway-session.target" ];
    };

    Service = {
      Type = "oneshot";
      ExecStart = "${pkgs.writeShellScript "set-tailscale-rtp-default" ''
        set -euo pipefail

        attempts=0
        until ${pkgs.wireplumber}/bin/wpctl status >/dev/null 2>&1; do
          if [ "$attempts" -ge 40 ]; then
            echo "wpctl not ready, skipping default sink assignment" >&2
            exit 0
          fi
          attempts=$((attempts + 1))
          sleep 0.5
        done

        ${pkgs.wireplumber}/bin/wpctl set-default "${tailscaleSinkName}"
      ''}";
    };

    Install = {
      WantedBy = [ "sway-session.target" ];
    };
  };

  # Sway session target (synchronization point for Sway-dependent services)
  # Contract: /etc/nixos/specs/046-revise-my-spec/contracts/systemd-dependencies.md lines 132-149
  # This target represents that Sway compositor is fully initialized with IPC socket available
  systemd.user.targets.sway-session = {
    Unit = {
      Description = "sway compositor session";
      Documentation = "man:systemd.special(7)";
      BindsTo = [ "graphical-session.target" ];
      Wants = [ "graphical-session-pre.target" ];
      After = [ "graphical-session-pre.target" ];
    };
  };

  # Polkit authentication agent (required for 1Password fingerprint/system auth)
  # Without this, polkit-based authentication dialogs won't appear
  systemd.user.services.polkit-agent = {
    Unit = {
      Description = "Polkit Authentication Agent";
      Documentation = "https://wiki.archlinux.org/title/Polkit";
      PartOf = [ "graphical-session.target" ];
      After = [ "graphical-session.target" ];
    };

    Service = {
      Type = "simple";
      ExecStart = "${pkgs.lxqt.lxqt-policykit}/bin/lxqt-policykit-agent";
      Restart = "on-failure";
      RestartSec = 1;
    };

    Install = {
      WantedBy = [ "graphical-session.target" ];
    };
  };

}
