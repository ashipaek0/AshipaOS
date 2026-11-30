#!/usr/bin/env bash
# E2E: ashipaos-update's real pipeline -- a real local HTTP server, a real
# throwaway GPG keypair and real `gpg --verify`, and a real target file
# standing in for the passive partition (the script writes to it with a
# plain `open(..., "r+b")`, exactly as it would a block device, so no loop
# device or root is needed to prove the write path for real).
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$ROOT/rootfs-overlay/usr/libexec/ashipaos-update"
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

for cmd in gpg python3; do
    command -v "$cmd" >/dev/null || { echo "SKIP: $cmd is required for the ashipaos-update E2E" >&2; exit 0; }
done

TMP="$(mktemp -d)"
SERVER_PID=""
cleanup() {
    # Not `wait`: this sandbox's job control does not reliably let this
    # shell reap a backgrounded child, so `wait` here can hang forever.
    [[ -n "$SERVER_PID" ]] && kill -9 "$SERVER_PID" 2>/dev/null
    gpgconf --homedir "$TMP/gnupg" --kill all >/dev/null 2>&1 || true
    gpgconf --homedir "$TMP/wrong-gnupg" --kill all >/dev/null 2>&1 || true
    rm -rf "$TMP"
}
trap cleanup EXIT

GNUPGHOME="$TMP/gnupg"
mkdir -p "$GNUPGHOME"; chmod 700 "$GNUPGHOME"
export GNUPGHOME
gpg --batch --quiet --passphrase '' --quick-gen-key 'AshipaOS Release (test) <release@invalid>' ed25519 sign 1d 2>/dev/null
gpg --batch --armor --export 'AshipaOS Release' >"$TMP/release-public-key.asc"

# A second, unrelated key: signing with this must NOT verify against the
# release public key above.
WRONG_HOME="$TMP/wrong-gnupg"
mkdir -p "$WRONG_HOME"; chmod 700 "$WRONG_HOME"
GNUPGHOME="$WRONG_HOME" gpg --batch --quiet --passphrase '' --quick-gen-key 'Someone Else <else@invalid>' ed25519 sign 1d 2>/dev/null

# A real self-signed HTTPS server: the installer refuses plain HTTP outright
# (see ashipaos-update's download()), so exercising the real download path
# needs real TLS, trusted only for this one test run via ASHIPAOS_UPDATE_CAFILE.
CA_FILE="$TMP/ca.pem"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 1 \
    -subj '/CN=127.0.0.1' -addext 'subjectAltName=IP:127.0.0.1' \
    -keyout "$TMP/server.key" -out "$CA_FILE" >/dev/null 2>&1
export ASHIPAOS_UPDATE_CAFILE="$CA_FILE"
PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')
SERVE_DIR="$TMP/serve"
mkdir -p "$SERVE_DIR"
cat >"$TMP/https_server.py" <<PY
import functools, http.server, os, ssl
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain("$CA_FILE", "$TMP/server.key")
handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory="$SERVE_DIR")
server = http.server.ThreadingHTTPServer(("127.0.0.1", $PORT), handler)
server.socket = context.wrap_socket(server.socket, server_side=True)
server.serve_forever()
PY
# No subshell here: "(... ) &" backgrounds a wrapper whose PID this shell
# cannot reliably `wait` on later, leaving cleanup to hang on a lingering
# server. A plain backgrounded command keeps $! a direct, waitable child.
python3 "$TMP/https_server.py" >/dev/null 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 50); do python3 -c "
import socket, ssl
ctx = ssl.create_default_context(cafile='$CA_FILE')
with ctx.wrap_socket(socket.create_connection(('127.0.0.1', $PORT), 0.2), server_hostname='127.0.0.1'):
    pass
" 2>/dev/null && break; sleep 0.1; done

# Build a package: rootfs.ext4 sized to exactly match the fake "partition"
# below, a minimally-valid kernel.img (ARM64 magic at offset 56) and dtb.dtb
# (FDT magic), and an initrd.img of arbitrary bytes.
PARTITION_SIZE=65536
build_package() {
    local staging="$1" out="$2" tamper="${3:-}"
    rm -rf "$staging"; mkdir -p "$staging"
    head -c "$PARTITION_SIZE" /dev/urandom >"$staging/rootfs.ext4"
    python3 -c "
import sys
data = bytearray(4096)
data[56:60] = b'ARM\x64'
open(sys.argv[1], 'wb').write(bytes(data))
" "$staging/kernel.img"
    printf '\xd0\x0d\xfe\xed' >"$staging/dtb.dtb"
    head -c 4096 /dev/urandom >>"$staging/dtb.dtb"
    head -c 1024 /dev/urandom >"$staging/initrd.img"
    python3 - "$staging" "$tamper" <<'PY'
import hashlib, json, sys
from pathlib import Path
staging, tamper = Path(sys.argv[1]), sys.argv[2]
def digest(p): return hashlib.sha256(p.read_bytes()).hexdigest()
members = ("rootfs.ext4", "kernel.img", "initrd.img", "dtb.dtb")
manifest = {"format": "ashipaos-a95x-ota-v1", "target": "a95x-f3-air", "version": "20261201",
            "source_commit": "deadbeef", "rootfs_archive_sha256": "0" * 64,
            "files": {name: digest(staging / name) for name in members}}
if tamper == "bad-hash":
    manifest["files"]["kernel.img"] = "0" * 64
if tamper == "wrong-format":
    manifest["format"] = "something-else"
(staging / "manifest.json").write_text(json.dumps(manifest))
PY
    tar -C "$staging" --numeric-owner -cf "$out" manifest.json rootfs.ext4 kernel.img initrd.img dtb.dtb
}

