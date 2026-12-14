# Microsoft Surface Pro 3 (2014) Configuration
# Intel Core i5-4300U (Haswell) with HD Graphics 4400, 3.7 GiB RAM
#
# A near-parity sibling of configurations/surface.nix. It diverges on hardware
# (Haswell, not Kaby Lake R — see hardware/surface-pro3.nix) and drops exactly
# three things: the linux-surface kernel, Podman, and CUPS printing.
#
# The first cut of this file trimmed far more on the assumption that a 3.7 GiB
# machine could not carry it. Measurement said otherwise: full parity is 40.1
# GiB against 35.0 GiB trimmed, a 5.1 GiB difference on a 108 GiB root, and
# every module dropped for "memory" except Podman and printing turned out to
# define no systemd units at all. Only those two run anything, so only those
# two are still off. See the "DELIBERATELY NOT IMPORTED" block below.
#
# Deploys happen over tailscale from ryzen (never build on the Pro 3 itself):
#   nixos-rebuild switch --flake .#surface-pro3 \
#     --target-host vpittamp@surface-pro --use-remote-sudo
#
{ config, lib, pkgs, inputs, ... }:

let
  # Firefox 146+ overlay for native Wayland fractional scaling support
  pkgs-unstable = import inputs.nixpkgs-bleeding {
    system = pkgs.stdenv.hostPlatform.system;
    config.allowUnfree = true;
  };
  # Latest lazygit/lazydocker without bumping the main channel (see flake.nix)
  pkgs-lazygit = import inputs.nixpkgs-lazygit {
    system = pkgs.stdenv.hostPlatform.system;
    config.allowUnfree = true;
  };
  # HA >= 2026.9 for the Jev integration without bumping the main channel (see
  # flake.nix nixpkgs-ha)
  pkgs-ha = import inputs.nixpkgs-ha {
    system = pkgs.stdenv.hostPlatform.system;
    config.allowUnfree = true;
  };
