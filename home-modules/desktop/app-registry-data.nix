{ lib, assetsPackage ? null, hostName ? "", ... }:

# Feature 034/035: Application Registry Data
# Feature 106: Portable icon paths via assetsPackage
# Feature 057: Environment Variable-Based Window Matching
#
# This file contains the validated application definitions that can be imported
# by multiple modules (for example app-registry.nix and i3-project-event-daemon).
#
# IMPORTANT - Feature 057 Changes:
#
# 1. `expected_class` field:
#    - Used for VALIDATION ONLY (not for window matching)
#    - Window matching uses I3PM_APP_NAME from environment variables
#    - expected_class helps debug mismatches between env vars and actual window class
#    - Example: expected_class="FFPWA-01JCYF8Z2M" validates PWA window class
#
# 2. `aliases` field (if present):
#    - Used for LAUNCHER SEARCH ONLY (not for window matching)
#    - Allows users to find apps by alternative names in rofi/walker
#    - Window identification never uses aliases (uses I3PM_APP_NAME directly)
#    - Example: aliases=["code", "vsc"] allows launching VS Code via "code" or "vsc"
#
# 3. Window Matching Flow (Feature 057):
#    - Application launched → wrapper injects I3PM_APP_NAME, I3PM_APP_ID, etc.
#    - Window appears → daemon reads /proc/<pid>/environ
#    - Match uses I3PM_APP_NAME (not window class or aliases)
#    - Result: 15-27x faster, 100% deterministic, zero race conditions
#
# 4. Registry structure:
#    - `workspaceOwningApplications`: apps that participate in workspace-to-output assignment
#    - `workspaceUtilityApplications`: global utility apps that intentionally own a dedicated workspace
#    - `floatingUtilityApplications`: transient global utilities that intentionally avoid workspace assignment
#    - `nonOwningLaunchables`: launchable apps that should never own a workspace assignment
#    - `applications`: combined validated list used for the runtime application registry