sign_package() {
    local pkg="$1" home="${2:-$GNUPGHOME}" local_user="${3:-AshipaOS Release}"
    GNUPGHOME="$home" gpg --batch --yes --armor --local-user "$local_user" \
        --detach-sign --output "$pkg.asc" "$pkg"
}

# A scratch "boot partition" directory (active-root.txt, manifest.json,
# update.txt) and a scratch "passive partition" file, re-created per case.
setup_fixture() {
    local case="$1"
    FIXTURE="$TMP/$case"
    rm -rf "$FIXTURE"; mkdir -p "$FIXTURE/boot" "$FIXTURE/storage"
    printf 'active_root=a\npending=0\nboot_tries=0\n' >"$FIXTURE/boot/active-root.txt"
    printf '{"rootfs": {"dtb": "/usr/lib/linux-image-6.1/amlogic/meson-sm1-a95xf3-air.dtb"}}\n' \
        >"$FIXTURE/boot/manifest.json"
    truncate -s "$PARTITION_SIZE" "$FIXTURE/passive.img"
}

run_update() {
    env ASHIPAOS_UPDATE_BOOT_MOUNT="$FIXTURE/boot" \
        ASHIPAOS_UPDATE_STATE_DIR="$FIXTURE/storage/.ashipaos-update" \
        ASHIPAOS_UPDATE_STAGING_DIR="$FIXTURE/storage" \
        ASHIPAOS_UPDATE_PUBLIC_KEY="${ASHIPAOS_UPDATE_PUBLIC_KEY-$TMP/release-public-key.asc}" \
        ASHIPAOS_UPDATE_PASSIVE_DEVICE="$FIXTURE/passive.img" \
        python3 "$SCRIPT"
}

write_trigger() {
    local url="$1" allow_unsigned="${2:-0}"
    printf 'URL=%s\nALLOW_UNSIGNED=%s\n' "$url" "$allow_unsigned" >"$FIXTURE/boot/update.txt"
}

# 1. Full success path: real download, real signature verification, real
#    manifest hash verification, write to the passive "partition" file,
#    boot files installed, active-root.txt flips to pending on slot b.
setup_fixture happy
build_package "$TMP/stage-happy" "$SERVE_DIR/happy.pkg"
sign_package "$SERVE_DIR/happy.pkg"
write_trigger "https://127.0.0.1:$PORT/happy.pkg"
run_update >"$FIXTURE/out.log" 2>&1 || { cat "$FIXTURE/out.log" >&2; fail "happy path did not succeed"; }
cmp -s "$TMP/stage-happy/rootfs.ext4" "$FIXTURE/passive.img" || fail "passive partition does not contain the new rootfs"
cmp -s "$TMP/stage-happy/kernel.img" "$FIXTURE/boot/Image-b" || fail "Image-b was not installed"
cmp -s "$TMP/stage-happy/initrd.img" "$FIXTURE/boot/initrd.img-b" || fail "initrd.img-b was not installed"
cmp -s "$TMP/stage-happy/dtb.dtb" "$FIXTURE/boot/meson-sm1-a95xf3-air-b.dtb" || fail "dtb was not installed under the local dtb_base"
[[ "$(cat "$FIXTURE/boot/active-root.txt")" == $'active_root=b\npending=1\nboot_tries=0' ]] ||
    fail "active-root.txt was not flipped to pending slot b: $(cat "$FIXTURE/boot/active-root.txt")"
[[ -f "$FIXTURE/boot/update.txt.done" && ! -f "$FIXTURE/boot/update.txt" ]] || fail "trigger was not consumed as done"
[[ ! -d "$FIXTURE/storage/.ashipaos-update" ]] || fail "attempt state was not cleaned up on success"

# 2. Bad signature (signed by an unrelated key): rejected, nothing written,
#    nothing in active-root.txt changes, trigger consumed as failed.
setup_fixture bad-sig
build_package "$TMP/stage-bad-sig" "$SERVE_DIR/bad-sig.pkg"
sign_package "$SERVE_DIR/bad-sig.pkg" "$WRONG_HOME" "Someone Else"
write_trigger "https://127.0.0.1:$PORT/bad-sig.pkg"
if run_update >"$FIXTURE/out.log" 2>&1; then fail "a package signed by the wrong key was accepted"; fi
grep -q 'signature verification failed' "$FIXTURE/out.log" || fail "signature failure was not reported"
[[ "$(cat "$FIXTURE/boot/active-root.txt")" == $'active_root=a\npending=0\nboot_tries=0' ]] ||
    fail "active-root.txt changed despite a signature failure"
