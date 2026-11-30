# AshipaOS A95X F3 Air

Appliance image for the Amlogic S905X3 A95X F3 Air that boots straight into
Jellyfin MPV Shim, fullscreen on HDMI (`ashipaos-jellyfin-mpv-shim.service`,
inside the `cage` kiosk compositor so a keyboard, mouse or 2.4 GHz remote works).

Target: `a95x-f3-air` · Architecture: `arm64` · Media: removable SD only.

Full builds run in GitHub Actions only. Never overwrite eMMC's data
partitions. Use a 3.3 V TTL UART only: never connect UART VCC/5 V, never use
RS-232 levels.

**Hold the recovery/update button once, on the very first boot.** A fresh
unit boots stock Android on a plain power-on; only the recovery button makes
the vendor U-Boot check the SD card at all — same as a fresh CoreELEC card
on this exact box. That first boot persists automatic SD boot (one guarded
write to the vendor U-Boot's own saved environment, matching CoreELEC's own
approach; see `contracts/boot-bundle.md`), so every boot after that is a
plain power-on, no button. The remote's power key can turn a running
appliance off but cannot turn the box back on — that part really is the
box's own hardware (PMIC/bootloader), not something this image controls.

## Pipeline (`.github/workflows/build-images.yml`)

| Step | Script | Output |
|---|---|---|
| Static gates | `tests/static/run-static.sh` | pass/fail for every contract test |
| Layer 1 rootfs | `layers/layer1-rootfs/scripts/build-rootfs.sh` | Debian trixie arm64 rootfs (pinned snapshot) with kernel, initramfs, mainline DTB, Python 3.13, libmpv 0.40, Mesa, Wi-Fi |
| Layer 5 resolve | `layers/layer5-application/scripts/jellyfin-bundle.py resolve` | hash-verified wheels from the committed lock, import-probed on the target under qemu |
| Layer 5 install | `layers/layer5-application/scripts/build-application.sh` | Jellyfin MPV Shim bundle, launcher, and the boot service in the rootfs |
| U-Boot | `layers/layer2-image/scripts/build-u-boot.sh` | pinned mainline U-Boot (`u-boot.ext`), chain-loaded by the vendor U-Boot |
| Layer 2 image | `layers/layer2-image/scripts/build-image.sh` | 4 GiB DOS/MBR image: FAT16 boot + ext4 root |
| Image gate | `layers/layer2-image/tests/image-content-tests.sh` | read-only inspection of the built image |
| Layer 10 release | `layers/layer10-release/scripts/build-10-release.sh` | `.img.gz` and `SHA256SUMS-a95x-f3-air` |
| SBOM, signing | `scripts/ci-generate-sbom.sh`, `scripts/ci-sign-artefacts.sh` | CycloneDX SBOM, detached `.asc` signatures |

Tags `v*.*.*` build, sign and publish a release. `workflow_dispatch` builds on
demand; `allow_unsigned` permits placeholder signatures for development runs.
`pr.yml` runs the static gates on pull requests. `coreelec-ce2a.yml`
(manual) builds and inspects the pinned stock CoreELEC image as evidence.

See `ashipaos-build-guide.md` and `contracts/`.

## TV interface and playback recovery

Automatic interface scale now fits a TV-sized logical canvas: 1x at 720p,
1.5x at 1080p and 3x at 4K. An explicit **Interface Scale** setting takes
precedence. Restart the app after changing HDMI resolution. Remote key repeat
defaults are slower to reduce accidental navigation overshoot.

If the UI is still too small, edit `playback.txt` on the SD card's `A95XBOOT`
partition and reboot. For example:

```ini
UI_SCALE=2
VIDEO_DECODE=software
```

`UI_SCALE` accepts `auto` or 0.5–4. `VIDEO_DECODE=software` disables hardware
decoding for diagnosis of black/frozen playback; `auto` retains `mpv.conf`'s
decoder choice. These overrides do not rewrite the player's settings. On older
cards, create the file after installing an image with this launcher.