let
  # Feature 106: Helper to get icon path from Nix store or fallback to legacy path
  # When assetsPackage is provided, use store paths; otherwise fall back to /etc/nixos
  iconPath = name:
    if assetsPackage != null
    then "${assetsPackage}/icons/${name}"
    else "/etc/nixos/assets/icons/${name}";

  # Import centralized PWA site definitions (Feature 056)
  # Pass assetsPackage for portable icon paths
  # Feature 125: Pass hostName for host-specific parameterization
  pwaSitesConfig = import ../../shared/pwa-sites.nix { inherit lib assetsPackage hostName; };
  pwas = pwaSitesConfig.pwaSites;

  # Per-instance Herdr window identity. Each herdr instance (the local server,
  # and one per remote host attached via `herdr --remote`) runs as its OWN
  # Ghostty window tagged with a unique GTK app-id (`--class`). The i3pm daemon
  # focuses the correct window per AI-session row by that app-id, since Ghostty
  # native tabs are invisible to sway and cannot be switched externally.
  # Token must be a valid GTK app-id element: lowercase, dots -> underscores.
  herdrHostToken =
    let h = builtins.replaceStrings [ "." ] [ "_" ] (lib.toLower hostName);
    in if h == "" then "local" else h;
  herdrLocalClass = "com.herdr.${herdrHostToken}";

  # Validation helper: check for dangerous characters
  validateParameters = params:
    if builtins.match ".*[;|&`].*" params != null then
      throw "Invalid parameters '${params}': contains shell metacharacters (;|&`)"
    else if builtins.match ".*\\$\\(.*" params != null then
      throw "Invalid parameters '${params}': contains command substitution $()"
    else if builtins.match ".*\\$\\{.*" params != null then
      throw "Invalid parameters '${params}': contains parameter expansion \${}"
    else
      params;

  # Helper to split parameters string into array (for TypeScript schema)
  splitParameters = params:
    if params == "" then []
    else lib.filter (s: s != "") (lib.splitString " " params);

  # Helper to determine if app requires terminal mode
  isTerminalApp = command:
    builtins.elem command ["alacritty" "ghostty" "kitty" "wezterm"];

  # Feature 001: Validate monitor role enum (primary/secondary/tertiary)
  validateMonitorRole = role:
    let
      normalizedRole = lib.toLower role;
      validRoles = ["primary" "secondary" "tertiary"];
    in
    if !builtins.elem normalizedRole validRoles then
      throw "Invalid monitor role '${role}': must be one of ${lib.concatStringsSep ", " validRoles}"
    else
      normalizedRole;

  # Feature 001 US4: Validate floating size preset (scratchpad/small/medium/large)
  validateFloatingSize = size:
    let
      normalizedSize = lib.toLower size;
      validSizes = ["scratchpad" "small" "medium" "large"];
    in
    if !builtins.elem normalizedSize validSizes then
      throw "Invalid floating size '${size}': must be one of ${lib.concatStringsSep ", " validSizes}"
    else
      normalizedSize;

  # Helper to create validated application entry
  mkApp = attrs:
    let
      params = if attrs ? parameters then validateParameters attrs.parameters else "";
      # Feature 001: Validate and normalize monitor role if present
      monitorRole =
        if attrs ? preferred_monitor_role && attrs.preferred_monitor_role != null
        then validateMonitorRole attrs.preferred_monitor_role
        else null;
      # Feature 001 US4: Validate and normalize floating size if present
      floatingSize =
        if attrs ? floating_size && attrs.floating_size != null
        then validateFloatingSize attrs.floating_size
        else null;
    in
    attrs // {
      parameters = splitParameters params;
      terminal = isTerminalApp attrs.command;
      # Feature 001: Add normalized monitor role
      preferred_monitor_role = monitorRole;
      # Feature 001 US4: Add normalized floating size (T049, T050)
      floating = if attrs ? floating then attrs.floating else false;
      floating_size = floatingSize;
      # Feature 101: Scratchpad flag - apps with scratchpad=true use workspace 0
      # and are managed by the scratchpad system (one per worktree)
      scratchpad = if attrs ? scratchpad then attrs.scratchpad else false;
    };

  mkFloatingUtilityApp = attrs:
    let
      appName = if attrs ? name then attrs.name else "<unnamed-floating-utility>";
    in
    if attrs ? scope && attrs.scope != "global" then
      throw "Floating utility app '${appName}' must use scope = \"global\""
    else if attrs ? preferred_workspace then
      throw "Floating utility app '${appName}' must not set preferred_workspace"
    else if attrs ? scratchpad && attrs.scratchpad then
      throw "Floating utility app '${appName}' must not set scratchpad = true"
    else
      mkApp ({
        scope = "global";
        floating = true;
        multi_instance = false;
        fallback_behavior = "skip";
      } // attrs);

  mkWorkspaceUtilityApp = attrs:
    let
      appName = if attrs ? name then attrs.name else "<unnamed-workspace-utility>";
    in
    if attrs ? scope && attrs.scope != "global" then
      throw "Workspace utility app '${appName}' must use scope = \"global\""
    else if !(attrs ? preferred_workspace) then
      throw "Workspace utility app '${appName}' must set preferred_workspace"
    else if attrs ? scratchpad && attrs.scratchpad then
      throw "Workspace utility app '${appName}' must not set scratchpad = true"
    else
      mkApp ({
        scope = "global";
        multi_instance = false;
        fallback_behavior = "skip";
      } // attrs);

  # Helper to convert PWA site definition → app registry entry (Feature 056)
  mkPWAApp = pwa: mkApp ({
    name = "${lib.toLower (lib.replaceStrings [" "] ["-"] pwa.name)}-pwa";
    display_name = pwa.name;
    command = "launch-pwa-by-name";
    parameters = pwa.ulid;  # Use ULID for reliable PWA launch
    scope = pwa.app_scope;
    expected_class = "WebApp-${pwa.ulid}";  # NOW CORRECT with declarative ULIDs!
    pwa_domain = pwa.domain; # Required for Wayland dynamic Chrome window class matching
    pwa_match_domains =
      lib.unique ([ pwa.domain ]
        ++ (if pwa ? routing_domains then pwa.routing_domains else [ ])
        ++ (if pwa ? auth_domains then pwa.auth_domains else [ ]));
    preferred_workspace = pwa.preferred_workspace;
    icon = pwa.icon;  # Use icon from PWA definition (absolute path)
    nix_package = "pkgs.google-chrome-beta";
    multi_instance = false;
    fallback_behavior = "use_home";
    description = pwa.description;
  } // lib.optionalAttrs (pwa ? preferred_monitor_role) {
    # Feature 001: Pass through PWA monitor role preference
    preferred_monitor_role = pwa.preferred_monitor_role;
  });

  regularWorkspaceOwningApplications = [
    # TERMINAL APPLICATIONS OVERVIEW:
    # Regular terminals (name="terminal", "ghostty"): Use deterministic anchor-keyed tmux session management

    # WS1: Terminals (Primary: ghostty with sesh)
    (mkApp {
      name = "terminal";
      display_name = "Terminal";
      command = "ghostty";
      # The daemon-owned launcher replaces this with a deterministic managed tmux
      # launch flow for local project terminals.
      parameters = "-e bash -lc true";
      scope = "global";
      expected_class = "com.mitchellh.ghostty";
      preferred_workspace = 1;
      preferred_monitor_role = "primary";
      icon = iconPath "ghostty.svg";
      nix_package = "pkgs.ghostty";
      multi_instance = true;
      fallback_behavior = "use_home";
      scoped_terminal_mode = "managed_project_terminal";
      description = "Regular terminal with daemon-managed tmux session identity for project directory";
    })

    # WS2: Editors (Primary: code)
    (mkApp {
      name = "code";
      display_name = "VS Code";
      command = "code";
      parameters = "--new-window";
      scope = "global";
      expected_class = "Code";
      preferred_workspace = 2;
      preferred_monitor_role = "secondary";
      icon = "vscode";
      nix_package = "pkgs.vscode";
      multi_instance = true;
      fallback_behavior = "skip";
      description = "Visual Studio Code editor";
    })

    # NOTE: Antigravity disabled - x86_64 only (no ARM64/aarch64 build available)
    # Package defined in home-modules/hetzner-sway.nix for Hetzner Cloud only
    # (mkApp {
    #   name = "antigravity";
    #   display_name = "Antigravity";
    #   command = "antigravity";
    #   parameters = "";
    #   scope = "global";
    #   expected_class = "Antigravity";
    #   preferred_workspace = 2;
    #   preferred_monitor_role = "secondary";
    #   icon = "antigravity"; # installed by custom package
    #   nix_package = "antigravity";
    #   multi_instance = true;
    #   fallback_behavior = "skip";
    #   description = "Google Antigravity IDE with embedded agent tools";
    # })

    (mkApp {
      name = "nvim";
      display_name = "Neovim";
      command = "ghostty";
      # Launch Neovim directly in the active project directory
      parameters = "-e nvim $HOME";
      scope = "global";
      expected_class = "com.mitchellh.ghostty";
      preferred_workspace = 4;
      preferred_monitor_role = "secondary";
      icon = iconPath "neovim.svg";
      nix_package = "pkgs.neovim";
      multi_instance = true;
      fallback_behavior = "use_home";
      scoped_terminal_mode = "dedicated_scoped_window";
      description = "Neovim text editor in terminal";
    })


    # WS3: Browsers (Primary: firefox)
    (mkApp {
      name = "firefox";
      display_name = "Firefox";
      command = "firefox";
      parameters = "";
      scope = "global";
      expected_class = "firefox";
      preferred_workspace = 3;
      preferred_monitor_role = "tertiary";
      icon = "firefox";
      nix_package = "pkgs.firefox";
      multi_instance = false;
      fallback_behavior = "skip";
      description = "Mozilla Firefox web browser";
    })

    (mkApp {
      name = "ghostty";
      display_name = "Ghostty";
      command = "ghostty";
      parameters = "";
      scope = "global";
      expected_class = "com.mitchellh.ghostty";
      preferred_workspace = 16;
      icon = iconPath "ghostty.svg";
      nix_package = "pkgs.ghostty";
      multi_instance = true;
      fallback_behavior = "skip";
      description = "Ghostty terminal emulator (standalone, no sesh)";
    })

    # WS15: Google Chrome Beta (sole Chrome browser, with WebMCP & Claude in Chrome support)
    (mkApp {
      name = "google-chrome";
      display_name = "Google Chrome Beta";
      command = "google-chrome-i3pm";
      parameters = "";
      scope = "global";
      expected_class = "google-chrome-beta";
      preferred_workspace = 15;
      icon = "google-chrome-beta";
      nix_package = "pkgs.google-chrome-beta";
      multi_instance = false;
      fallback_behavior = "skip";
      aliases = [ "chrome" "chrome-beta" "beta" "google-chrome-beta" "browser" "webmcp-chrome" ];
      description = "Google Chrome Beta browser with WebMCP and Claude in Chrome support";
    })

    # WS26: Dedicated debug Chrome for Codex DevTools attachment
    (mkApp {
      name = "google-chrome-codex-devtools";
      display_name = "Chrome DevTools Debug";
      command = "google-chrome-codex-devtools";
      parameters = "";
      scope = "global";
      expected_class = "google-chrome-beta";
      preferred_workspace = 26;
      preferred_monitor_role = "tertiary";
      icon = iconPath "google-chrome-codex-devtools.svg";
      nix_package = "pkgs.google-chrome-beta";
      multi_instance = false;
      fallback_behavior = "skip";
      aliases = [ "chrome-devtools" "codex-browser" "debug-chrome" ];
      description = "Dedicated debuggable Chrome instance for Codex DevTools MCP attachment";
    })

    # WS31: Google Chrome Private (Incognito)
    (mkApp {
      name = "google-chrome-private";
      display_name = "Chrome Private";
      command = "google-chrome-private";
      parameters = "";
      scope = "global";
      expected_class = "Google-chrome-private";
      preferred_workspace = 31;
      icon = iconPath "google-chrome-private.svg";
      nix_package = "pkgs.google-chrome-beta";
      multi_instance = false;
      fallback_behavior = "skip";
      aliases = [ "incognito" "private" "chrome-private" ];
      description = "Google Chrome Beta in incognito mode for private browsing";
    })

    # WS5: Git Tools (Primary: lazygit)
    (mkApp {
      name = "lazygit";
      display_name = "Lazygit";
      command = "ghostty";
      parameters = "-e lazygit --path $HOME";
      scope = "global";
      expected_class = "com.mitchellh.ghostty";
      preferred_workspace = 5;
      preferred_monitor_role = "tertiary";
      icon = iconPath "lazygit.svg";
      nix_package = "pkgs.lazygit";
      multi_instance = true;
      fallback_behavior = "use_home";
      scoped_terminal_mode = "dedicated_scoped_window";
      description = "Terminal UI for git commands";
    })

    # WS24: Git Worktree TUI (lazyworktree)
    (mkApp {
      name = "lazyworktree";
      display_name = "LazyWorktree";
      command = "ghostty";
      parameters = "-e lazyworktree -w $HOME";
      scope = "global";
      expected_class = "com.mitchellh.ghostty";
      preferred_workspace = 24;
      preferred_monitor_role = "tertiary";
      icon = iconPath "lazyworktree.svg";
      nix_package = "pkgs.lazyworktree";
      multi_instance = true;
      fallback_behavior = "use_home";
      scoped_terminal_mode = "dedicated_scoped_window";
      description = "Terminal UI for git worktree management";
    })

    # WS34: GitHub Dashboard (gh-dash)
    (mkApp {
      name = "gh-dash";
      display_name = "gh-dash";
      command = "ghostty";
      parameters = "-e gh-dash";
      scope = "global";
      expected_class = "com.mitchellh.ghostty";
      preferred_workspace = 34;
      preferred_monitor_role = "tertiary";
      icon = iconPath "gh-dash.png";
      nix_package = "pkgs.gh-dash";
      multi_instance = true;
      fallback_behavior = "use_home";
      aliases = [ "dash" "github-dashboard" "pr-dashboard" ];
      description = "Terminal UI for GitHub pull requests and issues";
    })

    # WS35: GitHub Actions TUI (gh-enhance)
    (mkApp {
      name = "gh-enhance";
      display_name = "gh-enhance";
      command = "ghostty";
      parameters = "-e gh-enhance";
      scope = "global";
      expected_class = "com.mitchellh.ghostty";
      preferred_workspace = 35;
      preferred_monitor_role = "tertiary";
      icon = iconPath "gh-enhance.png";
      nix_package = "pkgs.gh-enhance";
      multi_instance = true;
      fallback_behavior = "use_home";
      aliases = [ "enhance" "github-actions" "actions-tui" ];
      description = "Terminal UI for GitHub Actions runs and logs";
    })

    # WS36: Git Diff Navigator (diffnav)
    (mkApp {
      name = "gh-diffnav";
      display_name = "gh-diffnav";
      command = "ghostty";
      parameters = "-e gh-diffnav --watch";
      scope = "global";
      expected_class = "com.mitchellh.ghostty";
      preferred_workspace = 36;
      preferred_monitor_role = "tertiary";
      icon = iconPath "git.svg";
      nix_package = "pkgs.diffnav";
      multi_instance = true;
      fallback_behavior = "use_home";
      aliases = [ "diffnav" "git-diffnav" "github-diffnav" ];
      description = "Terminal diff navigator with GitHub-style file tree";
    })


    # WS38: GitHub Copilot desktop (github/app) — agent-native GUI.
    # Tauri/WebKitGTK AppImage; forces GDK_BACKEND=x11 so under Sway it renders
    # via XWayland with X11 WM class "Github" (app_id is null for XWayland).
    (mkApp {
      name = "github-copilot";
      display_name = "GitHub Copilot";
      command = "github-copilot";
      parameters = "";
      scope = "global";
      expected_class = "Github";
      preferred_workspace = 38;
      preferred_monitor_role = "primary";
      icon = iconPath "github-copilot.png";
      nix_package = "pkgs.github-copilot";
      multi_instance = false;
      fallback_behavior = "skip";
      aliases = [ "copilot" "github" "ghc" ];
      description = "GitHub Copilot agent-native desktop app for running and landing work across GitHub repositories";
    })

    # WS44: T3 Code desktop (pingdotgg/t3code) — open-source GUI for coding agents.
    # Electron AppImage; runs natively on Wayland under Sway with NIXOS_OZONE_WL=1
    # and StartupWMClass "com.t3tools.T3Code".
    (mkApp {
      name = "t3code";
      display_name = "T3 Code";
      command = "t3code";
      parameters = "";
      scope = "global";
      expected_class = "com.t3tools.T3Code";
      preferred_workspace = 44;
      preferred_monitor_role = "primary";
      icon = iconPath "t3code.png";
      nix_package = "pkgs.t3code";
      multi_instance = false;
      fallback_behavior = "skip";
      aliases = [ "t3" "t3-code" "t3code-desktop" ];
      description = "Open-source desktop app for coding agents (Claude Code, Codex, Cursor)";
    })

    # WS13: Docker Tools (lazydocker)
    (mkApp {
      name = "lazydocker";
      display_name = "Lazydocker";
      command = "ghostty";
      parameters = if hostName == "thinkpad" then "-e ssh -t ryzen lazydocker" else "-e lazydocker";
      scope = "global";
      expected_class = "com.mitchellh.ghostty";
      preferred_workspace = 13;
      preferred_monitor_role = "tertiary";
      icon = iconPath "lazydocker.svg";
      nix_package = "pkgs.lazydocker";
      multi_instance = false;
      fallback_behavior = "skip";
      description = "Terminal UI for Docker container management via SSH to ryzen (thinkpad) or local";
    })

    # WS17: GUI Git Client (gittyup)
    (mkApp {
      name = "gittyup";
      display_name = "Gittyup";
      command = "gittyup";
      parameters = "$HOME";
      scope = "global";
      expected_class = "Gittyup";
      preferred_workspace = 17;  # Was 5 (duplicate with Lazygit)
      preferred_monitor_role = "tertiary";
      icon = iconPath "git.svg";
      nix_package = "pkgs.gittyup";
      multi_instance = true;
      fallback_behavior = "use_home";
      description = "Qt-based GUI git client";
    })


    # WS6: GUI File Managers (Primary: thunar)
    (mkApp {
      name = "thunar";
      display_name = "Thunar";
      command = "thunar";
      parameters = "$HOME";
      scope = "global";
      expected_class = "Thunar";
      preferred_workspace = 6;
      icon = iconPath "thunar.svg";
      nix_package = "pkgs.xfce.thunar";
      multi_instance = true;
      fallback_behavior = "use_home";
      description = "Xfce file manager";
    })

    # WS7: System Monitors (Primary: btop)
    (mkApp {
      name = "btop";
      display_name = "btop";
      command = "ghostty";
      parameters = "-e btop";
      scope = "global";
      expected_class = "com.mitchellh.ghostty";
      preferred_workspace = 7;
      icon = iconPath "btop.svg";
      nix_package = "pkgs.btop";
      multi_instance = false;
      fallback_behavior = "skip";
      description = "Resource monitor with better visuals";
    })

    (mkApp {
      name = "htop";
      display_name = "htop";
      command = "ghostty";
      parameters = "-e htop";
      scope = "global";
      expected_class = "com.mitchellh.ghostty";
      preferred_workspace = 18;  # Was 7 (duplicate with btop)
      icon = "htop";
      nix_package = "pkgs.htop";
      multi_instance = false;
      fallback_behavior = "skip";
      description = "Interactive process viewer";
    })

    # WS8: Terminal File Manager (Primary: yazi)
    (mkApp {
      name = "yazi";
      display_name = "Yazi File Manager";
      command = "ghostty";
      parameters = "-e yazi $HOME";
      scope = "global";
      expected_class = "com.mitchellh.ghostty";
      preferred_workspace = 8;
      icon = iconPath "yazi.png";
      nix_package = "pkgs.yazi";
      multi_instance = true;
      fallback_behavior = "use_home";
      scoped_terminal_mode = "dedicated_scoped_window";
      description = "Terminal file manager";
    })

    # WS27: Fuzzy Finder (television)
    (mkApp {
      name = "television";
      display_name = "Television";
      command = "ghostty";
      parameters = "-e tv $HOME";
      scope = "global";
      expected_class = "com.mitchellh.ghostty";
      preferred_workspace = 27;
      preferred_monitor_role = "tertiary";
      icon = iconPath "television.svg";
      nix_package = "pkgs.television";
      multi_instance = true;
      fallback_behavior = "use_home";
      scoped_terminal_mode = "dedicated_scoped_window";
      description = "TUI fuzzy finder with built-in channels for files, text, and git";
    })

    # WS9: Kubernetes (Primary: k9s)
    (mkApp {
      name = "k9s";
      display_name = "K9s";
      command = "ghostty";
      parameters = "-e k9s";
      scope = "global";
      expected_class = "com.mitchellh.ghostty";
      preferred_workspace = 9;
      icon = iconPath "k9s.png";
      nix_package = "pkgs.k9s";
      multi_instance = false;
      fallback_behavior = "skip";
      description = "Kubernetes cluster management via Tailscale";
    })



    # WS33: Herdr Agent Multiplexer (LOCAL instance — attaches this host's herdr server)
    # Launched as its own Ghostty window with a per-host GTK app-id so the daemon
    # can focus THIS window (vs the remote herdr-<host> windows) for local rows.
    (mkApp {
      name = "herdr";
      display_name = "Herdr (local)";
      command = "ghostty";
      parameters = "--class=${herdrLocalClass} --title=herdr:${herdrHostToken} -e herdr";
      scope = "global";
      expected_class = herdrLocalClass;
      preferred_workspace = 33;
      preferred_monitor_role = "primary";
      icon = iconPath "herdr.svg";
      nix_package = "inputs.herdr.packages.<system>.default";
      multi_instance = false;
      fallback_behavior = "skip";
      aliases = [ "agent-mux" "agent-multiplexer" "ai-multiplexer" "herdr-local" ];
      description = "Terminal workspace manager for AI coding agents (local server)";
    })

    # WS12: Remote Access (Primary: remmina)
    (mkApp {
      name = "remmina";
      display_name = "Remmina";
      command = "remmina";
      parameters = "";
      scope = "global";
      expected_class = "org.remmina.Remmina";
      preferred_workspace = 12;
      icon = "org.remmina.Remmina";
      nix_package = "pkgs.remmina";
      multi_instance = false;
      fallback_behavior = "skip";
      description = "Remote desktop client for VNC, RDP, SSH connections";
    })

    (mkApp {
      name = "moonlight";
      display_name = "Moonlight";
      command = "moonlight";
      parameters = "";
      scope = "global";
      expected_class = "com.moonlight_stream.Moonlight";
      preferred_workspace = 19;  # Was 12 (duplicate with Remmina)
      icon = "com.moonlight_stream.Moonlight";
      nix_package = "pkgs.moonlight-qt";
      multi_instance = false;
      fallback_behavior = "skip";
      description = "Moonlight game streaming client";
    })


    # WS21: Speech-to-Text (Voxtype)
    (mkApp {
      name = "voxtype";
      display_name = "Voxtype";
      command = "voxtype";
      parameters = "";
      scope = "global";
      expected_class = "voxtype";
      preferred_workspace = 21;
      icon = "voxtype";
      nix_package = "pkgs.voxtype";
      multi_instance = false;
      fallback_behavior = "skip";
      description = "Push-to-talk speech-to-text for Wayland (Vulkan GPU-accelerated)";
    })


    # WS42: Screen recording (Cap)
    #
    # 42 is the first free number above the herdr block (33/37/39/41); the
    # registry throws on a duplicate preferred_workspace, so this must stay
    # unique. Window matching is by I3PM_APP_NAME, not by class, so
    # expected_class here is only the validation hint — Tauri publishes the
    # GTK app-id from the .desktop StartupWMClass, which upstream sets to "Cap".
    (mkApp {
      name = "cap";
      display_name = "Cap";
      command = "Cap";
      parameters = "";
      scope = "global";
      expected_class = "Cap";
      preferred_workspace = 42;
      preferred_monitor_role = "secondary";
      icon = "Cap";
      nix_package = "pkgs.cap";
      multi_instance = false;
      fallback_behavior = "skip";
      aliases = [ "screen-recorder" "recorder" "loom" "screencast" ];
      description = "Screen recorder — records, edits and shares screen captures";
    })


    # WS22: 1Password (global - password/passkey manager)
    # skip_class_fallback_workspace keeps unsolicited auth / SSH / CLI / Unlock
    # dialogs from the background `1password --silent` daemon on the active
    # workspace instead of yanking them (and focus) to WS22. Explicit launches
    # via `i3pm launch open 1password` still route to WS22 via Priority 1
    # launch-notification correlation.
    (mkApp {
      name = "1password";
      display_name = "1Password";
      command = "1password";
      parameters = "";
      scope = "global";
      expected_class = "com.onepassword.OnePassword";
      preferred_workspace = 22;
      skip_class_fallback_workspace = true;
      icon = iconPath "1password.svg";
      nix_package = "pkgs._1password-gui";
      multi_instance = false;
      fallback_behavior = "skip";
      description = "Password and passkey manager";
    })

  ]
  # WS33: Herdr Agent Multiplexer (REMOTE ryzen instance, laptop clients only).
  # Its own Ghostty window with app-id com.herdr.ryzen so the daemon focuses
  # THIS window for ryzen rows (vs the local com.herdr.<host> window).
  # Daemon mapping: remote rows with herdr_host=ryzen -> app "herdr-ryzen".
  ++ lib.optional (builtins.elem hostName [ "thinkpad" "surface" ]) (mkApp {
    name = "herdr-ryzen";
    display_name = "Herdr (ryzen)";
    command = "ghostty";
    parameters = "--class=com.herdr.ryzen --title=herdr:ryzen -e herdr --remote ryzen --remote-keybindings local";
    scope = "global";
    expected_class = "com.herdr.ryzen";
    preferred_workspace = 37;  # 33 is the local herdr; registry forbids sharing a workspace
    preferred_monitor_role = "primary";
    icon = iconPath "herdr-ryzen.svg";  # ryzen-tinted Herdr glyph, distinct from local herdr.svg
    nix_package = "inputs.herdr.packages.<system>.default";
    multi_instance = false;
    fallback_behavior = "skip";
    aliases = [ "herdr-remote" "agent-mux-ryzen" "ryzen-herdr" ];
    description = "Terminal workspace manager attached to ryzen's herdr server over SSH";
  })
  # WS39: Herdr Agent Multiplexer (REMOTE surface-pro3 instance, all other hosts).
  # Its own Ghostty window with app-id com.herdr.surface_pro3 so the daemon
  # focuses THIS window for surface-pro3 rows (vs the local com.herdr.<host>
  # window). Daemon mapping: remote rows with herdr_host=surface-pro3 -> app
  # "herdr-surface-pro3". `--remote` takes the SSH target: surface-pro3 is not
  # a resolvable name, its Tailscale MagicDNS name is "surface-pro".
  ++ lib.optional (builtins.elem hostName [ "thinkpad" "surface" "ryzen" ]) (mkApp {
    name = "herdr-surface-pro3";
    display_name = "Herdr (surface-pro3)";
    command = "ghostty";
    parameters = "--class=com.herdr.surface_pro3 --title=herdr:surface-pro3 -e herdr --remote surface-pro --remote-keybindings local";
    scope = "global";
    expected_class = "com.herdr.surface_pro3";
    preferred_workspace = 39;  # 33 is the local herdr, 37 herdr-ryzen; registry forbids sharing a workspace
    preferred_monitor_role = "primary";
    icon = iconPath "herdr-surface-pro3.svg";  # surface-blue Herdr glyph, distinct from herdr.svg and herdr-ryzen.svg
    nix_package = "inputs.herdr.packages.<system>.default";
    multi_instance = false;
    fallback_behavior = "skip";
    aliases = [ "agent-mux-surface-pro3" "surface-pro3-herdr" ];
    description = "Terminal workspace manager attached to surface-pro3's herdr server over SSH";
  })
  # WS41: Herdr Agent Multiplexer (REMOTE thinkpad instance, every other host).
  # Its own Ghostty window with app-id com.herdr.thinkpad so the daemon focuses
  # THIS window for thinkpad rows (vs the local com.herdr.<host> window). On the
  # thinkpad itself the local herdr app already owns that app-id, which is why
  # this is gated to the other hosts. Daemon mapping: remote rows with
  # herdr_host=thinkpad -> app "herdr-thinkpad".
  ++ lib.optional (builtins.elem hostName [ "surface" "ryzen" "surface-pro3" ]) (mkApp {
    name = "herdr-thinkpad";
    display_name = "Herdr (thinkpad)";
    command = "ghostty";
    parameters = "--class=com.herdr.thinkpad --title=herdr:thinkpad -e herdr --remote thinkpad --remote-keybindings local";
    scope = "global";
    expected_class = "com.herdr.thinkpad";
    preferred_workspace = 41;  # 33 local herdr, 37 ryzen, 39 surface-pro3; registry forbids sharing a workspace
    preferred_monitor_role = "primary";
    icon = iconPath "herdr-thinkpad.svg";  # ThinkPad-red Herdr glyph, distinct from the other herdr tints
    nix_package = "inputs.herdr.packages.<system>.default";
    multi_instance = false;
    fallback_behavior = "skip";
    aliases = [ "agent-mux-thinkpad" "thinkpad-herdr" ];
    description = "Terminal workspace manager attached to thinkpad's herdr server over SSH";
  })
  # WS43: Herdr Agent Multiplexer (REMOTE surface instance, every other host).
  # Its own Ghostty window with app-id com.herdr.surface so the daemon focuses
  # THIS window for surface rows (vs the local com.herdr.<host> window). On the
  # surface itself the local herdr app already owns that app-id, which is why
  # this is gated to the other hosts. Daemon mapping: remote rows with
  # herdr_host=surface -> app "herdr-surface".
  ++ lib.optional (builtins.elem hostName [ "ryzen" "thinkpad" "surface-pro3" ]) (mkApp {
    name = "herdr-surface";
    display_name = "Herdr (surface)";
    command = "ghostty";
    parameters = "--class=com.herdr.surface --title=herdr:surface -e herdr --remote surface --remote-keybindings local";
    scope = "global";
    expected_class = "com.herdr.surface";
    preferred_workspace = 43;  # 33 local herdr, 37 ryzen, 39 surface-pro3, 41 thinkpad; registry forbids sharing a workspace
    preferred_monitor_role = "primary";
    icon = iconPath "herdr-surface.svg";
    nix_package = "inputs.herdr.packages.<system>.default";
    multi_instance = false;
    fallback_behavior = "skip";
    aliases = [ "agent-mux-surface" "surface-herdr" ];
    description = "Terminal workspace manager attached to surface's herdr server over SSH";
  })
  ++ lib.optional (hostName == "thinkpad") (mkApp {
    name = "ryzen-desktop";
    display_name = "Ryzen Desktop";
    command = "moonlight-ryzen-desktop";
    parameters = "";
    scope = "global";
    expected_class = "com.moonlight_stream.Moonlight";
    preferred_workspace = 28;
    icon = iconPath "ryzen-desktop.svg";
    nix_package = "pkgs.moonlight-qt";
    multi_instance = false;
    fallback_behavior = "skip";
    aliases = [ "ryzen" "sunshine" "moonlight" "desktop" ];
    description = "Stream Ryzen DP-1 to ThinkPad via Moonlight. iPad connects to ryzen:5901 for HDMI-A-1";
  })
  ++ lib.optional (hostName == "thinkpad") (mkApp {
    name = "ryzen-desktop-remote";
    display_name = "Ryzen Desktop Remote";
    command = "moonlight-ryzen-desktop-remote";
    parameters = "";
    scope = "global";
    expected_class = "com.moonlight_stream.Moonlight";
    preferred_workspace = 32;
    icon = iconPath "ryzen-desktop.svg";
    nix_package = "pkgs.moonlight-qt";
    multi_instance = false;
    fallback_behavior = "skip";
    aliases = [ "ryzen-remote" "moonlight-remote" "sunshine-remote" "tailscale-desktop" ];
    description = "Tailscale-tuned Moonlight profile for Ryzen at 1920x1200, 30 FPS, and 7 Mbps";
  })
  ++ lib.optional (hostName == "thinkpad") (mkApp {
    name = "rustdesk-ryzen";
    display_name = "RustDesk Ryzen";
    command = "rustdesk-connect-ryzen";
    parameters = "";
    scope = "global";
    expected_class = "rustdesk";
    preferred_workspace = 29;
    icon = "rustdesk";
    nix_package = "pkgs.rustdesk";
    multi_instance = false;
    fallback_behavior = "skip";
    aliases = [ "rustdesk" "ryzen-rustdesk" "remote-desktop" ];
    description = "Connect to the Ryzen desktop over RustDesk via Tailscale direct access";
  })
  ++ lib.optional (hostName == "ryzen") (mkApp {
    name = "sunshine-web-ui";
    display_name = "Sunshine Web UI";
    command = "sunshine-web-ui";
    parameters = "";
    scope = "global";
    expected_class = "SunshineWebUI";
    preferred_workspace = 30;
    preferred_monitor_role = "tertiary";
    icon = iconPath "sunshine.svg";
    nix_package = "pkgs.google-chrome-beta";
    multi_instance = false;
    fallback_behavior = "skip";
    aliases = [ "sunshine" "sunshine-ui" "moonlight-host" "stream-host" ];
    description = "Dedicated browser app for the local Sunshine host web UI on ryzen";
  })
  # Auto-generate PWA entries from pwa-sites.nix (Feature 056)
  # All PWAs will have correct expected_class with declarative ULIDs
  # This provides workspace assignments and window rules for i3pm
  ++ (builtins.map mkPWAApp pwas);

  workspaceUtilityApplications = [
    # QuickShell worktree manager (workspace utility)
    # This is launcher-visible, global, and intentionally owns a dedicated
    # workspace because it is a management hub rather than an ephemeral popup.
    (mkWorkspaceUtilityApp {
      name = "worktree-manager";
      display_name = "AI Worktree Manager";
      command = "open-worktree-manager";
      parameters = "";
      expected_class = "quickshell";
      expected_title_contains = "AI Worktree Manager";
      preferred_workspace = 23;
      preferred_monitor_role = "primary";
      icon = iconPath "worktree-manager.svg";
      nix_package = "pkgs.quickshell";
      description = "Standalone QuickShell UI for git worktrees, AI sessions, and project context switching";
    })
  ];

  workspaceOwningApplications = regularWorkspaceOwningApplications ++ workspaceUtilityApplications;

  floatingUtilityApplications = [
    # FZF File Search (floating utility)
    # Global fuzzy file finder with bat preview that opens files in nvim.
    # This intentionally avoids preferred_workspace so it opens in the current context.
    (mkFloatingUtilityApp {
      name = "fzf-file-search";
      display_name = "FZF File Search";
      command = "fzf-file-search";
      parameters = "";
      expected_class = "com.mitchellh.ghostty";  # Ghostty's app_id, matched by title
      expected_title_contains = "FZF File Search";
      icon = "system-search";
      nix_package = "pkgs.fzf";
      multi_instance = true;  # Allow multiple search windows
      description = "Floating fuzzy file finder with preview that opens files in nvim";
    })
    # Runtime Settings (floating utility)
    # Layer-shell overlay toggled via QuickShell IPC — no real window for the
    # compositor to manage, so it must not own a workspace.
    (mkFloatingUtilityApp {
      name = "runtime-settings";
      display_name = "Runtime Settings";
      command = "toggle-runtime-settings";
      parameters = "";
      expected_class = "quickshell";  # Layer-shell surface, daemon won't match
      icon = iconPath "runtime-settings.svg";
      nix_package = "pkgs.quickshell";
      description = "QuickShell settings panel for managing curated commands and runtime configuration";
    })
  ];

  globalNonOwningLaunchables = [
    (mkApp {
      name = "pittampalli-vscode-workspace";
      display_name = "Pittampalli VS Code Workspace";
      command = "code";
      parameters = "--new-window /home/vpittamp/.config/Code/User/workspaces/PittampalliOrg.code-workspace";
      scope = "global";
      expected_class = "Code";
      icon = "vscode";
      nix_package = "pkgs.vscode";
      multi_instance = true;
      fallback_behavior = "skip";
      description = "Open the PittampalliOrg stacks, workflow-builder, and claude-code-src multi-root VS Code workspace";
    })
  ];

  nonOwningLaunchables = floatingUtilityApplications ++ globalNonOwningLaunchables;

  applications = workspaceOwningApplications ++ nonOwningLaunchables;

  # Additional validation: check for duplicate names
  appNames = map (app: app.name) applications;
  duplicates = lib.filter (name:
    (lib.length (lib.filter (n: n == name) appNames)) > 1
  ) (lib.unique appNames);

  workspaceAssignments = builtins.foldl'
    (acc: app:
      if app ? preferred_workspace && (! (app ? scratchpad && app.scratchpad)) then
        acc // {
          "${toString app.preferred_workspace}" =
            (acc."${toString app.preferred_workspace}" or []) ++ [ app.name ];
        }
      else
        acc
    )
    {}
    workspaceOwningApplications;

  duplicateWorkspaces = lib.filter (workspace:
    lib.length (workspaceAssignments.${workspace}) > 1
  ) (builtins.attrNames workspaceAssignments);

  # Additional validation: check workspace validity
  # Scratchpad apps: 0 (special marker for scratchpad home)
  # All other apps with preferred_workspace must use a positive workspace number.
  invalidWorkspaces = lib.filter (app:
    if app ? preferred_workspace then
      let
        isScratchpad = if app ? scratchpad then app.scratchpad else false;
        ws = app.preferred_workspace;
      in
        if isScratchpad then
          ws != 0  # Scratchpad apps must use workspace 0
        else
          ws < 1
    else
      false
  ) applications;

  # Additional validation: check name format (kebab-case or reverse-domain notation)
  # Allows: kebab-case (foo-bar) and reverse-domain (com.example.app)
  invalidNames = lib.filter (app:
    builtins.match "[a-z0-9.-]+" app.name == null
  ) applications;

  # Perform all validations
  validated =
    if duplicates != [] then
      throw "Duplicate application names found: ${builtins.concatStringsSep ", " duplicates}"
    else if invalidWorkspaces != [] then
      let
        invalidList = map (app:
          let
            isScratchpad = if app ? scratchpad then app.scratchpad else false;
            ws = if app ? preferred_workspace then app.preferred_workspace else 0;
            reason =
              if isScratchpad then "scratchpad app must be 0"
              else "workspace must be >=1";
          in
            "${app.name} (WS ${toString ws}, ${reason})"
        ) invalidWorkspaces;
      in
        throw "Invalid workspace numbers:\n  ${builtins.concatStringsSep "\n  " invalidList}"
    else if duplicateWorkspaces != [] then
      let
        duplicateList = map (workspace:
          "WS ${workspace}: ${builtins.concatStringsSep ", " workspaceAssignments.${workspace}}"
        ) duplicateWorkspaces;
      in
        throw "Duplicate preferred_workspace assignments found:\n  ${builtins.concatStringsSep "\n  " duplicateList}"
    else if invalidNames != [] then
      throw "Invalid application names (must be kebab-case or reverse-domain): ${builtins.concatStringsSep ", " (map (app: app.name) invalidNames)}"
    else
      {
        applications = applications;
        workspaceOwningApplications = workspaceOwningApplications;
        workspaceUtilityApplications = workspaceUtilityApplications;
        floatingUtilityApplications = floatingUtilityApplications;
        nonOwningLaunchables = nonOwningLaunchables;
      };

in
# Export validated registry partitions.
validated
