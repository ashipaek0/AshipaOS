#!/usr/bin/env bash
# Layer 5 STATIC: bundle tooling, committed lock and launcher stay consistent.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
LAYER="$ROOT/layers/layer5-application"
SCRIPT="$LAYER/scripts/build-application.sh"
TOOL="$LAYER/scripts/jellyfin-bundle.py"
LAUNCHER="$LAYER/files/usr/libexec/ashipaos-jellyfin-mpv-shim"
LOCK="$LAYER/config/dependencies.lock.json"
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

[[ -x "$SCRIPT" && -x "$TOOL" && -x "$LAUNCHER" ]] || fail "layer 5 scripts must be executable"
bash -n "$SCRIPT" "$LAUNCHER"
python3 -B -c 'import sys; compile(open(sys.argv[1]).read(), sys.argv[1], "exec")' "$TOOL"
python3 -B "$LAYER/tests/test-appliance.py"
python3 -B "$LAYER/tests/test-bundle-patches.py"

# The committed lock must pass the same validation CI applies before download.
python3 -B - "$TOOL" "$LOCK" <<'PY'
import importlib.util, pathlib, sys
spec = importlib.util.spec_from_file_location("jellyfin_bundle", sys.argv[1])
tool = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tool)
lock = tool.load_lock(pathlib.Path(sys.argv[2]))
for item in lock["artifacts"]:
    bad = dict(item, filename=item["filename"].replace("aarch64", "x86_64").replace("py3-none-any", "cp313-cp313-win_amd64"))
    bad["url"] = item["url"].rsplit("/", 1)[0] + "/" + bad["filename"]
    try:
        tool.check_artifact(bad)
    except ValueError:
        continue
    raise SystemExit(f"foreign-platform wheel accepted: {bad['filename']}")
# The application source pin must agree with the CoreELEC-track pin record.
import json
shim = json.load(open(pathlib.Path(sys.argv[2]).parents[3] / "build/coreelec/pin.json"))["jellyfin_spike"]["jellyfin_mpv_shim"]
if (shim["commit"], shim["archive"]["url"], shim["archive"]["sha256"]) != (tool.SOURCE_COMMIT, tool.SOURCE_URL, tool.SOURCE_SHA256):
    raise SystemExit("jellyfin-mpv-shim pin differs between pin.json and jellyfin-bundle.py")
PY

# build-application.sh writes exactly the manifest fields the launcher accepts.
for field in schema name version executable sha256 python_tag abi_tag platform_tag dependency_status; do
    grep -q "\"$field\"" "$SCRIPT" || fail "build-application.sh does not write manifest field $field"
    grep -q "\"$field\"" "$LAUNCHER" || fail "launcher does not validate manifest field $field"
done
grep -q 'dependency_status.*RESOLVED' "$LAUNCHER" || fail "launcher requires a RESOLVED bundle"
! grep -q 'python3-mpv' "$SCRIPT" "$LAUNCHER" || fail "Debian python3-mpv must not be used"
# The on-screen keyboard is launched in the background (a second Wayland
# client inside cage), never exec'd in place of the app it is meant to sit
# alongside, and only when actually installed.
grep -q 'command -v wvkbd-mobintl' "$LAUNCHER" || fail "launcher does not guard the on-screen keyboard on its own presence"
grep -q 'wvkbd-mobintl.*&$' "$LAUNCHER" || fail "the on-screen keyboard must be backgrounded, not exec'd"
grep -Fqx 'exec python3 "$DEFAULTS/configure.py" "$CONFIG" "$BUNDLE/bin/$EXPECTED_NAME" "$@"' "$LAUNCHER" ||
    fail "the launcher must still end by exec'ing the app itself"
! grep -Eq 'pip install|urllib|curl|wget' "$SCRIPT" || fail "bundle installation must not access the network"
# Boot-to-app contract: the image boots straight into the shim.
UNIT="$LAYER/files/etc/systemd/system/ashipaos-jellyfin-mpv-shim.service"
DEFAULTS="$LAYER/files/usr/share/ashipaos/jellyfin-mpv-shim"
python3 -B - "$UNIT" "$DEFAULTS" "$LAUNCHER" <<'PY' || fail "Jellyfin MPV Shim boot service contract"
import configparser, json, pathlib, re, sys
unit_path, defaults, launcher = sys.argv[1], pathlib.Path(sys.argv[2]), pathlib.Path(sys.argv[3]).read_text()
unit = configparser.ConfigParser(strict=False, interpolation=None)
unit.optionxform = str
unit.read(unit_path)
svc = unit["Service"]
assert svc["User"] == "ashipa"
# The app runs inside cage (Wayland kiosk) so libinput delivers keyboard,
# mouse and remote input; mpv's DRM output alone cannot.
assert svc["ExecStart"] == "/usr/bin/cage -d -s -- /usr/libexec/ashipaos-jellyfin-mpv-shim", svc["ExecStart"]
after = " ".join(l.split("=", 1)[1] for l in open(unit_path) if l.startswith("After="))
assert "seatd.service" in unit["Unit"]["Wants"] and "seatd.service" in after.split()
assert unit["Install"]["WantedBy"] == "multi-user.target"
assert "StandardInput" not in svc, "input comes from libinput via cage, not the console"
assert "getty@tty1.service" in unit["Unit"]["Conflicts"]
assert int(unit["Unit"]["StartLimitBurst"]) > 0 and svc["Restart"] == "always"
assert {"video", "render", "audio", "input"} <= set(svc["SupplementaryGroups"].split())
env = dict(l.strip().split("=", 2)[1:] for l in open(unit_path) if l.startswith("Environment="))
assert env["LIBSEAT_BACKEND"] == "seatd" and env["WLR_LIBINPUT_NO_DEVICES"] == "1"
config_dir = env["XDG_CONFIG_HOME"] + "/jellyfin-mpv-shim"
assert f'CONFIG="${{ASHIPAOS_CONFIG:-{config_dir}}}"' in launcher, "unit and launcher disagree on the config dir"
assert svc["ReadWritePaths"].split() == [config_dir], "the single-bundle launcher has no other writable state to grant"
conf = json.loads((defaults / "conf.json").read_text())
assert conf["enable_gui"] and conf["browser_fullscreen"] and conf["fullscreen"] and not conf["mpv_idle_quit"]
assert conf["check_updates"] is False and conf["notify_updates"] is False, "an appliance must not poll GitHub"
assert conf["kb_menu"] == "MENU", "the remote's MENU key must open the OSD/HUD menu, or its arrows can never reach it"
mpv = dict(l.split("=", 1) for l in (defaults / "mpv.conf").read_text().split("\n") if l and not l.startswith("#"))
assert mpv["vo"] == "gpu" and mpv["gpu-context"] == "wayland"
assert mpv["audio-spdif"] == "", "passthrough requires explicit receiver configuration"
assert 0 < int(mpv["input-ar-rate"]) <= 10
assert not {"idle", "force-window", "fullscreen"} & set(mpv), "mpv.conf must not override shim-managed options"
PY
grep -q 'multi-user.target.wants/$SERVICE' "$SCRIPT" || fail "build-application.sh must enable the shim service"
grep -q 'ln -sfn /dev/null "$ROOTFS/etc/systemd/system/getty@tty1.service"' "$SCRIPT" || fail "tty1 getty must be masked"
grep -qx 'ExecStart=/usr/bin/env seatd -g video' "$LAYER/files/etc/systemd/system/seatd.service.d/ashipaos.conf" || fail "seatd must serve group video"
printf 'layer5-application-static: PASS\n'
