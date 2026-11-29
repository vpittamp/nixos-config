# GoogleChromeLabs Example Agentic Chrome Extension for WebMCP
#
# Official developer companion extension recommended at:
#   https://developer.chrome.com/docs/ai/webmcp
#   https://github.com/GoogleChromeLabs/webmcp-extension
#
# Demonstrates agentic WebMCP tool discovery/execution honoring tool annotations
# (`readOnlyHint`, `consequentialHint`, `untrustedContentHint`) with two backends:
#   1. On-device Chrome Prompt API (`chrome://flags/#prompt-api-tool-use`) — no
#      server or API key needed.
#   2. Optional local Node.js AI SDK server (`webmcp-extension-server`) talking
#      to Gemini, OpenAI, Anthropic, or Ollama.
#
# Branded Google Chrome (137+) ignores `--load-extension`, so this derivation
# packs the built MV3 bundle into a deterministically signed CRX3 archive plus a
# local Chrome update manifest XML (`file://` `update_url`) that is force-installed
# and toolbar-pinned via Chrome managed policy in `modules/desktop/chrome-webmcp.nix`.
#
# Outputs:
#   - `$out/share/webmcp-extension/` — built unpacked MV3 bundle
#   - `$out/share/webmcp-extension.crx` — signed CRX3 archive (ID: bnkglilelklocjnaogifacfkbgcajong)
#   - `$out/share/webmcp-extension-update.xml` — Chrome ExtensionSettings update manifest
#   - `$out/bin/webmcp-extension-server` — wrapper for the optional local AI SDK server
{ lib, buildNpmPackage, fetchFromGitHub, makeWrapper, nodejs_22, openssl, python3 }:

let
  # Deterministic localhost token shared between the built extension bundle and
  # the optional `webmcp-extension-server` wrapper (can still be overridden via
  # env, and only applies when the user explicitly starts the local server).
  defaultAuthToken = "local-dev-webmcp-extension";

  # Deterministic Chrome extension ID derived from the P-256 signing key seed below.
  extensionId = "bnkglilelklocjnaogifacfkbgcajong";
