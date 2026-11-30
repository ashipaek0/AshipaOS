# A95X OS update (A/B slot) contract

Owner: image assembler (`layers/layer2-image/scripts/build-image.sh`, the
`boot.scr` it generates) for the slot-selection and rollback mechanism;
`rootfs-overlay/usr/libexec/ashipaos-update` for update delivery (see
"Update delivery" and Status below).

The image ships two ext4 root slots, `root_a` and `root_b`
(`contracts/storage.md`), and a single STORAGE partition shared by both. An OS
update replaces one *whole, unmounted* root slot's filesystem — never the
currently-running slot, never STORAGE, and never the boot partition's
per-slot files for the running slot. This is what makes an update safe to
apply while the appliance is running, and safe to interrupt or fail: the
active slot is untouched until the new one is proven to boot.

## Why whole-slot, not in-place

An in-place update (replacing files inside the running root) cannot be made
atomic against a power loss mid-write, and cannot be rolled back once
overwritten. A whole-slot update sidesteps both: the passive slot is written
in full while the active slot keeps serving the running appliance, and
switching to it is a single, atomic write of `active-root.txt` performed by
U-Boot, not Linux. This also means a single mechanism covers both an OS
update and an application update (`contracts/app-ota.md`): the application is
baked into its slot's rootfs at image-build time
(`layers/layer5-application/scripts/build-application.sh`), so shipping a new
application version is simply shipping a new slot.

## State: `active-root.txt`

A plain-text file on the FAT boot partition, the only mutable state the boot
chain depends on:

```
active_root=a
pending=0
boot_tries=0
```

It is read and rewritten only by `boot.scr`'s U-Boot logic
(`layers/layer2-image/scripts/build-image.sh`'s `boot_scr_script`), never by
Linux. On a fresh flash it always selects slot A, not pending, zero tries.

## Boot-time state machine (runs in U-Boot, before any kernel loads)

1. Load `active-root.txt`; default to `active_root=a`, `pending=0`,
   `boot_tries=0` if it is missing or unreadable.
2. If `pending=1` (a boot into a newly-updated slot that has not yet
   confirmed success): increment `boot_tries`. If `boot_tries` reaches
   `max_boot_tries` (`image-config.yaml`, currently 3), flip `active_root` to
   the other slot and reset `pending=0`, `boot_tries=0` — the revert. Write
   the (possibly reverted) state back to `active-root.txt` before proceeding.
3. Assemble `root=LABEL=RootFS-A` or `root=LABEL=RootFS-B` for whichever slot
   is now active, load that slot's `Image-<slot>` / DTB / `initrd.img-<slot>`,
   and `booti`.

Because this runs entirely in U-Boot, a slot that never reaches a Linux
console at all (bad kernel, bad DTB, corrupt filesystem) still gets counted
and eventually reverted — the appliance cannot be bricked by an update that
fails before Linux starts.

## Update delivery

`rootfs-overlay/usr/libexec/ashipaos-update`, run by
`ashipaos-update.service` (`ConditionPathExists=/boot/firmware/update.txt`,
so it does nothing on every boot that is not an update attempt — the same
"edit on a PC, reboot" trigger as `wifi.txt` and `playback.txt`). Nothing on
the box polls or checks for updates on its own; this only ever runs because
`update.txt` on the SD card's boot partition names a URL.

**Package format** (`ashipaos-<target>-<date>.pkg`, built by
`layers/layer2-image/scripts/build-image.sh`'s `build_ota_package`, signed by
`scripts/ci-sign-artefacts.sh` exactly like the image): a plain tar of
  - `manifest.json`: `{"format": "ashipaos-a95x-ota-v1", "target", "version",
    "source_commit", "rootfs_archive_sha256", "files": {name: sha256, ...}}`
  - `rootfs.ext4`: byte-identical to the image's own slot A ext4 filesystem —
    the OTA package and a fresh image always ship the same content, by
    construction, so the two mechanisms cannot drift apart.
  - `kernel.img`, `initrd.img`, `dtb.dtb`: the same per-slot boot files
    `build-image.sh` stages for slot A (`stage_kernel`).

**Trigger** (`update.txt` on the FAT boot partition): `URL=` (blank by
default; nothing happens until it names an `https://` release `.pkg`) and
`ALLOW_UNSIGNED=0` (development-only escape hatch, see Verification below).
The detached signature is always fetched from the same URL with `.asc`
appended — not separately configurable, so a malicious or wrong URL cannot
also substitute a different, unrelated signature.

**Verification, in order, each step fatal**: download package + signature to
a scratch directory under `/storage` (the only persistent filesystem both
slots share and large enough; never written to as a final destination) →
verify the detached GPG signature against the release public key shipped in
the image (`/usr/share/ashipaos/release-public-key.asc`) → extract the tar
and verify every member's SHA-256 against `manifest.json` before trusting any
of its bytes → sanity-check `kernel.img`'s ARM64 Image magic and `dtb.dtb`'s
FDT magic (the same checks `build-image.sh` applies when it builds a slot) →
confirm `rootfs.ext4` fits the passive partition's exact size.

**Fail-closed on signing, mirroring `scripts/ci-sign-artefacts.sh`'s own
shape for signing the same packages**: no release public key installed means
no update can be verified, so none is installed, unless `ALLOW_UNSIGNED=1` is
set in `update.txt` — development only, loudly logged, never appropriate for
a box anyone relies on. The public key itself is not secret; CI exports it
from whatever signs that run's artefacts (`.github/workflows/build-images.yml`,
"Export OTA release public key") and `layers/layer1-rootfs/scripts/build-rootfs.sh`
bakes it into the image only when one was actually exported — a build with no
release key configured ships without one, and `ashipaos-update` fails closed
on that box by default.

