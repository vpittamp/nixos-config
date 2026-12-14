# 1Password CLI Tools Configuration
# Uses `op run` for secure credential injection
#
# Note: The official 1Password shell-plugins flake has a known bug (#485)
# with IFD and socket files. Using manual `op run` wrappers instead.
#
# Updated: 2026-01-06 with Cachix integration
{ config, pkgs, lib, inputs, ... }:

{
  programs.bash.initExtra = ''
    # 1Password CLI completion
    if command -v op >/dev/null 2>&1; then
      source <(op completion bash) 2>/dev/null || true
    fi

    # Helper to sign in
    op-signin() {
      eval $(op signin)
    }

    # Run `op run` using the 1Password Service Account token when available,
    # keeping OP_SERVICE_ACCOUNT_TOKEN scoped strictly to `op` (never leaked
    # into the wrapped CLI child process). Used for CLI-vault wrappers so they
    # do not trigger 1Password Desktop approval popups.
    _op_run_service() {
      local env_file="$1"
      shift
      local sa_token="''${OP_SERVICE_ACCOUNT_TOKEN:-}"
      local sa_token_file="''${OP_SERVICE_ACCOUNT_TOKEN_FILE:-/var/lib/onepassword/service-account-token}"
      if [ -z "$sa_token" ] && [ -r "$sa_token_file" ]; then
        sa_token="$(${pkgs.coreutils}/bin/tr -d '\r\n' < "$sa_token_file")"
      fi
      if [ -n "$sa_token" ]; then
        ${pkgs.coreutils}/bin/env -u OP_BIOMETRIC_UNLOCK_ENABLED OP_SERVICE_ACCOUNT_TOKEN="$sa_token" \
          op run --env-file="$env_file" -- ${pkgs.coreutils}/bin/env -u OP_SERVICE_ACCOUNT_TOKEN "$@"
      else
        op run --env-file="$env_file" -- "$@"
      fi
    }

    # =============================================================
    # CLI Tool Wrappers using op run
    # =============================================================

    # Reuse GitHub CLI's login before consulting 1Password.
    gh() {
      if [ "''${1:-}" = "auth" ] ||
         ${pkgs.gh}/bin/gh auth token --hostname "''${GH_HOST:-github.com}" >/dev/null 2>&1; then
        ${pkgs.gh}/bin/gh "$@"
      elif op account list >/dev/null 2>&1; then
        gh-op "$@"
      else
        ${pkgs.gh}/bin/gh "$@"
      fi
    }

    gh-op() {
      GH_TOKEN='op://Employee/Github Personal Access Token/token' \
        ${pkgs.coreutils}/bin/env -u OP_SERVICE_ACCOUNT_TOKEN op run -- ${pkgs.gh}/bin/gh "$@"
    }

    # Hetzner Cloud CLI
    hcloud() {
      local env_file=$(mktemp)
      echo 'HCLOUD_TOKEN="op://CLI/Hetzner Cloud API/token"' > "$env_file"
      _op_run_service "$env_file" ${pkgs.hcloud}/bin/hcloud "$@"
      local exit_code=$?
      rm -f "$env_file"
      return $exit_code
    }

    # OpenAI CLI
    openai() {
      local env_file=$(mktemp)
      echo 'OPENAI_API_KEY="op://CLI/OPENAI_API_KEY/api key"' > "$env_file"
      _op_run_service "$env_file" ${pkgs.python3Packages.openai}/bin/openai "$@"
      local exit_code=$?
      rm -f "$env_file"
      return $exit_code
    }

    # Argo CD CLI
    argocd() {
      local env_file=$(mktemp)
      echo 'ARGOCD_AUTH_TOKEN="op://CLI/shdhimokibw653iy5gkyzay4qy/auth token"' > "$env_file"
      echo 'ARGOCD_SERVER="op://CLI/shdhimokibw653iy5gkyzay4qy/address"' >> "$env_file"
      _op_run_service "$env_file" ${pkgs.argocd}/bin/argocd "$@"
      local exit_code=$?
      rm -f "$env_file"
      return $exit_code
    }

    # Cachix binary cache
    cachix() {
      # Only inject token for commands that require auth
      local auth_commands="push|authtoken|generate-keypair|pin|remove"
      local sa_token_file="''${OP_SERVICE_ACCOUNT_TOKEN_FILE:-/var/lib/onepassword/service-account-token}"

      if [[ "''${1:-}" =~ ^($auth_commands)$ ]] && { [ -n "''${OP_SERVICE_ACCOUNT_TOKEN:-}" ] || [ -r "$sa_token_file" ] || op account list &> /dev/null 2>&1; }; then
        local env_file=$(mktemp)
        echo 'CACHIX_AUTH_TOKEN="op://CLI/Cachix Auth Token/token"' > "$env_file"
        _op_run_service "$env_file" ${pkgs.cachix}/bin/cachix "$@"
        local exit_code=$?
        rm -f "$env_file"
        return $exit_code
      else
        ${pkgs.cachix}/bin/cachix "$@"
      fi
    }

    # MySQL CLI
    mysql() {
      local env_file=$(mktemp)
      echo 'MYSQL_PWD="op://Employee/rqa74rt2b4meswwvutf2dqwy5q/password"' > "$env_file"
      ${pkgs.coreutils}/bin/env -u OP_SERVICE_ACCOUNT_TOKEN op run --env-file="$env_file" -- ${pkgs.mariadb.client}/bin/mysql "$@"
      local exit_code=$?
      rm -f "$env_file"
      return $exit_code
    }

    # =============================================================
    # Passthrough wrappers (no 1Password plugin available)
    # =============================================================

    az() {
      command az "$@"
    }

    psql() {
      ${pkgs.postgresql}/bin/psql "$@"
    }

    pg_dump() {
      ${pkgs.postgresql}/bin/pg_dump "$@"
    }

    # =============================================================
    # Helper functions
    # =============================================================

    op-status() {
      echo "🔐 1Password CLI Tools Status"
      echo "===================================="
      echo ""

      if op vault list &> /dev/null; then
        echo "✅ Authenticated with 1Password"
        echo ""
        echo "Available vaults:"
        op vault list | head -5
      else
        echo "❌ Not authenticated - run: op-signin"
        return 1
      fi

      echo ""
      echo "Configured tools (op run):"
      echo "  ✅ gh-op   - GitHub CLI with the 1Password token (gh uses its saved login first)"
      echo "  ✅ hcloud  - Hetzner Cloud CLI"
      echo "  ✅ openai  - OpenAI CLI"
      echo "  ✅ argocd  - Argo CD CLI"
      echo "  ✅ cachix  - Cachix binary cache"
      echo "  ✅ mysql   - MySQL CLI"
      echo ""
      echo "Passthrough (no 1Password plugin):"
      echo "  ⚪ az      - Azure CLI (use: az login)"
      echo "  ⚪ psql    - PostgreSQL CLI"
      echo "  ⚪ pg_dump - PostgreSQL dump"
    }

    op-test() {
      echo "🧪 Testing 1Password CLI tools..."
      echo ""

      if ! op vault list &> /dev/null; then
        echo "❌ Not authenticated - run: op-signin"
        return 1
      fi
      echo "✅ 1Password CLI working"

      echo ""
      echo "Testing GitHub CLI..."
      if gh auth status &> /dev/null 2>&1; then
        echo "✅ GitHub CLI authenticated"
      else
        echo "⚠️  GitHub CLI needs token in 1Password"
      fi

      echo ""
      echo "Testing Cachix..."
      if op item get "Cachix Auth Token" --vault CLI &> /dev/null 2>&1; then
        echo "✅ Cachix token found"
      else
        echo "⚠️  Cachix token not found in CLI vault"
      fi
    }

    op-list() {
      echo "🔐 1Password CLI Tools"
      echo "======================"
      echo ""
      echo "Configured tools (credentials via op run):"
      echo "  gh-op   - op://Employee/Github Personal Access Token/token (gh uses its saved login first)"
      echo "  hcloud  - op://CLI/Hetzner Cloud API/token"
      echo "  openai  - op://CLI/OPENAI_API_KEY/api key"
      echo "  argocd  - op://CLI/.../auth token"
      echo "  cachix  - op://CLI/Cachix Auth Token/token"
      echo "  mysql   - op://Employee/.../password"
      echo ""
      echo "Passthrough (no 1Password integration):"
      echo "  az, psql, pg_dump"
      echo ""
      echo "Commands: op-signin | op-status | op-test | op-list"
    }

    export GIT_CREDENTIAL_HELPER_GITHUB="command gh auth git-credential"
  '';

  programs.bash.shellAliases = {
    opl = "op-list";
    ops = "op-status";
    opt = "op-test";
    argo = "argocd";
    hc = "hcloud";
    reboot = "hcloud server reboot nixos-hetzner";
  };
}
