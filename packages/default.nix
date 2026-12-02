# Package outputs
# Built with: nix build .#<package>
#
# The container/KubeVirt/Hetzner/Incus VM image builders were removed in 2026-07
# along with their (unmaintained / eval-broken) target configurations. The two
# maintained machines are nixosConfigurations.{thinkpad,ryzen}; `default` points
# at the ThinkPad system closure so `nix build` and `nix flake check` verify a
# real artifact.
{ inputs, self, ... }:
{
  perSystem = { system, pkgs, ... }: {
    packages = {
      # Default build target: the ThinkPad system closure.
      default = self.nixosConfigurations.thinkpad.config.system.build.toplevel;

      idpbuilder = pkgs.callPackage ./idpbuilder.nix {
        idpbuilderSrc = inputs.idpbuilder-src;
      };

      # GitHub Agentic Workflows — gh CLI extension
      gh-aw = pkgs.callPackage ./gh-aw.nix { };
      gh-dash = pkgs.callPackage ./gh-dash.nix { };
      gh-enhance = pkgs.callPackage ./gh-enhance.nix { };
      diffnav = pkgs.callPackage ./diffnav.nix { };

      # K9s — Kubernetes TUI pinned to v0.51.0
      k9s = pkgs.callPackage ./k9s.nix { };

      # Kimi WebBridge — browser control CLI/MCP bridge for Chrome
      kimi-webbridge = pkgs.callPackage ./kimi-webbridge.nix { };

      # GoogleChromeLabs Example Agentic Chrome Extension for WebMCP
      webmcp-extension = pkgs.callPackage ./webmcp-extension.nix { };

      # Read-only prediction markets MCP server (Kalshi/Polymarket/PredictIt)
      prediction-markets-mcp = pkgs.callPackage ./prediction-markets-mcp.nix { };

      # OpenAI Codex CLI — 0.171.0 with GPT-6.1 Sol support
      codex = pkgs.callPackage ./codex.nix { };

      # Google Antigravity CLI — 1.5.13 with Gemini 4 Argon
      antigravity-cli = pkgs.callPackage ./antigravity-cli.nix { };
      agy = pkgs.callPackage ./antigravity-cli.nix { };

      # GitHub Copilot — agent-native desktop app (github/app)
      github-copilot = pkgs.callPackage ./github-copilot.nix { };

      # T3 Code — open-source desktop app & CLI for coding agents (pingdotgg/t3code)
      t3code = pkgs.callPackage ./t3code.nix { };
      t3code-cli = pkgs.callPackage ./t3code-cli.nix { };

      # 1Password CLI & GUI — latest upstream releases (2.39.0 / 8.12.38)
      _1password-cli = pkgs.callPackage ./onepassword-cli.nix { };
      _1password-gui = pkgs.callPackage ./onepassword-gui.nix { };

      # Cachix Deploy specification
      # Build with: nix build .#deploy
      # Used by GitHub Actions to trigger deployments to agents
      deploy =
        let
          cachix-deploy-lib = inputs.cachix-deploy-flake.lib pkgs;
        in
        cachix-deploy-lib.spec {
          agents = {
            thinkpad = self.nixosConfigurations.thinkpad.config.system.build.toplevel;
            ryzen = self.nixosConfigurations.ryzen.config.system.build.toplevel;
            surface = self.nixosConfigurations.surface.config.system.build.toplevel;
            surface-pro3 = self.nixosConfigurations.surface-pro3.config.system.build.toplevel;
          };
        };
    };
  };
}