**Writing the passive slot**: the SD card's disk is resolved and guarded the
same way `ashipaos-storage-grow` guards STORAGE (never the box's eMMC, by its
exact device name); the passive partition (`root_a` is partition 2, `root_b`
is partition 3) is confirmed unmounted, then `rootfs.ext4` is written to it
directly (never truncated, never resized) and the boot files are installed as
`Image-<slot>`, `initrd.img-<slot>` and `<dtb_base>-<slot>.dtb` — `<dtb_base>`
taken from the **currently installed** system's own `manifest.json`, never
from the downloaded package, so a wrong or malicious package cannot make
`boot.scr` (which hardcodes `<dtb_base>` at image-build time, not something
an update can change) look for a DTB name it does not already expect.

## What an update installer does, step by step

1. Determine the passive slot (the other one from `active_root` in
   `active-root.txt`, read-only at this point).
2. Write a complete new rootfs into the passive slot's partition and its
   per-slot boot files (`Image-<slot>`, `initrd.img-<slot>`,
   `<dtb>-<slot>.dtb`), verified against the signed manifest before anything
   is written, exactly as `layers/layer2-image/scripts/build-image.sh` builds
   a slot at image-build time. STORAGE and the currently-active slot are
   never opened for writing during this step.
3. Set `active_root=<passive slot>`, `pending=1`, `boot_tries=0` in
   `active-root.txt` and reboot. From here the boot-time state machine above
   owns the outcome.
4. On the new slot's first successful boot, `ashipaos-boot-success.service`
   confirms `pending` back to `0` in `active-root.txt`
   (`rootfs-overlay/usr/libexec/ashipaos-boot-success`), once it has verified
   the appliance is actually healthy (the boot-status endpoint and the
   Jellyfin MPV Shim service both still running 20 seconds after start) —
   otherwise the very next reboot would be indistinguishable from an update
   still in progress, and the boot-tries counter would start consuming
   attempts unnecessarily. It never changes `active_root` itself, and refuses
   to write anything back if the slot it finds recorded is not `a` or `b`.

## Status

**Implemented and verified** (build- and sandbox-verified: a real
cross-compiled U-Boot executing the generated `boot.scr` against a real
partitioned image, and a real execution of `ashipaos-boot-success` against a
fake `systemctl`, not yet re-confirmed on the exact unit): the A/B partition
layout, `active-root.txt` format, the full boot-time selection/rollback state
machine in "Boot-time state machine" above, and the post-boot `pending`
confirmation step in step 4 above (`tests/e2e/test-boot-success.sh`).

**Implemented, sandbox-verified, not yet confirmed on the exact unit**: the
package format and build step (`build_ota_package`), the trigger file and
`ashipaos-update.service`'s `ConditionPathExists` gate, and
`rootfs-overlay/usr/libexec/ashipaos-update`'s full pipeline — download,
GPG-signature verification (real keypair, real `gpg --verify`), manifest
hash verification (including rejecting a tampered member), the magic-byte
sanity checks, writing the passive slot to a real loop device, installing
the boot files, and setting `active_root`/`pending`/`boot_tries` — all
against a real local HTTP server and a real `findmnt`/`lsblk`/`blockdev`
(`tests/e2e/test-ashipaos-update.sh`). Giving up after repeated download
failures and the `ALLOW_UNSIGNED=1` development escape hatch are covered the
same way.

**Still open**: no box has actually run this against the stock vendor
U-Boot/eMMC/real SD card end to end, so the physical boot-time confirm/revert
reaction to an installed update is unverified on hardware, same as the rest
of this contract's "Status" below. Whether a real "AshipaOS Release" signing
key exists in this project's CI secrets yet is independent of this code:
without one, every image ships without an embedded release public key, and
`ashipaos-update` correctly refuses every downloaded update by default until
that key exists and `ci-sign-artefacts.sh`'s own already-established
fail-closed behavior for signing stops applying.