in
{
  imports = [
    # Base configuration
    ./base.nix

    # Hardware
    ../hardware/surface-pro3.nix

    # nixos-hardware modules for Intel laptops
    inputs.nixos-hardware.nixosModules.common-cpu-intel
    inputs.nixos-hardware.nixosModules.common-pc-laptop
    inputs.nixos-hardware.nixosModules.common-pc-laptop-ssd

    # Desktop environment (Sway - Wayland compositor)
    ../modules/desktop/sway.nix

    # Services
    ../modules/services/networking.nix
    ../modules/services/keyd.nix
    ../modules/services/onepassword.nix
    ../modules/services/development.nix

    # Home Assistant Core — version override below; the module file carries the
    # full rationale.
    ../modules/services/home-assistant.nix
    ../modules/services/home-assistant-watchdog.nix

    # Wi-Fi link watchdog — this host is reachable only over Wi-Fi and has no
    # local user to notice when NetworkManager stops trying. See the module.
    ../modules/services/wifi-watchdog.nix
    ../modules/services/nm-profile-hygiene.nix

    # Bare metal essentials (no Podman/printing here — see below)
    ../modules/services/bare-metal.nix

    # Browser integrations. These were dropped in the first cut of this file on
    # the assumption they cost RAM; measurement showed otherwise. None of the
    # six defines a systemd unit — they install packages and policy files, so
    # they are inert until an application is launched. Restoring them costs
    # ~5.0 GiB of a 108 GiB root and nothing resident.
    ../modules/desktop/firefox-1password.nix
    ../modules/desktop/chrome-claude.nix
    ../modules/desktop/chrome-kimi-webbridge.nix
    ../modules/desktop/chrome-chatgpt.nix
    ../modules/desktop/chrome-bookmarks.nix
    ../modules/desktop/chrome-sync.nix
    ../modules/desktop/chrome-gemini.nix
    ../modules/desktop/chrome-webmcp.nix

    # ========== DELIBERATELY NOT IMPORTED (vs configurations/surface.nix) ==========
    #
    # inputs.nixos-hardware.nixosModules.microsoft-surface-common
    #   Builds the linux-surface patched kernel, which has no binary cache. On
    #   this CPU that is hours of compilation, and the Pro 3 gains nothing from
    #   it: its digitizer is an N-trig HID device (NTRG0001 1B96:1B05) that
    #   mainline already drives. Confirmed enumerating on the stock 6.12 kernel
    #   during install. services.iptsd is omitted for the same reason — IPTS is
    #   Surface Pro 4 and newer, so on this machine it has nothing to talk to.
    #
    # Podman and CUPS printing (see services.bare-metal below)
    #   The only two dropped pieces that run always-on daemons. Kept off because
    #   this machine has 3.7 GiB of RAM, not because of their ~115 MiB on disk.
    #
    ../modules/services/cachix-deploy.nix
  ];

  # HA >= 2026.9 for the Jev integration (HA-Jev 1.9.0 declares 2026.9 as its
  # minimum; the main nixpkgs lock carries 2026.6.1). Only this host runs Jev
  # (home 215) — ryzen/114 stays on the main pin until the next channel bump.
  # The NixOS module resolves extraComponents/availableComponents against this
  # overridden package. See flake.nix nixpkgs-ha.
  services.home-assistant.package = pkgs-ha.home-assistant;

  # Kept byte-identical to configurations/surface.nix on purpose: these overlays
  # decide store paths, and CI already builds and pushes the `surface` closure to
  # pittampalli.cachix.org (see .github/workflows/deploy.yml). Matching them
  # means this host downloads those derivations instead of building them.
  # diffnav and gh-enhance are not in nixpkgs at all — home-modules/profiles/
  # base-home.nix imports tools that reference them, so these are load-bearing.
  nixpkgs.overlays = [
    (final: prev: {
      firefox = pkgs-unstable.firefox;
      firefox-unwrapped = pkgs-unstable.firefox-unwrapped;

      lazygit = (import ../packages/with-terminfo.nix { pkgs = prev; }) pkgs-lazygit.lazygit "lazygit";
      lazydocker = (import ../packages/with-terminfo.nix { pkgs = prev; }) pkgs-lazygit.lazydocker "lazydocker";
      k9s = (import ../packages/with-terminfo.nix { pkgs = prev; }) (prev.callPackage ../packages/k9s.nix { k9s = prev.k9s; }) "k9s";
      gh-dash = prev.callPackage ../packages/gh-dash.nix { };
      gh-enhance = prev.callPackage ../packages/gh-enhance.nix { };
      diffnav = prev.callPackage ../packages/diffnav.nix { };

      # NOTE: google-chrome stable comes straight from nixpkgs (149+). Do NOT pin
      # an older version here: Chrome's fallback Cast CRL expires 20 weeks after
      # the browser build date (cast_crl.cc "CRL - Not time-valid"), after which
      # cast device auth fails and the picker shows "No devices found".
      # (A stale 145 pin caused exactly that on 2026-07-29.)

      # Google Chrome Beta is the sole Chrome browser across all hosts
      google-chrome-beta = prev.callPackage ../packages/google-chrome-beta.nix { };
      google-chrome = final.google-chrome-beta;
    })
  ];

  # System identification
  networking.hostName = "surface-pro3";

  # Enable Sway Wayland compositor
  services.sway.enable = true;

  # ========== BARE METAL FEATURES ==========
  # The only two pieces still dropped vs surface.nix. Both add always-running
  # daemons (podman socket + aardvark-dns; cupsd + cups-browsed + avahi), which
  # is the whole reason they stay off — their disk cost is only ~115 MiB.
  services.bare-metal = {
    enable = true;
    enableVirtualization = false;  # 2 cores / 3.7 GiB — nothing to spare
    enablePodman = false;          # resident daemon; off for RAM headroom
    enablePrinting = false;        # resident daemon; no printer on this host
    enableFingerprint = false;     # Surface Pro 3 has no fingerprint reader
    enableGaming = false;

    # This host is administered entirely over tailscale — it has no local user
    # session most of the time, so a lid-triggered suspend takes it off the
    # network with no way to bring it back short of physically pressing power.
    # It dropped off the tailnet exactly that way during bring-up. The default
    # externalPower/docked values already keep it awake; "lock" on battery is
    # the deliberate divergence, trading standby time for reachability. (Type
    # Cover closed == lid closed on a Surface, which makes this easy to trip.)
    lidPolicy.battery = "lock";

    # Same reasoning as lidPolicy above, for the idle path: this host runs Home
    # Assistant for the whole house and is reachable only over tailscale. It
    # keeps a greetd/Sway session on tty1 that nobody touches, so logind's
    # default IdleAction=suspend after 30min would put the automation hub to
    # sleep with no way to wake it remotely -- suspend is not wakeable by
    # inbound network traffic here. Observed repeatedly dropping off the tailnet.
    idlePolicy.action = "ignore";
  };

  # Display manager - greetd for Wayland/Sway login
  services.greetd = {
    enable = true;
    settings = {
      default_session = {
        command = "${pkgs.tuigreet}/bin/tuigreet --time --remember --cmd sway";
        user = "greeter";
      };
    };
  };

  # Swap: zram-first in compressed RAM (priority 100 > disk swap partition).
  # On a 3.7 GiB RAM host running Home Assistant, absorbing working-set bursts
  # in compressed RAM avoids SATA SSD swap stalls.
  zramSwap = {
    enable = true;
    memoryPercent = 50;
    priority = 100;
  };

  # Guard against OOM freezes while protecting Home Assistant and remote access.
  services.earlyoom = {
    enable = true;
    freeMemThreshold = 5;
    freeSwapThreshold = 10;
    extraArgs = [
      "--avoid" "^(\\.hass-wrapped|hass|sshd|tailscaled|sway|herdr)$"
      "--prefer" "^(chrome|chromium)"
    ];
  };

  # Memory management (zram-first on 3.7 GiB RAM)
  boot.kernel.sysctl = {
    "vm.swappiness" = 60;
    "vm.page-cluster" = 0; # disable swap readahead (wasteful on zram)
    "vm.vfs_cache_pressure" = 50;
    "vm.dirty_background_ratio" = 5;
    "vm.dirty_ratio" = 10;
    "vm.laptop_mode" = 5;
    "kernel.sysrq" = 244;
  };

  # Boot configuration for standard x86_64 UEFI.
  # Secure Boot was already disabled in the Surface UEFI during bring-up.
  boot.loader.systemd-boot.enable = true;
  boot.loader.systemd-boot.configurationLimit = 10;
  boot.loader.efi.canTouchEfiVariables = true;

  # Kernel parameters for Haswell. Note these differ from surface.nix: the
  # Kaby Lake PSR workaround there (i915.enable_psr=0) is not needed on
  # Haswell, and this generation defaults to intel_pstate anyway.
  boot.kernelParams = [
    "i915.enable_fbc=1"           # Framebuffer compression (power saving)
    # reboot=pci: the SP3's UEFI hangs on the default warm reboot path, which
    # is why the 2026-09-15 mwifiex oops left the machine dark for 8.5h until a
    # manual power button press -- systemd finished "System Reboot" but the
    # firmware never came back. Force the PCI reboot path so panics and
    # watchdog resets actually power-cycle.
    "reboot=pci"
  ];

  # Panic policy: this is a headless automation hub with nobody watching the
  # console. An oops in the Marvell Wi-Fi driver (mwifiex_pcie_work, twice on
  # 2026-09-15 alone) leaves the kernel half-dead with HA unreachable; turn it
  # into an immediate reboot (10s) instead. Paired with reboot=pci above, a
  # driver crash becomes ~60s of downtime instead of hours.
  boot.kernel.sysctl = {
    "kernel.panic_on_oops" = 1;
    "kernel.panic" = 10;
    # Prevent cross-interface ARP flux when both USB Ethernet (enp0s20u1c2) and
    # Wi-Fi (wlp1s0) are active on the same LAN subnet, and prevent Docker's
    # ipv6 forwarding sysctl from advertising surface-pro3 as an IPv6 router
    # (IsRouter=1 in Neighbor Advertisements) across both NICs to Apple TVs.
    "net.ipv4.conf.all.arp_ignore" = 1;
    "net.ipv4.conf.all.arp_announce" = 2;
    "net.ipv6.conf.all.forwarding" = lib.mkForce 0;
    "net.ipv6.conf.default.forwarding" = lib.mkForce 0;
  };

  systemd.services.home-manager-vpittamp = {
    serviceConfig = {
      Restart = "on-failure";
      RestartSec = "2s";
      StartLimitBurst = 3;
      StartLimitIntervalSec = 30;
    };
  };

  # NetworkManager for WiFi.
  networking.networkmanager.enable = true;

  # Wi-Fi power save off. The Marvell 88W8897 is already the least reliable part
  # of this machine -- its Bluetooth half wedges on its own (see
  # home-assistant-watchdog.nix) -- and this host is a headless always-on hub
  # where a few hundred mW of savings buys nothing and a deaf radio costs the
  # whole house its automation.
  networking.networkmanager.wifi.powersave = false;

  # Declarative Wi-Fi profile, mirroring configurations/surface.nix. The PSK is
  # NOT in this repo: it is substituted at runtime from
  # /etc/NetworkManager/secrets.env (root:root 0600, provisioned out-of-band).
  #
  # This was previously left stateful, on the reasoning that it kept the PSK out
  # of the repo. The env-file indirection already achieves that, and leaving it
  # stateful cost 18h43m of downtime on 2026-09-12: a WAN blip dropped the
  # association, NetworkManager fell through to a stale 'XFSETUP-37B4' profile
  # left over from install day (2026-08-07), failed it six times, declared the
  # activation failed, and never tried anything again. Two other strays --
  # 'iPhone (2)' and 'sprinkles' -- were sitting in the same directory as the
  # next versions of the same accident.
  #
  # autoconnect-priority is the direct fix for the fall-through: every profile
  # was tied at 0, so NetworkManager ordered them by timestamp and was free to
  # pick a dead setup SSID over the house network.
  networking.networkmanager.ensureProfiles = {
    environmentFiles = [ "/etc/NetworkManager/secrets.env" ];
    profiles.sprinkles = {
      connection = {
        id = "sprinkles";
        # Reuses the UUID of the existing sprinkles profile on surface-pro3 so
        # this replaces it in place rather than racing a duplicate.
        uuid = "287c6570-1d38-4a58-ab56-a4f481b57aed";
        type = "wifi";
        interface-name = "wlp1s0";
        autoconnect = true;
        autoconnect-priority = 100;
      };
      wifi = {
        mode = "infrastructure";
        ssid = "sprinkles";
        # Pin to 5GHz so mwifiex_pcie never falls back to congested 2.4GHz
        # when 5GHz is available (2.4GHz exhibited 300-1300ms latency and packet loss).
        band = "a";
      };
      wifi-security = {
        auth-alg = "open";
        key-mgmt = "wpa-psk";
        psk = "$SPRINKLES_PSK";
      };
      ipv4.method = "auto";
      ipv6 = {
        addr-gen-mode = "default";
        method = "auto";
      };
    };
  };

  # Enforce single-homed networking when docked on Gigabit Ethernet (enp*):
  # disconnect wlp1s0 whenever wired Ethernet is up so surface-pro3 never
  # dual-homes on 10.0.0.0/24 (preventing mDNS/IPv6 flapping and keeping the
  # Marvell mwifiex_pcie radio idle so it cannot contend on 5GHz or crash the
  # PCIe bus), and automatically bring sprinkles back up on wlp1s0 if Ethernet
  # is ever unplugged.
  networking.networkmanager.dispatcherScripts = [
    {
      source = pkgs.writeShellScript "90-prefer-wired-over-wifi" ''
        iface="''${1:-}"
        action="''${2:-}"
        nmcli="${pkgs.networkmanager}/bin/nmcli"

        wired_connected() {
          "$nmcli" -t -f DEVICE,TYPE,STATE device status 2>/dev/null \
            | ${pkgs.gnugrep}/bin/grep -Eq '^enp[^:]*:ethernet:(connected|connecting)'
        }

        case "$iface:$action" in
          enp*:up|enp*:dhcp4-change)
            "$nmcli" --wait 0 device disconnect wlp1s0 >/dev/null 2>&1 &
            ;;
          wlp1s0:up|wlp1s0:dhcp4-change)
            if wired_connected; then
              "$nmcli" --wait 0 device disconnect wlp1s0 >/dev/null 2>&1 &
            fi
            ;;
          enp*:down)
            if ! wired_connected; then
              "$nmcli" --wait 0 connection up sprinkles ifname wlp1s0 >/dev/null 2>&1 &
            fi
            ;;
        esac
      '';
      type = "basic";
    }
  ];

  # Remove the stale profiles that caused the outage. ensureProfiles writes to
  # /run and never touches /etc, so declaring the profile above does not by
  # itself displace them -- they keep competing. Nothing here is meant to be
  # stateful: this host never leaves the house, so any profile that is not the
  # declared one is by definition a leftover.
  services.nmProfileHygiene = {
    enable = true;
    keep = [ ];
  };

  # Wi-Fi link watchdog. NetworkManager giving up permanently is what turned a
  # WAN blip into an 18-hour outage; nothing on a headless host notices or
  # retries. rebootAfter is on here specifically because this box runs the
  # house and has no local user to notice it is gone.
  services.wifiWatchdog = {
    enable = true;
    interface = "wlp1s0";
    connection = "sprinkles";
    kernelModule = "mwifiex_pcie";
    rebootAfter = true;
  };

  # Firewall: base networking.nix enables it with SSH/Tailscale only; also allow
  # mDNS so Chrome Chromecast / TV discovery works on the LAN.
  networking.firewall.allowedUDPPorts = [ 5353 ];
  networking.firewall.checkReversePath = "loose";  # For Tailscale

  # Fonts - Nerd Fonts for desktop shell glyph icons
  fonts = {
    packages = let nerdFonts = pkgs."nerd-fonts"; in [
      nerdFonts.jetbrains-mono
      nerdFonts.fira-code
      nerdFonts.ubuntu
      nerdFonts.symbols-only
    ];
    fontconfig.defaultFonts = {
      monospace = [ "JetBrainsMono Nerd Font Mono" ];
      sansSerif = [ "Ubuntu Nerd Font" ];
    };
  };

  # Display - HD Graphics 4400 via modesetting. Panel is 2160x1440 (~216 PPI);
  # scaling is handled by Sway (scale 1.5, see home-modules/desktop/sway.nix).
  services.xserver = {
    videoDrivers = [ "modesetting" ];
  };

  environment.sessionVariables = {
    XCURSOR_SIZE = "24";
    _JAVA_OPTIONS = "-Dsun.java2d.uiScale=1.0";
    ELECTRON_FORCE_IS_PACKAGED = "true";

    # Haswell uses the legacy i965 VA-API driver, NOT iHD. surface.nix sets
    # LIBVA_DRIVER_NAME = "iHD" because Kaby Lake R supports it; that value
    # here would silently disable hardware video decode entirely.
    LIBVA_DRIVER_NAME = "i965";

    NIXOS_OZONE_WL = "1";
  };

  # Type Cover touchpad
  services.libinput = {
    enable = true;
    touchpad = {
      naturalScrolling = true;
      tapping = true;
      clickMethod = "clickfinger";
      disableWhileTyping = true;
      scrollMethod = "twofinger";
      accelProfile = "adaptive";
      accelSpeed = "0.0";
    };
  };

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
  powerManagement.cpuFreqGovernor = lib.mkDefault "powersave";
  hardware.graphics.enable = true;
  hardware.enableRedistributableFirmware = true;
  services.fwupd.enable = true;

  # Garbage collection is inherited from base.nix (weekly, --delete-older-than
  # 7d). Not overridden here: base.nix defines nix.gc.options without mkDefault,
  # so any value set here is a module conflict rather than an override.

  # 1Password. gui.enable adds the package plus polkit config and no systemd
  # unit, so it costs 513.6 MiB on disk and nothing resident until launched —
  # and the Walker `*` provider needs the GUI running to unlock the CLI.
  services.onepassword = {
    enable = true;
    user = "vpittamp";
    gui.enable = true;
    automation = {
      enable = true;
      tokenReference = "op://Employee/kzfqt6yulhj6glup3w22eupegu/credential";
    };
    passwordManagement.enable = false;
    ssh.enable = true;
  };

  # Fallback password for initial setup (change with passwd)
  users.users.vpittamp.initialPassword = lib.mkDefault "nixos";

  # TPM 2.0 is present on the Pro 3 and exposed as /dev/tpm0
  security.tpm2.enable = true;

  users.users.vpittamp.extraGroups = [ "wheel" "networkmanager" "video" "seat" "input" "onepassword" "tss" ];

  # Bluetooth (Marvell 88W8897 AVASTAR WiFi/BT composite — same chip as the
  # Laptop 2, USB-attached BT side)
  hardware.bluetooth = {
    enable = true;
    powerOnBoot = true;
    settings.General.Experimental = true;
  };
  services.blueman.enable = true;

  services.upower.enable = true;

  # TLP off for the same reason as surface.nix (Surface power management is
  # better left to the kernel + thermald than to TLP's defaults).
  services.tlp.enable = lib.mkForce false;
  services.power-profiles-daemon.enable = false;
  services.thermald.enable = true;

  environment.systemPackages = with pkgs; [
    ghostty
    brightnessctl

    # Icon rasterisation for the PWA install path (pwa-helpers)
    imagemagick
    librsvg

    # Remote access
    tailscale

    # Power management utilities
    powertop
    acpi

    # Hardware info
    pciutils
    usbutils
    lshw

    # VA-API verification (expect i965, not iHD, on this machine)
    libva-utils

    # TPM 2.0 tooling
    tpm2-tools

    # Screenshots / recording (Wayland)
    grim
    slurp
  ];

  # Cachix Deploy agent, so a push to main updates this host together with
  # ryzen/thinkpad/surface instead of leaving it a commit behind until someone
  # ssh-deploys it (that lag is how the fleet ends up on mismatched herdr
  # builds). Token item: "Cachix Deploy Agent Surface-Pro3" in the CLI vault,
  # provisioned by cachix-token-provision on first boot with 1Password signed in.
  services.cachix-deploy = {
    enable = true;
    onePassword = {
      enable = true;
      tokenReference = "op://CLI/Cachix Deploy Agent Surface-Pro3/token";
    };
  };
}
