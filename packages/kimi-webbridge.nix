# Kimi WebBridge — browser control CLI and MCP server (Moonshot AI)
#
# Drives the user's real Chrome via the Kimi WebBridge Chrome extension:
# the extension auto-connects as a WebSocket client to ws://127.0.0.1:10086/ws,
# served by `kimi-webbridge mcp`; agents then run one-shot commands such as
#   kimi-webbridge navigate '{"url":"https://example.com"}'
#   kimi-webbridge snapshot
#
# Upstream ships no package-lock.json, so we vendor a generated one in
# packages/kimi-webbridge/package-lock.json (npm install --package-lock-only
# --ignore-scripts) and copy it into the source in postPatch.
#
# SECURITY PATCH: upstream `new WebSocketServer({ port, path })` binds all
# interfaces (0.0.0.0). We patch src/mcp.js to bind localhost only — the
# bridge must never be reachable off-machine. --replace-fail makes a future
# upstream change fail loudly instead of silently dropping the patch.
#
# Also ships `kimi-webbridge-mcp-stdio` (mcp-stdio.js): an MCP stdio ⇄
# WebSocket proxy so agents can register kimi-webbridge as an MCP server
# without a second `mcp` process fighting the user-service bridge for port
# 10086. Needs Node ≥ 22 for the global WebSocket client.
{ lib, buildNpmPackage, fetchurl, makeWrapper, nodejs }:

buildNpmPackage rec {
  pname = "kimi-webbridge";
  version = "0.1.3";

  src = fetchurl {
    url = "https://registry.npmjs.org/kimi-webbridge/-/kimi-webbridge-${version}.tgz";
    hash = "sha256-OBtJu05uMz0qVCRrsLH5GipI7Ybz3nbAUhWHWM77YxQ=";
  };

  postPatch = ''
    cp ${./kimi-webbridge/package-lock.json} package-lock.json

    substituteInPlace src/mcp.js \
      --replace-fail 'port: CONFIG.WS_PORT,' 'port: CONFIG.WS_PORT, host: "127.0.0.1",' \
      --replace-fail '            default:' '            case "ping": this.#send({ type: "pong" }); break; default:'
  '';

  npmDepsHash = "sha256-UsxvFITnyXSDjeaVTxuCuj47Qq7lZQBprxh4VNHsvyo=";

  nativeBuildInputs = [ makeWrapper ];

  # Pure runtime package — upstream has no build script.
  dontNpmBuild = true;

  # The stdio proxy is our own code, not upstream's — installed next to the
  # CLI and wrapped with the same node the rest of the package runs on.
  postInstall = ''
    install -Dm644 ${./kimi-webbridge/mcp-stdio.js} \
      $out/lib/node_modules/kimi-webbridge/mcp-stdio.js
    makeWrapper ${nodejs}/bin/node $out/bin/kimi-webbridge-mcp-stdio \
      --add-flags "$out/lib/node_modules/kimi-webbridge/mcp-stdio.js"
  '';

  meta = {
    description = "Browser control CLI and MCP server for the Kimi WebBridge Chrome extension";
    homepage = "https://www.kimi.com/features/webbridge";
    license = lib.licenses.mit;
    mainProgram = "kimi-webbridge";
  };
}