Test a modest 720p H.264/AAC file first. If software decoding works but `auto`
freezes, the hardware decode path needs investigation. Software decoding cannot
be assumed to handle 4K/HEVC/AV1 on the S905X3; use Jellyfin transcoding or the
player's transcode retry. If both modes fail, retain the boot report and check
the server's playback logs before changing decoders again. Hardware playback
and HDMI output still require validation on the actual box.

Audio defaults to decoded PCM. Enable passthrough only with a tested AVR and
an appropriate ALSA device. On upgrades, the exact previously shipped stock
`mpv.conf` is backed up as `mpv.conf.pre-tv-fix` and migrated. Customized files
and `conf.json` are preserved; for those, remove unconditional `audio-spdif`
manually if the connected TV does not support it. Credentials are not touched.

## Physical remote

`conf.json`'s `kb_menu` is bound to `"MENU"`, matching the remote's physical
Menu button (`rootfs-overlay/etc/rc_keymaps/a95x-f3-air.toml`, Linux
`KEY_MENU`). Without this, nothing can ever open Jellyfin MPV Shim's OSD/HUD
menu from the remote, so the D-pad's arrow keys stay mpv's own built-in seek
keys forever, scrubbing the video instead of navigating a menu that can never
appear — press Menu first, then the D-pad navigates it. The remote's Back
button is remapped to `KEY_ESC` (closes the menu, or leaves fullscreen when
nothing is open); the IR remote's power key can turn the box off but, like
every power-on path on this box, cannot turn it back on (unrelated to any of
this, see "Pins" in `ashipaos-build-guide.md`). On upgrades, the exact
previously shipped stock `conf.json` is backed up as
`conf.json.pre-menu-key-fix` and migrated; customized files are preserved.

## Wi-Fi

Before the first boot (or any time later), open the SD card's `A95XBOOT`
partition on a PC and fill in `wifi.txt`:

```
SSID=MyNetwork
PASSWORD=my-wifi-password
```

On boot the password is converted to the WPA key hash, stored only on the box
(`/var/lib/iwd`, root-only), and removed from `wifi.txt`. The box also boots
and starts the app without any network.

## OS updates

The box never checks for updates on its own. To install one, open `A95XBOOT`
on a PC and fill in `update.txt`:

```
URL=https://github.com/<owner>/<repo>/releases/download/<tag>/ashipaos-a95x-f3-air-<date>.pkg
```

then reboot. Its detached signature is fetched automatically from the same
URL with `.asc` appended. On the next boot, `ashipaos-update.service`
downloads it, verifies the signature against the release key built into the
image, verifies every file inside against the package's manifest, writes it
to the *inactive* root slot, and reboots into it — the currently running
slot is never touched. If the new slot does not come up healthy within a
few reboots, the box automatically reverts to the slot you started from (see
`contracts/os-ota.md`); nothing here can brick the box. `update.txt` is
renamed to `update.txt.done` or `update.txt.failed` with a result noted
inside it once the attempt finishes; a transient network problem is retried
automatically for a few boots before giving up. `ALLOW_UNSIGNED=1` skips
signature verification entirely — development only, never for a box anyone
relies on.

## Diagnosing a boot without a UART

After a boot attempt, put the SD card in a PC and open its `A95XBOOT` partition:

| File | Written by | Means |
|---|---|---|
| `ashipaos-stage1-vendor.txt` | box's vendor U-Boot | the SD entry script ran (which one, and the saved boot command) |
| `ashipaos-stage2-u-boot.txt` | AshipaOS mainline U-Boot | the chain-load worked; kernel arguments and load addresses |
| `ashipaos-stage2-u-boot-failed.txt` | AshipaOS mainline U-Boot | `booti` refused the kernel |
| `ashipaos-stage3-linux.txt` | Linux, 60 s after boot | failed units, Jellyfin MPV Shim status, kernel log |

Delete them before the next attempt so stale logs are not mistaken for new
ones. Mainline U-Boot also prints its console on HDMI.
