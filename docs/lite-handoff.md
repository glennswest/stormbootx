# StormCOS Lite's handoff: `stormbootx-lite` (#272)

StormCOS Lite's image boots from its own disk: StormKernel, a generated
initramfs and a command line on the ESP. Its removable-media bootloader is
`stormbootx-lite`, a fifth binary of this repository. stormbootx itself (stage
one: claim, attach, chain-load) never runs on a Lite image. The launcher
(`stormbootx-launch`) does not run on one either, and neither reads these
files.

## The artifact

| Arch | Build | ESP path |
|---|---|---|
| x86-64 | `scripts/cargo-repro.sh build --locked --release --target x86_64-unknown-uefi --bin stormbootx-lite` | `EFI/BOOT/BOOTX64.EFI` |
| AArch64 | `scripts/cargo-repro.sh build --locked --release --target aarch64-unknown-uefi --bin stormbootx-lite` | `EFI/BOOT/BOOTAA64.EFI` |

The output is `$CARGO_TARGET_DIR/<target>/release/stormbootx-lite.efi`.
`scripts/cargo-repro.sh` remaps the build paths out of the binary (#53), so
the same commit gives the same bytes wherever it is built. `tests/repro.sh
stormbootx-lite` proves it for x86-64 in every build. `STORMBOOTX_BUILD=<short
commit>` stamps the banner; without it the banner says `unstamped`.

**How Lite pins it.** The `efi_loader` role names project `stormbootx` (or
`stormbootx-arm64` for the AArch64 candidate, as Lite's assembler already
does), a full commit of this repository at or after the release that
carries it (v0.49.0), the `.efi`'s SHA-256, and its path. Build it from a
clean checkout of that commit.

## The ESP

```text
EFI/BOOT/BOOTX64.EFI   stormbootx-lite (BOOTAA64.EFI on AArch64)
storm/kernel           StormKernel: a PE32+ EFI application (subsystem 10) for
                       the same machine as the loader, the Linux EFI-stub ABI
storm/initramfs        an uncompressed newc cpio (starts "070701")
storm/cmdline          one line of printable ASCII, 1..2047 bytes, one trailing
                       "\n" (or "\r\n") allowed
storm/handoff          the pins below
```

`storm/handoff` is `key = value` lines; `#` starts a comment:

```text
schema    = 1
kernel    = <sha256 of storm/kernel, 64 lowercase hex> <its size in bytes>
initramfs = <sha256 of storm/initramfs> <size>
cmdline   = <sha256 of storm/cmdline, its newline included> <size>
```

Every key is required exactly once. Any other key is refused, so a later
schema is a new number. The sizes are the files as stored (`stat -c %s`), the
digests their bytes (`sha256sum`). Limits: kernel 256 MiB, initramfs 1 GiB,
handoff 4 KiB.

The command line must leave `rdinit=/init` as its last `rdinit=` and
`init=/sbin/init` as its last `init=`: StormInit as PID 1 from the
initramfs, then from the root. Lite's is

```text
root=PARTUUID=<root partition GUID> rw rdinit=/init init=/sbin/init
```

## What the loader does

1. Prints `stormbootx-lite <version> (<commit>) — StormKernel EFI-stub
   handoff`.
2. Reads `\storm\handoff` from the volume it was loaded from (its
   `LoadedImage` device), then each pinned file whole. A file must be
   exactly its pinned size and SHA-256. Then it checks that the kernel is a
   PE32+ EFI application for this machine (x86-64 `0x8664`, AArch64
   `0xaa64`), that the initramfs is newc, and the command line's rules.
   Each file's line says it is `as pinned`.
3. `LoadImage` of the kernel from the checked bytes, under the file path
   `<ESP>\storm\kernel`. Secure Boot, when it is on, checks the signature
   there.
4. The kernel image's `LoadOptions` are set to the command line exactly as
   the file has it, less its newline: UCS-2 with a NUL.
5. Installs, on a new handle, the Linux initrd media device path
   (`LINUX_EFI_INITRD_MEDIA_GUID`, 5568e427-68fc-4f3d-ac74-ca555231cc68) and
   an `EFI_LOAD_FILE2_PROTOCOL` serving the checked initramfs bytes. This is
   how the EFI stub (Linux 5.8 and later, and StormKernel's, stormkernel#18)
   finds the initramfs on both architectures.
6. `StartImage`. A kernel that returns has its initramfs taken back off.

If anything fails, the loader prints the reason (`lite : …`), then
`nothing started; returning to the firmware in 10 s`, and returns
`LOAD_ERROR`, so the firmware's next boot option runs. Nothing unpinned ever
starts.

The pins are **integrity, not authenticity**. The manifest sits on the same
FAT as the files, so it makes the three files one set: a half-written update
or a stray file cannot start. What vouches for the kernel's origin is
Secure Boot.

## What is proven, and what is not

- `tests/lite-ovmf.sh` boots the x86-64 loader under OVMF with a real Linux
  EFI-stub kernel (the build VM's own) and an initramfs whose `/init` prints
  its PID and `/proc/cmdline`.
  - On the `good` boot `/init` must report PID 1, and `/proc/cmdline` must
    be `\storm\cmdline` exactly.
  - A kernel changed after pinning, a command line without `rdinit=/init`,
    and an ESP with no `storm/handoff` are each refused, with no kernel
    started.
- The AArch64 build is compiled and checked as a PE32+ aa64 EFI
  application. It has not been booted: that needs an aarch64 kernel, which
  the build VM does not carry.
- **StormKernel through this loader is not proven.** Neither is a Lite
  candidate booting. Lite keeps its boot claim absent until an exact-image
  VM run records the handoff, as stormcos-lite's work plan says.