[[ -f "$FIXTURE/boot/update.txt.failed" ]] || fail "trigger was not consumed as failed after a signature failure"

# 3. Internally tampered package (manifest hash does not match the member
#    it describes, inside an otherwise validly-signed package): the outer
#    signature alone must not be trusted -- rejected on the hash check.
setup_fixture bad-hash
build_package "$TMP/stage-bad-hash" "$SERVE_DIR/bad-hash.pkg" bad-hash
sign_package "$SERVE_DIR/bad-hash.pkg"
write_trigger "https://127.0.0.1:$PORT/bad-hash.pkg"
if run_update >"$FIXTURE/out.log" 2>&1; then fail "a package with a tampered manifest hash was accepted"; fi
grep -q 'hash mismatch' "$FIXTURE/out.log" || fail "the hash-mismatch failure was not reported"
[[ "$(cat "$FIXTURE/boot/active-root.txt")" == $'active_root=a\npending=0\nboot_tries=0' ]] ||
    fail "active-root.txt changed despite a hash mismatch"

# 4. Oversized rootfs.ext4 (bigger than the passive partition): rejected
#    before any write is attempted.
setup_fixture oversized
truncate -s $((PARTITION_SIZE / 2)) "$FIXTURE/passive.img"
build_package "$TMP/stage-oversized" "$SERVE_DIR/oversized.pkg"
sign_package "$SERVE_DIR/oversized.pkg"
write_trigger "https://127.0.0.1:$PORT/oversized.pkg"
if run_update >"$FIXTURE/out.log" 2>&1; then fail "an oversized rootfs.ext4 was accepted"; fi
grep -q 'larger than the passive partition' "$FIXTURE/out.log" || fail "the oversize failure was not reported"

# 5. No release public key and ALLOW_UNSIGNED=0 (the default): fails closed
#    even though a perfectly valid signature exists.
setup_fixture no-key
build_package "$TMP/stage-no-key" "$SERVE_DIR/no-key.pkg"
sign_package "$SERVE_DIR/no-key.pkg"
write_trigger "https://127.0.0.1:$PORT/no-key.pkg"
if ASHIPAOS_UPDATE_PUBLIC_KEY="$TMP/does-not-exist.asc" run_update >"$FIXTURE/out.log" 2>&1; then
    fail "an update was accepted with no release public key installed and ALLOW_UNSIGNED=0"
fi
grep -q 'no release public key installed' "$FIXTURE/out.log" || fail "the missing-key failure was not reported"

# 6. No release public key but ALLOW_UNSIGNED=1: the explicit development
#    escape hatch installs it anyway, with a loud warning.
setup_fixture allow-unsigned
build_package "$TMP/stage-allow-unsigned" "$SERVE_DIR/allow-unsigned.pkg"
sign_package "$SERVE_DIR/allow-unsigned.pkg" "$WRONG_HOME" "Someone Else"  # even a "wrong" signature is skipped
write_trigger "https://127.0.0.1:$PORT/allow-unsigned.pkg" 1
if ! ASHIPAOS_UPDATE_PUBLIC_KEY="$TMP/does-not-exist.asc" run_update >"$FIXTURE/out.log" 2>&1; then
    cat "$FIXTURE/out.log" >&2; fail "ALLOW_UNSIGNED=1 did not install without a release key"
fi
grep -q 'WARNING.*ALLOW_UNSIGNED=1' "$FIXTURE/out.log" || fail "the development escape hatch was not logged"
[[ -f "$FIXTURE/boot/update.txt.done" ]] || fail "trigger was not consumed as done under ALLOW_UNSIGNED=1"

# 7. A blank URL (the shipped template's default): a silent, successful no-op.
setup_fixture blank
write_trigger ""
run_update >"$FIXTURE/out.log" 2>&1 || fail "a blank URL must be a harmless no-op, not a failure"
[[ -s "$FIXTURE/out.log" ]] && fail "a blank URL must produce no output"
[[ -f "$FIXTURE/boot/update.txt" ]] || fail "a blank URL's update.txt must not be consumed"

# 8. A download failure (nothing listening on this port) is retried, not
#    given up on immediately, and the trigger is left in place to retry.
setup_fixture retry
write_trigger "https://127.0.0.1:1/missing.pkg"  # port 1: connection refused
run_update >"$FIXTURE/out.log" 2>&1 || fail "a single transient download failure must not be fatal yet"
grep -q 'attempt 1/3' "$FIXTURE/out.log" || fail "the first retry attempt was not logged"
[[ -f "$FIXTURE/boot/update.txt" ]] || fail "update.txt must stay in place to retry a transient failure"
run_update >>"$FIXTURE/out.log" 2>&1 || fail "the second attempt must still not be fatal"
if run_update >"$FIXTURE/out3.log" 2>&1; then fail "the third attempt should give up"; fi
grep -q 'giving up after 3 attempts' "$FIXTURE/out3.log" || fail "giving up after 3 attempts was not reported"
[[ -f "$FIXTURE/boot/update.txt.failed" ]] || fail "trigger was not consumed as failed after giving up"

printf '%s\n' 'PASS: ashipaos-update E2E'
