{ config, pkgs, lib, osConfig ? null, ... }:

let
  hostName =
    if osConfig != null && osConfig ? networking && osConfig.networking ? hostName
    then osConfig.networking.hostName
    else null;
  supportedHosts = [ "ryzen" "thinkpad" "surface" "surface-pro3" ];
  enableDevGateway = builtins.elem hostName supportedHosts;
  gatewayName = "dev";
  gatewayEndpoint = "https://openshell-dev.tail286401.ts.net:8080";
  oidcIssuer = "https://keycloak-dev.tail286401.ts.net/realms/platform";
  oidcClientId = "openshell-cli";
  # Dev gateway serves a tailnet-dev-ca TLS cert for SNI openshell-dev.tail286401.ts.net
  # and authenticates human CLI callers via Keycloak OIDC (PKCE / device grant), so
  # workstations no longer export cluster-wide mTLS client credentials or run a
  # kubeconfig sync hook at activation time.
  gatewayMetadata = builtins.toJSON {
    name = gatewayName;
    gateway_endpoint = gatewayEndpoint;
    is_remote = true;
    gateway_port = 0;
    auth_mode = "oidc";
    oidc_issuer = oidcIssuer;
    oidc_client_id = oidcClientId;
  };
  openshellConfigRoot = "${config.home.homeDirectory}/.config/openshell";
  activeGatewaySeed = pkgs.writeText "openshell-active-gateway" "${gatewayName}\n";

  # NVIDIA OpenShell - sandboxed runtime for autonomous AI agents
  # https://github.com/NVIDIA/OpenShell
  # Pinned to v0.0.111, the newest release that still ships the linux
  # platform wheel. v0.0.113 publishes only a py3-none-any wheel with no
  # `.data/scripts/openshell` binary — taking it would silently remove the
  # `openshell` command from PATH and leave just the Python library.
  # Requires Docker running for sandbox operations
  openshellPkg = pkgs.python3Packages.buildPythonPackage rec {
    pname = "openshell";
    version = "0.0.111";
    format = "wheel";

    src = pkgs.fetchurl {
      url = "https://files.pythonhosted.org/packages/13/43/5e7389d2404fb293e8b8d0f6af0a8c33c0292072a3cb709f11fa3594d9ad/openshell-${version}-py3-none-manylinux_2_39_x86_64.whl";
      hash = "sha256-XtBIS+sqcl5azOQgRgB8prFA/cdNBBbKjqw/tzyLD88=";
    };

    nativeBuildInputs = [
      pkgs.autoPatchelfHook
    ];

    buildInputs = [
      pkgs.stdenv.cc.cc.lib
    ];

    dependencies = with pkgs.python3Packages; [
      cloudpickle
      grpcio
      httpx
      protobuf
    ];

    doCheck = false;

    meta = {
      description = "NVIDIA OpenShell - sandboxed runtime for autonomous AI agents";
      homepage = "https://github.com/NVIDIA/OpenShell";
      license = lib.licenses.asl20;
      platforms = [ "x86_64-linux" ];
      mainProgram = "openshell";
    };
  };
in
lib.mkMerge [
  {
    home.packages = [ openshellPkg ];
  }
  (lib.mkIf enableDevGateway {
    # This module REGISTERS the dev OIDC gateway; the CLI owns which one is ACTIVE.
    #
    # Both of those used to be declared here, and together they made a second
    # gateway unusable. `active_gateway` was an xdg.configFile — a symlink into
    # the read-only store — so `openshell gateway select` could only ever fail
    # with "Read-only file system (os error 30)". And OPENSHELL_GATEWAY pinned
    # the choice regardless, because the environment variable outranks the file
    # in the CLI's resolution order.
    #
    # The registration stays declarative. The selection is seeded once (or
    # migrated off retired `ryzen-internal`), as a real writable file, and
    # never overwritten once the user selects another gateway.
    # force = true cleanly replaces a pre-existing hand-added `dev/metadata.json`
    # (from `openshell gateway add`) without touching sibling OIDC token files.
    xdg.configFile."openshell/gateways/${gatewayName}/metadata.json" = {
      text = gatewayMetadata;
      force = true;
    };

    home.activation.openshellSeedActiveGateway = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      active="${openshellConfigRoot}/active_gateway"
      # Migration: an older generation left a store symlink here. Removing
      # it is what makes the file writable; home-manager's own cleanup already
      # ran by writeBoundary, so this only catches a stale link.
      if [ -L "$active" ]; then
        $DRY_RUN_CMD ${pkgs.coreutils}/bin/rm -f "$active"
      fi
      current_active=""
      if [ -f "$active" ]; then
        current_active="$(${pkgs.coreutils}/bin/tr -d '[:space:]' < "$active" || true)"
      fi
      if [ ! -e "$active" ] || [ "$current_active" = "ryzen-internal" ]; then
        $DRY_RUN_CMD ${pkgs.coreutils}/bin/mkdir -p ${openshellConfigRoot}
        $DRY_RUN_CMD ${pkgs.coreutils}/bin/install -m600 ${activeGatewaySeed} "$active"
      fi
    '';
  })
]
