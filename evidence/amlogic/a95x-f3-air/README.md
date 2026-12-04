# A95X F3 Air hardware evidence

Evidence supplied by the owner of the exact unit (MANUAL, 2026-09-24).

| Fact | Value | Evidence |
|---|---|---|
| Stock firmware on eMMC | slimBOXtv ATV 9.20, build `A95X_F3_AIR_M-9.0.0-202006121521`, Android 9 | owner report (Settings) |
| RAM | 4 GB | owner report; `sm1_s905x3_4g.dtb` usable memory `0x100000..0xf0900000` |
| Ethernet | 100 Mbit, SoC internal PHY | owner report; `internal_phy = <1>` in `device-tree/sm1_s905x3_4g.dtb` |
| CoreELEC DTB that boots this unit | `device-tree/sm1_s905x3_4g.dtb`, SHA-256 `3c51d8a67b447f3f2afdcdb7ad5993f40a2e5d57cda905b43459d8b6660c48fc` | owner boots CoreELEC from SD with it as `dtb.img` |
| SD boot of CoreELEC | works | owner report; CoreELEC's `aml_autoscript` has therefore rewritten the saved U-Boot boot command (it runs `saveenv`), so the box now runs `cfgload` from SD at every power-on |
| UART | not available | owner report |

The matching mainline device tree is `amlogic/meson-sm1-a95xf3-air.dtb`
(internal RMII PHY), not the `-gbit` variant.

## First AshipaOS boot (2026-09-24, image from commit 9e53383)

Logs in `boot-2026-09-24/`, copied from the SD card by the owner.

- `ashipaos-stage2-u-boot.txt`: the vendor U-Boot chain-loaded the AshipaOS
  mainline U-Boot (`U-Boot 2024.07-g3f772959 ... ashipaos-a95x-f3-air`), which
  found the card on `mmc 0` and loaded the kernel. No stage-1 log was supplied.