in
buildNpmPackage rec {
  pname = "webmcp-extension";
  version = "1.0.0-unstable-2026-11-23";

  src = fetchFromGitHub {
    owner = "GoogleChromeLabs";
    repo = "webmcp-extension";
    rev = "f5681debc5203dc50872f6364f77ca3ad8718e24";
    hash = "sha256-VX0fQZW5sOJQfISt92veN7ijqsykBot/0YIzQL0b59Y=";
  };

  nodejs = nodejs_22;
  npmDepsHash = "sha256-zS7VSCDtoHFPBhGZsdJVnLnwRGm/kcZvYus2GxzHp6w=";

  nativeBuildInputs = [ makeWrapper openssl python3 ];

  # Provide deterministic build-time env so scripts/build.ts does not write a
  # random UUID into .env inside the build tree.
  WEBMCP_AUTH_TOKEN = defaultAuthToken;
  PORT = "3000";

  npmBuildScript = "build";

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/share/webmcp-extension" "$out/lib/webmcp-extension" "$out/bin"

    # Built MV3 extension directory
    cp -r dist/. "$out/share/webmcp-extension/"

    # Pack into a deterministically signed CRX3 archive + local update manifest XML
    # for Chrome managed policy force-installation (`ExtensionSettings` file:// update_url).
    python3 - "$out/share/webmcp-extension" "$out/share/webmcp-extension.crx" "$out/share/webmcp-extension-update.xml" "${extensionId}" <<'PY'
import hashlib, json, os, pathlib, struct, subprocess, sys, tempfile, zipfile

dist_dir = pathlib.Path(sys.argv[1])
crx_path = pathlib.Path(sys.argv[2])
xml_path = pathlib.Path(sys.argv[3])
expected_ext_id = sys.argv[4]

def pb_varint(n: int) -> bytes:
    out = bytearray()
    while True:
        b = n & 0x7F
        n >>= 7
        if n:
            out.append(b | 0x80)
        else:
            out.append(b)
            return bytes(out)

def pb_bytes(field_num: int, data: bytes) -> bytes:
    tag = (field_num << 3) | 2
    return pb_varint(tag) + pb_varint(len(data)) + data

# Deterministic NIST P-256 ECPrivateKey DER derived from fixed build seed
d = hashlib.sha256(b"nixos-config:webmcp-extension:crx3-signing-key-v1").digest()
oid_p256 = bytes.fromhex("06082a8648ce3d030107")
sec1_body = b"\x02\x01\x01" + b"\x04\x20" + d + b"\xa0" + bytes([len(oid_p256)]) + oid_p256
sec1_der = b"\x30" + bytes([len(sec1_body)]) + sec1_body

manifest = json.loads((dist_dir / "manifest.json").read_text(encoding="utf-8"))
ext_version = manifest["version"]

with tempfile.TemporaryDirectory() as td:
    td_path = pathlib.Path(td)
    key_der = td_path / "key.der"
    pub_der = td_path / "pub.der"
    zip_path = td_path / "ext.zip"
    to_sign = td_path / "to_sign.bin"
    sig_path = td_path / "sig.bin"

    key_der.write_bytes(sec1_der)
    subprocess.run(
        ["openssl", "ec", "-inform", "DER", "-in", str(key_der), "-pubout", "-outform", "DER", "-out", str(pub_der)],
        check=True,
        stderr=subprocess.DEVNULL,
    )
    spki = pub_der.read_bytes()
    crx_id_bytes = hashlib.sha256(spki).digest()[:16]
    ext_id = "".join(chr(ord("a") + int(c, 16)) for c in crx_id_bytes.hex())
    assert ext_id == expected_ext_id, f"Extension ID mismatch: {ext_id} != {expected_ext_id}"

    # Deterministic ZIP archive of dist/
    with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for path in sorted(dist_dir.rglob("*")):
            if path.is_file():
                rel = path.relative_to(dist_dir).as_posix()
                zi = zipfile.ZipInfo(rel, date_time=(1980, 1, 1, 0, 0, 0))
                zi.compress_type = zipfile.ZIP_DEFLATED
                zf.writestr(zi, path.read_bytes())

    zip_bytes = zip_path.read_bytes()

    # CRX3 SignedData { crx_id = 1 }
    signed_header_data = pb_bytes(1, crx_id_bytes)
    payload = b"CRX3 SignedData\x00" + struct.pack("<I", len(signed_header_data)) + signed_header_data + zip_bytes
    to_sign.write_bytes(payload)

    subprocess.run(
        ["openssl", "dgst", "-sha256", "-sign", str(key_der), "-keyform", "DER", "-out", str(sig_path), str(to_sign)],
        check=True,
    )
    subprocess.run(
        ["openssl", "dgst", "-sha256", "-verify", str(pub_der), "-keyform", "DER", "-signature", str(sig_path), str(to_sign)],
        check=True,
    )
    signature = sig_path.read_bytes()

    # CrxFileHeader { sha256_with_ecdsa = 3 { public_key = 1, signature = 2 }, signed_header_data = 10000 }
    proof = pb_bytes(1, spki) + pb_bytes(2, signature)
    header = pb_bytes(3, proof) + pb_bytes(10000, signed_header_data)

    crx_bytes = b"Cr24" + struct.pack("<II", 3, len(header)) + header + zip_bytes
    crx_path.write_bytes(crx_bytes)

xml_path.write_text(
    "<?xml version='1.0' encoding='UTF-8'?>\n"
    "<gupdate xmlns='http://www.google.com/update2/response' protocol='2.0'>\n"
    f"  <app appid='{expected_ext_id}'>\n"
    f"    <updatecheck codebase='file://{crx_path}' version='{ext_version}' />\n"
    "  </app>\n"
    "</gupdate>\n",
    encoding="utf-8",
)
PY

    # Optional companion Node.js server (uses Node 22 native TypeScript stripping)
    cp -r server shared package.json .env.example node_modules "$out/lib/webmcp-extension/"

    # Wrap server so it loads optional user overrides from ~/.config/webmcp-extension/.env
    # before invoking Node 22 with matching localhost auth token defaults.
    cat > "$out/bin/webmcp-extension-server" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
USER_ENV="''${XDG_CONFIG_HOME:-$HOME/.config}/webmcp-extension/.env"
if [ -f "$USER_ENV" ]; then
  set -a
  # shellcheck disable=SC1090
  source "$USER_ENV"
  set +a
fi
export WEBMCP_AUTH_TOKEN="''${WEBMCP_AUTH_TOKEN:-${defaultAuthToken}}"
export HOST="''${HOST:-127.0.0.1}"
export PORT="''${PORT:-3000}"
exec ${nodejs_22}/bin/node "@OUT@/lib/webmcp-extension/server/server.ts" "$@"
EOF
    substituteInPlace "$out/bin/webmcp-extension-server" \
      --replace-fail '@OUT@' "$out"
    chmod +x "$out/bin/webmcp-extension-server"

    runHook postInstall
  '';

  passthru = {
    inherit extensionId;
  };

  meta = {
    description = "GoogleChromeLabs Example Agentic Chrome Extension for testing WebMCP tools";
    homepage = "https://github.com/GoogleChromeLabs/webmcp-extension";
    license = lib.licenses.asl20;
    platforms = lib.platforms.linux;
    mainProgram = "webmcp-extension-server";
  };
}
