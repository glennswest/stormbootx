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
carries it (v0.49.0; v0.53.0 for `storm/select`), the `.efi`'s SHA-256, and its path. Build it from a
clean checkout of that commit.

## The ESP

```text
EFI/BOOT/BOOTX64.EFI   stormbootx-lite (BOOTAA64.EFI on AArch64)
storm/kernel           StormKernel: a PE32+ EFI application (subsystem 10) for
                       the same machine as the loader, the Linux EFI-stub ABI
storm/initramfs        a newc cpio: plain (starts "070701"), or packed with gzip
                       (1f 8b) or zstd (28 b5 2f fd)
storm/cmdline          one line of printable ASCII, 1..2047 bytes, one trailing
                       "\n" (or "\r\n") allowed
storm/handoff          the pins below
storm/select           optional: which set starts (below, #293)
storm/next/            optional: a second set, the same four files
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

The loader puts ` lite.set=…` after it (below). A pinned line of more than
2027 bytes may leave no room within the kernel's 2047; then the word is left
out and the console says so.

## Two sets: `storm/select` (#293)

A new kernel goes beside the old one and is tried once. There are two places,
`storm/` and `storm/next/`, each with `kernel`, `initramfs`, `cmdline` and
`handoff` under the rules above, and one small file that names them:

```text
schema = 1
good   = storm
try    = storm/next
```

`good` and `try` are `storm` or `storm/next`, each given at most once; `try` is
optional, and one that names the good set is no trial. `#` starts a comment and
any other key makes the file unusable. The file must be at most 512 bytes, so
that it lies in one sector and a write leaves the old text or the new.

| `storm/select` | What starts |
|---|---|
| absent | `storm/`, the only set the loader then looks at |
| `good`, no `try` | `good` |
| `good` and `try` | `try`, once the `try` line is off the disk |
| the same, but the file cannot be written | `good`: a trial that is not recorded would be repeated for ever |
| unusable | `storm/`, and the console says what is wrong with it |

- **The trial is used up before it starts.** The loader overwrites the `try`
  line with spaces (the file keeps its size), flushes, and reads it back. Only
  then does it read the set. When the write fails it has the firmware mount
  the volume afresh, since EDK2's FAT driver fails every open after a failed
  write, and starts `good`. A kernel that panics comes back on `good` by
  itself if its command line has `panic=`; one that hangs needs one reset.
- **A set that does not start gives way to the other**, in the same boot: a file
  that is missing or not as pinned, a kernel `LoadImage` refuses, one that
  returns to the loader. The console says which and why. This does not apply
  when `storm/select` is absent.
- **`lite.set=storm` or `lite.set=storm/next`** is the last word of the
  kernel's command line on every start, with or without `storm/select`. It is
  in `/proc/cmdline` only; `cmdline` on the ESP and its pin are as written.

What userspace does:

1. Check that the loader on the ESP (`EFI/BOOT/BOOTX64.EFI` or `BOOTAA64.EFI`)
   contains the bytes `storm/select`. A loader without them knows only
   `storm/`, so no second set may be written for it.
2. Write the new set into the place that is **not** `good`, its `handoff` last,
   and sync. Only then write `storm/select` with `try`.
3. When the system is up and `/proc/cmdline` says it runs from the new set,
   write `storm/select` with that place as `good` and no `try`.

Write `storm/select` **in place**, always padded with newlines to 512 bytes, in
one write, and `fsync` it. The file then never changes size, no tail of the old
text is left, and the write is one sector. A rename or a truncate and rewrite
on FAT can leave no file or an empty one, and then `storm/` starts.

## What the loader does

1. Prints `stormbootx-lite <version> (<commit>) — StormKernel EFI-stub
   handoff`.
2. Reads `\storm\select`, if there is one, from the volume it was loaded from
   (its `LoadedImage` device), and records a trial as used. Then, for the set
   it names (`\storm` here), it reads `\storm\handoff` and each pinned file
   whole. A file must be exactly its pinned size and SHA-256. Then it checks that the kernel is a
   PE32+ EFI application for this machine (x86-64 `0x8664`, AArch64
   `0xaa64`), that the initramfs is newc, gzip or zstd by its first bytes, and
   the command line's rules.
   Each file's line says it is `as pinned`.
3. `LoadImage` of the kernel from the checked bytes, under the file path
   `<ESP>\storm\kernel`. Secure Boot, when it is on, checks the signature
   there.
4. The kernel image's `LoadOptions` are set to the command line exactly as
   the file has it, less its newline, and ` lite.set=…`: UCS-2 with a NUL.
5. Installs, on a new handle, the Linux initrd media device path
   (`LINUX_EFI_INITRD_MEDIA_GUID`, 5568e427-68fc-4f3d-ac74-ca555231cc68) and
   an `EFI_LOAD_FILE2_PROTOCOL` serving the checked initramfs bytes. This is
   how the EFI stub (Linux 5.8 and later, and StormKernel's, stormkernel#18)
   finds the initramfs on both architectures.
6. `StartImage`. A kernel that returns has its initramfs taken back off.

If no set starts, the loader prints the reason (`lite : …`), then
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
    be `\storm\cmdline` exactly, and ` lite.set=storm`.
  - A kernel changed after pinning, a command line without `rdinit=/init`,
    and an ESP with no `storm/handoff` are each refused, with no kernel
    started.
  - With two sets: a trial starts the new one and the next start of the same
    disk the old one; a trial whose kernel panics comes back on the old one by
    itself; a set not as pinned gives way to the other, either way round; a
    disk that cannot be written starts the good set; `storm/select` is read
    back off the disk after each. gzip and zstd initramfs both boot.
- The AArch64 build is compiled and checked as a PE32+ aa64 EFI
  application. It has not been booted: that needs an aarch64 kernel, which
  the build VM does not carry.
- **StormKernel through this loader is not proven.** Neither is a Lite
  candidate booting. Lite keeps its boot claim absent until an exact-image
  VM run records the handoff, as stormcos-lite's work plan says.