- `ashipaos-stage3-linux.txt`: Debian `6.1.0-52-arm64` booted with
  `meson-sm1-a95xf3-air.dtb` (model "Shenzhen CYX Industrial Co., Ltd
  A95XF3-AIR"); meson-drm, panfrost (Mali-G31), HDMI framebuffer console,
  meson-ir, audio cards and a USB 2.4 GHz keyboard/mouse came up; the internal
  PHY bound. `end0` had no link, the clock was not set (no network, no RTC),
  and `ashipaos-jellyfin-mpv-shim.service` exited with an error about 5 s after
  each start (reason not captured by that report version).

## Second boot (2026-09-24, image from commit 085da41)

Logs in `boot-2026-09-24b/`. The chain-load and kernel boot repeated. Owner
report: boot text on HDMI, then a blinking cursor; no `ashipaos-stage1-vendor.txt`
(the vendor U-Boot cannot write FAT; stage 2 proves the chain-load); no
Ethernet cable; Wi-Fi is required.

The shim's journal shows the root cause of its restart loop:
`AttributeError: ('mpv option does not exist', ..., b'auto-window-resize', b'no')`.
Jellyfin MPV Shim 3.0.0 sets mpv 0.37+/0.38+ options unconditionally; Debian
bookworm ships libmpv 0.35.1. The image moves to Debian trixie (libmpv 0.40).
The vendor DTB's `wifi` node (`dhd_static_buf`, Broadcom DHD) and the SDIO card
on `mmc2` indicate a Broadcom Wi-Fi module; its exact chip ID is PROVISIONAL.

## Third boot (2026-09-25, image from commit c12b050, Debian trixie)

Logs in `boot-2026-09-25/`. Owner report: the box booted into the Jellyfin MPV
Shim login screen; neither the remote nor a USB mouse could focus or type in
the entry boxes; the remote's power key turned the box off; Wi-Fi status
unknown.

- The shim ran (kernel `6.12.107+deb13-arm64`, libmpv 0.40) with mpv's DRM
  output. That output has no mouse support and libmpv ignores console input,
  so no input reached the app. The "remote" is the XING WEI 2.4G USB dongle
  (HID keyboard, mouse, consumer/system control); its power key works because
  systemd handles KEY_POWER. The app now runs inside the cage kiosk compositor.
- Wi-Fi is a Realtek RTL8822CS: SDIO `vendor=0x024c device=0xc822`, driver
  `rtw_8822cs` bound, firmware `rtw88/rtw8822c_fw.bin` missing (the image
  carried Broadcom firmware). `wifi.txt` was imported (network `NXNEW`).
- The GitHub source archive lacks the default shader pack; the app is now
  installed from PyPI's wheel, whose Python files are checked byte-for-byte
  against the pinned source commit.

## Fourth and fifth boots (2026-12-01, image from commit a9ea158)

Logs in `boot-2026-12-01/` (`ashipaos-stage3-linux.txt`: first boot;
`ashipaos-stage3-linux-h264.txt`: a later boot, during an H.264 hardware
playback test). Owner report: booted only after several tries; clipboard
unavailable; no on-screen keyboard (worked around with a USB keyboard,
confirmed in `ashipaos-stage3-linux-h264.txt`'s kernel log); software
decode of a 4K 10-bit HEVC file was very choppy; hardware decode of the
same file was a black screen; a USB HDD was not detected; audio was silent
on this file (6-channel EAC3).

- Hardware video decode root cause, confirmed in both reports:
  `meson-vdec ff620000.video-decoder: firmware: failed to load
  meson/vdec/g12a_h264.bin (-2)`, looping continuously alongside
  `h264_v4l2m2m: output POLLERR` for the whole captured window (H.264 test);
  the HEVC attempt failed earlier, at `hevc_v4l2m2m: Could not find a valid
  device`/`can't configure decoder`, with mpv falling back to software
  automatically for that one. The image installs no firmware package for
  the decoder at all (only `firmware-realtek`, for Wi-Fi); `g12a_h264.bin`,
  `sm1_hevc_mmu.bin` and `sm1_vp9_mmu.bin` (this exact SoC's HEVC/VP9
  firmware) are all in Debian's `firmware-misc-nonfree`, not yet installed
  at the time of either boot in this entry.
- Software-decode "very choppy" was 4K 10-bit HEVC specifically (the same
  clip hardware decode failed on). A 480p H.264 file at 0.3 Mbps showed
  0 dropped frames in Jellyfin's own playback-info panel at the time, which
  read as a clean, working playback -- corrected by the sixth boot below:
  it was in fact a black screen throughout. That panel's position/buffering
  counters are driven by the demuxer and audio clock, not confirmed video
  frames, so they kept advancing normally while h264_v4l2m2m sat in the same
  firmware-missing POLLERR loop as the H.264 test above, producing nothing.
- Audio failure on the 6-channel EAC3 clip: `ao/alsa: Unable to set
  hw-parameters: Invalid argument`, and the kernel logged `fe.dai-link-0:
  ASoC: no backend DAIs enabled ... possibly missing ALSA mixer-based
  routing or UCM profile` -- not yet investigated past this.
- `panfrost ffe40000.gpu: error -ENODEV: _opp_set_regulators: no regulator
  (mali) found` -- the GPU's DVFS/frequency scaling may be impaired;
  impact unconfirmed.
- USB: a Microsoft Nano Transceiver (keyboard/mouse dongle) and a NOVATEK
  USB keyboard were detected and worked as input devices; no USB mass
  storage device appears in either captured window. `ashipaos-boot-report`
  had no USB-storage section at the time of either boot (fixed afterward);
  the drive may simply have been plugged in after the report's last
  rewrite (1, 3 or 10 minutes after boot).
- The jellyfin-mpv-shim crash loop the owner saw before the box settled
  (multiple "Started ashipaos-jellyfin-mpv-shim.service" lines in one
  boot) is not explained by either report: both capture a boot that had
  already settled, with an empty "failed units" section and only one
  "Started" line for the service in that boot's own journal window.

## Sixth boot (2026-12-01, image from commit 88616a1, firmware-misc-nonfree installed)

Log in `boot-2026-12-01/ashipaos-stage3-linux-multi.txt`, from one boot
across four clips. Owner report: a 480p H.264 clip played fine; a 720p
HEVC clip was a black screen; a 4K HEVC clip was choppy; a 4K H.264
DTS/EAC clip showed picture artifacting.

- Hardware H.264 decode is now confirmed working: `vd: Using hardware
  decoding (v4l2m2m-copy).` for both a 720p and a 1080p H.264 clip, each
  followed by `VO: [gpu] ... nv12` -- the firmware fix above was the fix.
- A new, separate decode bug on the 4K H.264/DTS-EAC clip, matching the
  reported artifacting: `h264: decode_slice_header error`, `h264: no
  frame!` and `h264: non-existing PPS 0 referenced`, repeating for the
  rest of the captured window. This looks like the hardware decoder losing
  bitstream sync under this clip's bitrate/complexity rather than anything
  the firmware fix touches; not yet root-caused further.
- The 720p and 4K HEVC results are not in this log at all: a single boot
  testing four clips filled the (then) 600-line journal capture entirely
  with the 4K H.264 clip's own repeating errors, pushing every earlier
  clip's lines out of the window. Fixed by widening the capture to 4000
  lines; still needs a repeat test to actually see the HEVC attempts.
- The ALSA mixer dump (added after the fifth boot) found the actual audio
  root cause: `TOHDMITX Switch` and `TDMOUT_B Gain Enable Switch` both
  read `off`, with no saved mixer state to restore on a fresh card --
  exactly matching "no backend DAIs enabled" from the fifth boot. Fixed
  by `ashipaos-audio-routing.service`, which enables both by exact control
  name (looked up fresh each boot, not a hardcoded numid) before the app
  starts; not yet confirmed on hardware.
- A harmless `rtw88` WARNING ("firmware failed to ack driver for entering
  Deep Power mode") appeared once; Wi-Fi stayed connected throughout, and
  nothing else in the log suggests it mattered.

## Seventh boot (2026-12-03, image from commit c2ca417, audio-routing + wvkbd)

Log in `boot-2026-12-03/ashipaos-stage3-linux.txt`. Owner report: the
on-screen keyboard never appeared; some playback was fine, a 4K clip was
choppy.

- **wvkbd is confirmed not to work under cage, and the reason is
  architectural, not a config mistake**: `cage[640]: layer_shell not
  available` (the child process started, printed that one line, and exited
  -- it never appears again in the log or in the service's later CGroup
  listing). `wvkbd-mobintl` only knows how to position itself via
  `wlr-layer-shell-unstable-v1`. Cage, as a single-application kiosk
  compositor, implements `xdg_wm_base` for its one managed client and does
  not implement `wlr-layer-shell` at all -- there's no second surface role
  for a second client to attach to. This isn't something to retry or tune;
  wvkbd cannot display under cage as currently built. Open question for the
  owner: accept a USB keyboard for the one-time Jellyfin login (already
  confirmed working) and drop this, or move the kiosk compositor to one that
  implements layer-shell (a substantially larger change).
- **The audio-routing fix (`TOHDMITX Switch` / `TDMOUT_B Gain Enable
  Switch`, both now confirmed `on` in this boot's mixer dump) was necessary
  but not sufficient.** Playing 6-channel AC3 and EAC3 clips, the kernel
  still logged the exact same `fe.dai-link-0: ASoC: no backend DAIs enabled
  for fe.dai-link-0, possibly missing ALSA mixer-based routing or UCM
  profile` it logged before that fix, and mpv's ALSA output failed the same
  way (`Unable to set hw-parameters: Invalid argument`, no sound). The
  mixer dump shows a further 9 boolean controls still `off`: `FRDDR_A SRC
  1/2/3 EN Switch`, `FRDDR_B SRC 1/2/3 EN Switch`, `FRDDR_C SRC 1/2/3 EN
  Switch` -- the only other DAPM-path switches on this card, and the next
  thing to investigate (likely the actual front-end DMA enable gates, with
  FRDDR_A backing `fe.dai-link-0`, the device `/etc/asound.conf` opens).
  Not yet fixed; root-causing the exact semantics of these switches before
  changing anything.
- Both clips tested were 480p H.264 (854x480 and 640x480), both using
  confirmed hardware decode (`v4l2m2m-copy`); no video complaint on either.
  The owner's separately-reported "4K was choppy" result is not in this log
  at all -- this report was last rewritten at the 3-minute mark (uptime
  197s) and the service that rewrites it exited at the 10-minute mark,
  before (apparently) the 4K clip was tried. Fixed going forward: the
  service now keeps rewriting the report every 5 minutes for as long as the
  box stays up, instead of stopping after 10 minutes.

## Eighth boot (2026-12-04, image from commit 7ea3d32, FRDDR fix + wvkbd removed)

Log in `boot-2026-12-04/ashipaos-stage3-linux.txt`. Owner report: tried
several 4K file playbacks; none of it is in this log.

- `FRDDR_A/B/C SRC 1 EN Switch`, `TOHDMITX Switch` and `TDMOUT_B Gain
  Enable Switch` all read `on` -- the audio-routing fix is applying
  correctly. No playback was attempted in this report's own captured
  window, so this does not yet confirm sound actually reaches HDMI.
- This report's window ran out before any of the reported testing: login
  took unusually long this boot (repeated `ReadTimeoutError`s reaching
  `remux.ashipaek0.com.ng`, recovered via Quick Connect ~2:45 into the
  boot), and the fixed 3-minute write landed 15 seconds after the app
  finished connecting -- the owner's testing almost certainly happened
  entirely in the (then-existing) dead zone between the 3- and 10-minute
  writes, card pulled before the next one. The previous fix only widened
  the tail past 10 minutes; it didn't touch this earlier gap. Fixed now:
  the service rewrites every minute, for the whole boot, instead of the
  1/3/10-then-5 schedule.
- No USB mass storage device shows in this log either, but nothing in the
  log says a drive was plugged in for this particular boot -- not
  informative either way.
- Open question raised but not yet confirmed either way: whether a 4K
  file actually crashes/reboots the box outright (rather than just being
  choppy), which would also explain data missing from a report -- the
  journal is not configured for persistent storage on this image, so even
  a crash investigated from the *next* boot would currently see nothing
  of the one before it. Not acted on without evidence; a repeat test with
  the 1-minute report will likely settle it (if the box is still on the
  boot it was on when the report was last written, it didn't crash).

## Ninth boot (2026-12-04, same day, image from commit dddf074, 1-minute report)

Log in `boot-2026-12-04-pm/ashipaos-stage3-linux.txt`, one continuous boot
(uptime 126s through 1114s+, no reboot -- settles the crash question from
the eighth boot: it did not crash) across several 4K clips. Owner report:
tried several 4K files. The 1-minute report cadence worked: this is the
first log to actually contain any of that testing.

- **4K H.264 (3840x1608/1600, four separate attempts): hardware decode
  never produces a frame**, and the actual cause is new this boot:
  `cma: __cma_alloc: linux,cma: alloc failed, req-size: 1520 pages, ret:
  -12` every time, for a ~6MB decoder buffer. The kernel's own free-page
  dump in the same lines shows why: of a 256MiB CMA pool (65536 pages,
  matching the SM1 family's `meson-g12-common.dtsi` default), only ~3700-
  4100 pages (~14-16MB) were free, fragmented into runs no larger than
  ~550 pages (~2.2MB) -- nowhere near the ~1520-page contiguous block the
  decoder needs, even though the pool isn't nominally full. This is CMA
  fragmentation, not a too-small pool in principle, but raising the pool
  size is still the standard mitigation (a larger pool fragments into
  larger holes too). Fixed: `cma=384M` added to `bootargs` (was the
  256MiB family default, implicit); not yet confirmed on hardware.
- **4K HEVC (two attempts, both HDR 10-bit): hardware decode is not
  available on this kernel at all**, and it looks structural, not a bug
  on this image: `hevc_v4l2m2m: Could not find a valid device` /
  `can't configure decoder`, immediately and cleanly (no firmware-missing
  message, no POLLERR loop -- those were the symptoms of the firmware gap
  already fixed; this is different). A 2026 mainline patch series
  (lkml, media: meson: vdec) describes HEVC support for this driver as
  still unmerged as of that series ("the unmerged H265 codec also plays
  well... with minor artefacts"), while H.264 support's own max_width/
  max_height are explicitly set to 3840x2160 in the merged driver code --
  consistent with exactly this split (H.264 hardware-attempts at all,
  HEVC never does). mpv correctly falls back to software decode for HEVC
  (`VO: [gpu] ... yuv420p10` appears afterward), which is why this reads
  as "choppy" rather than broken: this SoC's CPU is not fast enough to
  software-decode 4K 10-bit HEVC in real time, and there is currently no
  way to hardware-accelerate it on mainline Linux. Not fixable from this
  image without an out-of-tree kernel -- the same trade-off already
  declined when the vendor/downstream-kernel question came up.
- **Audio: still broken, on every single clip (AC3, EAC3, AAC, all
  6-channel), and this finally rules out the DAPM-switch theory.** The
  mixer dump at the end of this ~18-minute session shows `TOHDMITX
  Switch`, `TDMOUT_B Gain Enable Switch` and all three `FRDDR_<A|B|C> SRC
  1 EN Switch` still reading `on` -- so the switches are not the problem,
  and enabling more of them is not going to be either. The kernel logs
  the identical `fe.dai-link-0: ASoC: no backend DAIs enabled` on every
  attempt regardless. Read as: this card's DPCM front end does not accept
  a 6-channel PCM request at all, full stop -- not a route left
  unpowered. Fixed by a different mechanism: `audio-channels=stereo` in
  `mpv.conf`, forcing mpv to downmix before ALSA ever sees more than 2
  channels. Trade-off: gives up 5.1/Atmos passthrough entirely (already
  effectively unavailable, since IEC61937 passthrough was never enabled
  either) -- not yet confirmed on hardware, including whether even
  2-channel audio actually reaches HDMI on this card.

## Kernel snapshot bump (2026-12-04, no new boot report)

Before any further hardware testing, checked whether a later Debian trixie
point release of `linux-image-arm64` already carries an upstream fix for
either open video-decode bug, rather than guessing at a driver patch
ourselves. It does: `linux-image-arm64` moved from 6.12.107-1 to 6.12.117-1
between the `20260901T000000Z` and `20261123T000000Z` snapshots (first
available at 20261123, confirmed by walking `Packages.gz` at several
dates), and the stable changelog for 6.12.117 includes `media: meson:
vdec: size capture planes from the aligned canvas` (upstream `b3a805dd5a83`):
the driver sizes capture-plane buffers from the raw width/height instead of
the `ALIGN(*, 32)` canvas the hardware actually writes, so the decoder
writes past an undersized buffer -- the fix's own commit message describes
this as "the decoder writes past the buffer... e.g. Kodi plays the sound
over a black screen", which reads as a strong match for this box's own
unresolved 4K H.264/DTS-EAC artifacting from the sixth boot
(`h264: decode_slice_header error`, `non-existing PPS 0 referenced`) --
corrupted memory downstream of an overrun buffer is at least as plausible
an explanation as bitstream desync. 6.12.110 also picked up an unrelated
NULL-pointer-deref hardening fix in the same driver. No other package this
image depends on changed version between the two snapshots. Bumped the
pin to `20261123T000000Z`; not yet confirmed on hardware, and this does
*not* claim to fix the CMA-allocation-failure bug from the ninth boot --
that is a different failure mode (allocation itself failing, not an
undersized buffer once allocated), already addressed separately by
`cma=384M`.
