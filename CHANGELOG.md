# Changelog

## [Unreleased]
<!-- New unreleased changes go here -->

## [v0.54.0] — 2026-12-29

### Added
- #299: the rustnic media carry stormnic-mlx5 6d762b4 (was 4c770f9), which carries packets of up to 9000 bytes, so a ConnectX on a network whose DHCP offers option 26 runs at 9000 instead of 1500 (#165): the lease line should read `mtu 9000 (DHCP option 26)`, and the driver's port line ends `SNP installed, MTU 9000`. With no option 26 it stays at 1500. Not run on a card yet.
- #299: ConnectX-7, 8, 9 and 10 (15b3:1021, 1023, 1025, 1027, 2101) and BlueField 1 to 4 (a2d2, a2d6, a2dc, a2df) are taken from the firmware's driver for stormnic-mlx5, as the ConnectX-4 to 6 are. None of them has been run with it. A card it does not bind goes back to the firmware's driver.

### Documentation
- `docs/pci-ids.md`: Linux's mlx5 table has 17 physical functions, not 14.

## [v0.53.2] — 2026-12-29

### Fixed
- **The hold's screen says when the hold ends, and names the API only where it listens** (#294). forge1's screen said `holding: API at …:9180` and not that it had 120 s; the port was tried, and refused. The line now counts down every second (`holding 118 s, then the local disk (L: now); API at …`), is made from the sockets that listen at that moment, and says so when none does; the header's clock moves with it. A lease that changes during a hold is followed, on the screen and in the log.
- **Two silent clients could make a holding machine refuse connections** (#294). Each NIC had two API sockets, and a client that connects and sends nothing keeps one for up to 15 s. There are four now.

### Added
- `hold_left_s` in `GET /api/v1/status`: the seconds until the hold ends by itself, `null` when it does not (#294).

### Tests
- net-ovmf: `apihold`, a 30 s hold on two NICs with both addresses asked for its whole length and three silent clients connected.

## [v0.53.1] — 2026-12-29

### Fixed
- **A machine that is its own forge boots its local disk at once, and its stick can take a release** (#289). forge1's DHCP reservation names 192.168.31.203 in option 17, which is forge1 itself. Its engine starts with its own OS, so stormbootx waited for an engine that could not answer, held 120 s, and a self-update's trial, which waits for an attach, always failed: serial 18 (v0.50.1) was put back on 2026-12-26. When the portal is an address this machine leased, nothing is asked or claimed, the local disk boots with no hold, and a release on trial passes. With no local disk that boots it still stops with the reason, and the trial does not pass.

### Tests
- net-ovmf: `own-forge`, `own-forge-nodisk`. update-ovmf: `own-nodisk`, `own-forge`; `restick` also updates sticks laid down by the real v0.12.0, v0.24.0 and v0.43.0, the releases on server3, server2/server4 and server8, and each passes its trial alone.

## [v0.53.0] — 2026-12-29

### Added
- #293: `stormbootx-lite` knows a second set of kernel, initramfs, command line and pins, in `storm/next/`, and `storm/select`, which names the good set and one to try. The trial is taken out of the file and flushed to the disk before its kernel starts, so a new kernel that hangs or panics is started once and the next start is the good one; when the file cannot be written, the new set is not tried. A set that is not as pinned, or does not start, gives way to the other in the same boot. An ESP with no `storm/select` has one set, `storm/`, as before. `docs/lite-handoff.md` is the contract.
- #293: ` lite.set=storm` or ` lite.set=storm/next` at the end of the kernel's command line, always, so userspace knows which set started. The pinned file is not changed.
- #293: an initramfs may be packed with gzip or zstd, in both sets.

### Fixed
- `stormbootx-lite`'s own console lines no longer panic when the firmware's console refuses text (part of #285; a trial would have been used up with nothing started).

### Tests
- #293: `tests/lite-ovmf.sh` boots `try` (twice on one disk), `trypanic`, `next`, `trybad`, `goodbad`, `readonly` and `badselect`, and reads `storm/select` back off the disk. It runs in the second of what were two suite jobs, the third since #290's split of the first.

## [v0.52.1] — 2026-12-26

Not tagged and no image of its own: first shipped in v0.53.1.

### Changed
- #292: the rustnic media carry stormnic-mlx5 4c770f9 (was 343c359): at ExitBootServices each firmware command waits at most 1 s, not 60 s, `DISABLE_HCA` is not sent after an acknowledged panic `TEARDOWN_HCA`, the waits count the CPU's time-stamp counter, and Bus Master goes off by a config write (stormnic-mlx5#15). It is the likely cause of the 2 silent minutes on C2NR0Q2's handoff; not yet run on a ConnectX card.

### Tests
- `tests/repro.sh` moves to the suite's second job: the first took 3282 s of sc-build's 3600 (#290).

## [v0.52.0] — 2026-12-26

### Added
- #291: a local disk that already has the image stormbootx is offered boots, instead of being installed again. C2NR0Q2 installed StormCOS Lite twice: its stick came first after the install, and its boothost still named the installer. The attached image's `\storm\installs` is compared by digest with each local disk's `\storm\installed`; the console and the panel name the disk (`local disk … has lean 0.1.0, the same as the offered image: booting it`). Another image, an unfinished installation, a missing or unreadable file, and an install that was asked for (the intent `install` or `fresh`, a command) start the offered image as before. `docs/installed-marker.md` is the contract for installers; StormCOS releases have neither file and boot as they did.

### Changed
- #291: of several local disks that boot, one with a finished `\storm\installed` counts as an install, as one with a stormcos pallet does (#191), so a stale disk no longer goes before a Lite install.

### Tests
- #291: net-ovmf `sameimage`, `newimage`, `halfinstall` and `reinstall`: an installer image laid as Lite's ISO is attached (512-byte blocks, a FAT32 ESP) beside an installed disk and a stale one. `src/installed.rs` host-tested.

## [v0.51.0] — 2026-12-24

### Added
- #289: started from a medium it cannot write (an ISO on a BMC's virtual CD, or a RAM disk), stormbootx brings the other stormbootx sticks in the machine to the current release: the same signed manifest, canaries, room check, trial and rollback, on each stick's own state. It is for a stick with no NIC driver (server8), or too old to update itself (0.12.0, and 0.24.0 because of #148). A stick is a writable USB or removable volume with `BOOTX64.EFI` and `\stormboot\stormboot.conf`; one that is pinned (`update = off`, `claim = no`) or names another boothelper is left alone. The boot then goes on, and the stick's trial starts when the machine boots from it.

### Tests
- #289: update-ovmf's `restick` boots an ISO beside a real v0.35.0 stick, a launcher stick and a pinned one, boots the ISO again (nothing written while on trial), then boots each updated stick alone through its trial. `manifest::stick_refusal` host-tested.

## [v0.50.2] — 2026-12-24

### Fixed
- #289: a medium's `portal =` is forge1, `192.168.31.203`. The old forge, `192.168.31.202`, is archived, so a new medium on a network with no DHCP option 17 named a forge that never answers.
- #286: a DHCP lease whose router is `0.0.0.0` (or any other address no packet can be sent to) no longer panics the boot. smoltcp asserts that a next hop is unicast, so the first packet off the subnet stopped the machine, an answer to an incoming one included: server1 and server7, 2026-12-24, on the ConnectX-3's lease. Such a router now counts as none, in the route, the next hop and the ARP requests, and the lease line says so: `nic 1: leased 192.168.16.113/20, no router (DHCP offers 0.0.0.0, which is no address)`. A connection or datagram goes out of a NIC whose lease has a way to its destination, and one that has none is not waited on (`no route to … (its lease has no router)`).

### Tests
- shell-ovmf fetches the old EDK shell with retries: one failed DNS lookup of github.com failed the full suite (2026-12-24).
- #286: ping-ovmf `norouter` (one NIC, router 0.0.0.0, the engine and a second pinger off the subnet: pings answered, no panic) and net-ovmf `norouter` (two NICs, the second's router 0.0.0.0: the image boots over the first). `tests/dhcp-peer.py --router`, `--far-ping`.

## [v0.50.1] — 2026-12-02

### Fixed
- #219: the panel's last frame after the handoff no longer reads as a freeze. At `EXIT_BOOT_SERVICES`, after every driver's handler, the handoff row is written straight into the framebuffer as done (`every ExitBootServices handler returned; the kernel has the machine`), beside the green line. The `BEFORE_EXIT_BOOT_SERVICES` row only shows on UEFI 2.8 firmware: C2NR0Q2's capture on 2026-11-26 had the green line, so the kernel had the machine, under a row still saying `EFI stub: Loaded initrd` and a stopped clock, which was taken for a freeze. The arm line names the screens the row is ready for.
- #219: the same moment on the serial console: `handoff : every ExitBootServices handler returned; the kernel has the machine`, written to the UART by port I/O (x86), found from the ACPI SPCR (what the OS's console uses), else from a serial device's `Acpi(PNP0501, UID)`. C2NR0Q2's serial (2026-12-02, v0.46.1) carried the guard's arm line and then stormuefi's, never `ExitBootServices called`: its firmware does not signal the UEFI 2.8 group, so nothing on the serial said the handoff happened. The arm line names the port and its source. `src/spcr.rs` is host-tested.

### Tests
- #219: net-ovmf `ebs` expects `the handoff row done on 1 screen(s), a serial line at io 0x3f8 (` and the serial line after ExitBootServices, and prints the frame as a PNG. `src/spcr.rs`'s host tests (SPCR through the XSDT and the RSDT, MMIO and missing tables refused, PNP0501 UIDs).

## [v0.50.0] — 2026-12-02 (not tagged: shipped as v0.50.1)

### Added
- #191: of several local disks whose ESP carries `BOOTX64.EFI`, the one with a stormcos pallet in its GPT boots (and `auto` asks about it); before, the first in the firmware's handle order did, so a stale disk with another OS's ESP could boot instead of the install (stormuefi#70 made this pick decide the install). Every candidate is named on the console with the chosen one marked. Two stormcos disks are still taken in handle order, said on the console.
- #179: `stormbootx-stick` moves the stick's backup GPT header (and its entries) to the stick's end, and grows the protective MBR, before it mounts the ESP. The disk image written raw onto a bigger stick left the backup at the image's end, and the kernel said `Alternate GPT header not at the end of the disk` on every boot. Partitions are unchanged; a GPT it does not understand is reported and left alone; `--dry-run` only says what it would do. `--disk NAME` names the stick's disk beside `--esp`. The logic is `src/gptfix.rs` (core only, host-tested).

### Changed
- #250: the rustnic media carry stormnic-mlx5 343c359 (was d11b572): the SNP child published and withdrawn all or nothing and kept while held, ExitBootServices' event before the child, MANAGE_PAGES pages kept on a timeout, DMA buffers all or none, optional register reads refused quietly, the FEC judged at the running speed, the PPLM 25G/50G admins set as a pair.
- #225: `stormblock-screen-spec` pinned at stormblock e6a6400 (was b74b783); the crate's only change is its licence, TBD to MIT.

### Fixed
- #178: `stormbootx-stick` skips an empty drive (size 0 or ENOMEDIUM: a BMC's virtual media with nothing inserted) as `no medium; not a stick`, not as refused.
- #182: the inventory calls a UEFI HTTP boot's RAM disk bus `ramdisk`, not the NIC's `virtio`.
- #278: CLAUDE.md, README and the slides name the `stormbootx-rustnic` component for image requests. The `stormbootx` component is the retired fw medium, whose builds refuse (#214); v0.47.2 to v0.49.0 were requested that way and got no golden. README and slides: the registered components, minismbd serving goldens, stormuefi's `esp` component (#177, #246, #156).

### Tests
- #165: ping-ovmf's two leases offer DHCP option 26: 9000 (more than the SNP carries: `mtu 1500 (DHCP offers 9000; the SNP of …`) and 1400 (`mtu 1400 (DHCP option 26)`, applied).
- #191: shell-ovmf `STALE_DISK=1`: a stale disk with another OS's ESP first in the firmware's order and the installed disk with a pallet; the installed one must be marked and start.
- #179: `src/gptfix.rs`'s host tests on `sfdisk` images (`sfdisk --verify` clean after, the partition unchanged, refusals write nothing); `tests/stick.sh` `gptdry`, `gpt`, `gptagain`. #178: stick.sh's machine gains an empty USB drive.
- #182: net-ovmf `httpboot` and `httpimg` expect `: ramdisk `.
- #160: `REPRO_MEDIA` builds `stormbootx-arm64` and `stormbootx-arm64-disk` twice and compares every file.

## [v0.49.0] — 2026-12-02

### Added
- #272: `stormbootx-lite`, StormCOS Lite's removable-media bootloader (`BOOTX64.EFI`, `BOOTAA64.EFI`). It reads `\storm\handoff` and the `storm/kernel`, `storm/initramfs` and `storm/cmdline` it pins (SHA-256 and size), checks the kernel is a PE32+ EFI application for this machine, the initramfs newc, and the command line one line leaving `rdinit=/init` and `init=/sbin/init` in force. It then starts the kernel through the Linux EFI-stub ABI: the exact command line as `LoadOptions`, and the initramfs from a LoadFile2 on the Linux initrd media path. Anything else is refused with its reason and `LOAD_ERROR`. `docs/lite-handoff.md` is the contract for Lite's assembler.

### Tests
- #272: `tests/lite-ovmf.sh` boots it under OVMF with a Linux EFI-stub kernel and an initramfs whose `/init` (`tests/lite-init.rs`) prints its PID and `/proc/cmdline`: PID 1 and the pinned line exactly. A tampered kernel, a command line without `rdinit=/init` and a missing manifest are refused. The arm64 build is checked as an aa64 PE32+ EFI application. `src/litehandoff.rs`'s host tests; `tests/repro.sh stormbootx-lite`.

## [v0.48.0] — 2026-12-02

### Added
- #271: a machine's own forge from its DHCP reservation (stormcentral#1452's per-machine `forge=`). Option 17 (root path) `stormboot://a.b.c.d` on any leased NIC is the engine and NVMe/TCP portal for the whole boot; without it, the medium's `portal =`, so the default forge stays the default and clearing the root path is the way back. The console names the source and address (`portal      : …`). Each NIC with link gets up to 3 s to lease first. A choice that is made and fails stops the boot with its reason and claims nothing, never from the medium's forge: an unreadable value, two NICs disagreeing, an engine that does not answer, or an NVMe/TCP port that takes no connection. Other root paths are ignored, option 66 is never read, and a pinned medium reads none of it. DHCP now asks for option 17.

### Fixed
- #275: `build-boot-agent.sh --pin` no longer runs `claim` while it writes `stormboot.conf`. The comment's backquoted `claim = no` (and `local`) sat in an unquoted heredoc, so bash ran them as commands (`claim: command not found`) and left a hole in the comment on every pinned medium. The values were unaffected. They are now plain quotes.

### Tests
- #275: `tests/pin-conf.sh` refuses a backquote or `$(` in any stormboot.conf heredoc's text, then builds a `--pin` stick and checks its stormboot.conf line by line.
- #271: five net-ovmf boots with a second NIC leased by `tests/dhcp-peer.py` and a second forge at 10.0.2.50 (`tests/tcp-relay.py`): one ISO boots into forge1 and into forge, and an `iscsi:` root path, a dead forge and a name each behave as above. Host tests for the parse and the choice. ping-ovmf's peer is now `tests/dhcp-peer.py`.

## [v0.47.2] — 2026-12-01

### Fixed
- #263: the EFI Shell fallback starts the first stormbootx medium without a persistent shell guard. After that agent returns, `goto done` stops the script before a second medium. A stale `stormbootx_started=yes` from an older stick cannot suppress the updated script.

### Tests
- #263: the OVMF shell suite checks a stale guard and two media with both EFI Shell versions. The signed-update suite builds the v0.35.0 binary, updates its stick to this release, then boots that stick through both shells with the stale guard still present.
- #263: `update-ovmf.sh` fetches the v0.35.0 tag from the repository's URL: sc-build's checkout has no `origin` remote, and the first full build of v0.47.2 stopped there (exit 128).
- #263: the v0.35.0 stick is laid down by v0.35.0's own `build-boot-agent.sh` (its `stormboot.conf` and `startup.nsh`); this checkout's script refuses a binary that does not carry Cargo.toml's version, which stopped the second full build.

## [v0.47.1] — 2026-12-01

### Changed
- This tag was not promoted: the full build found that the old EDK Shell rejects `exit /b` inside `startup.nsh`, so its two-media boot started a second agent. v0.47.2 uses `goto done`.

### Fixed
- #266–#269: host `cargo test --locked` and `cargo check --locked --all-targets` use `std` for the four UEFI binaries on Linux; UEFI targets keep `no_std`, their allocator and panic handler.

## [v0.47.0] — 2026-11-28

- **feat:** #172 (P0): the arm64 media (`stormbootx-arm64`'s ISO and `-usb.img`, `stormbootx-arm64-disk`) carry `\stormboot\drivers\stormnic-realtek.efi`, stormnic-realtek v0.2.0 (ec56f90, the tag v0.2.0) built for `aarch64-unknown-uefi`, for the Orion O6N's RTL8125/RTL8126. stormbootx takes 10ec:8125, 8126, 3000 and 5000 from the board firmware's driver for it, as every stormnic family is taken since #202; no `prefer_media_drivers` is written (stormbootx ignores the key since #202). The media line is `media : rustnic arm64 realtek@ec56f90`.
- **feat:** #172: `scripts/build-nic-drivers.sh` pins stormnic-realtek and builds it as `realtek` for `x86_64-unknown-uefi` too; it is not in the default set, so no x86 medium changes. `STORMNIC_TARGET=aarch64-unknown-uefi` builds for arm64 (only `realtek`), and every driver's PE machine is checked against its target; `build-boot-agent.sh` refuses a driver of the other architecture.
- **test:** #172: AAVMF test round 6e0a0acc97 at 2c1f38bf60de passed: the arm64 golden's ISO and stick started the aarch64 stormnic-realtek and found no Realtek NIC (QEMU has none); an arm64 agent leased, claimed, read 96 MiB over NVMe/TCP and started BOOTAA64.EFI. The O6N boot itself (Realtek bind, DHCP, claim and payload handoff) remains a separate hardware gate, stormnic-realtek#2's last step.

## [v0.46.5] — 2026-11-27

- **fix:** #265 (P1): when a claim moves on to a name the intent was not read under, stormbootx reads that record's intent before the claim, and a `local` there falls through to the local disk with nothing claimed. On C2NR0Q2 (stormblock 24.2.2) the intent under the reverse-DNS name `stormblock1` answered `auto` from a host with no image, the name and default claims 404'd, and the claim went on to `boothost/C2NR0Q2` without reading that record's `local`. The installed node's first reboot therefore came from a network clone every time. The new line is `intent : local under <name>, the record this claim reaches (<first> said auto): nothing claimed`. This applies only to an `auto` that no command or install overrode.
- **test:** #265: net-ovmf `intentsplit`. The stub's MAC record says `auto`, the SMBIOS serial's (`BOOT_SERIAL`) says `local`, and the default claim 404s. The boot must read the serial's intent, fall through and never claim under the serial.

## [v0.46.4] — 2026-11-27

- **fix:** #263: `startup.nsh` also writes its guard as a stored (non-volatile) `no`, after the delete and the volatile set. On server8 the guard set at 19:12 survived a power-off and a freshly flashed stick, so AMI's EFI Shell 2.31 evidently takes neither `set -d` over it (v0.46.1) nor, perhaps, a volatile set (v0.46.2). The script's `the guard is now …` line says which form won.
- **feat:** #217: stormbootx answers ICMP echo (smoltcp's `auto-icmp-echo-reply`), so a peer can ping a machine while stormbootx holds its lease. `tests/ping-ovmf.sh`: a Python peer on QEMU's UDP socket netdev leases 10.9.0.10 and pings it during the hold.
- **fix:** #204: `sha256.rs`'s own `#![allow(dead_code)]` is the only one (clippy `duplicated_attributes`).

## [v0.46.3] — 2026-11-27

- **fix:** #228: the rustnic media carry stormnic-virtio v0.2.2 (d719f47, stormnic-virtio#7/#8, P0 finding b0a545cc9c24). A NIC that would not reset keeps bus mastering off on Stop, after a failed Start, and at ExitBootServices.
- **fix:** #227: stormnic-e1000e 976f0d5 (stormnic-e1000e#9, P0). No MAC reset while bus-master activity has not drained, and bus mastering stays off after a failed quiesce.
- **fix:** #208: stormnic-mlx4 v0.3.1 (f801f0c, stormnic-mlx4#34, P0). A port's child handle is no longer freed while its device path is still installed.
- The media line names them: `mlx4@f801f0c virtio@d719f47 e1000e@976f0d5`.

## [v0.46.2] — 2026-11-27

- **fix:** #263 (P0): server8 (X9, AMI EFI Shell 2.31) still went from the `startup.nsh` countdown straight to `back at the shell` on the v0.46.1 stick, with no `starting stormbootx` and nothing to say why. `startup.nsh` now prints the guard as it found it, then sets it to `no` (volatile) after deleting it, so the loop reads `no` whatever the shell kept. For every mapped fsN it prints what it found (no `\stormboot\stormboot.conf`; no `\EFI\BOOT\BOOTX64.EFI`; not started, one medium only), and it prints when stormbootx returns.
- **feat:** #263: stormbootx says why whenever it returns to what started it (`stormbootx : returning ABORTED to … : <why>`). When an EFI Shell started it (`EFI_SHELL_PARAMETERS` or the EDK shell's `ShellInterface` on its image handle), it waits 30 s first, and a key ends the wait. The boot manager is not kept waiting.
- **test:** #263: `shell-ovmf.sh` requires `the guard is now "no"`, the 30 s line and `stormbootx on fsN: returned`, and says how the shell read a `STALE_GUARD`. Its limit is 30 s longer.

## [v0.46.1] — 2026-11-26

- **fix:** #263: `startup.nsh` deletes its guard (`set -d stormbootx_started`) before it looks for the medium. Seen on server8 (Supermicro X9, AMI Aptio 4 EFI shell): a new stick with no boot option started stormbootx through the shell, and after a reset the shell went straight to `back at the shell` with no `starting stormbootx`. #180's `set -v stormbootx_started yes` had evidently survived the reset, so every later boot skipped every medium. A stick needs nothing beyond the served manifest files.
- **test:** #263: `STALE_GUARD=1 tests/shell-ovmf.sh` puts `stormbootx_started = yes` as a non-volatile shell variable (both shells' GUIDs) into the store, and the EDK shell and Shell 2.x must still start stormbootx. `tests/bootvar.py --var … u16:TEXT` writes a UCS-2 value.

## [v0.46.0] — 2026-11-26

- **feat:** #262 (stormcentral#1823): a fresh install. The boot intent `fresh`, or `wipe: fresh` in the media's `install-config.yaml` on an install, claims as `install` does and then wipes every fixed drive the install takes before the image's bootloader (the installer) runs. On each drive: the first and last 64 MiB, and every partition's first and last 1 MiB and btrfs's 64 KiB at 64 MiB, zeroed, flushed and read back zero. Never wiped: the device stormbootx was loaded from, a removable or USB device, a drive with a `\stormboot` directory on any FAT volume or a stormdist medium, a drive `storage: drives:` does not name, a read-only drive. One console line per drive (`wipe : disk N (bus) model serial: wiped (…)` or `: skipped: boot media`), handed to the installer in `StormBootWipe`. Refused with nothing written when no drive is its own boot medium, or when nothing was claimed; a failed wipe or read-back stops the boot before the installer. A plain `install` wipes nothing. `src/wipe.rs` (core-only, host-tested) decides; `hardware::wipe_fresh` writes.
- **test:** #262: `rustc --test src/wipe.rs`; net-ovmf `fresh` (the NVMe and SATA disks wiped in their ranges, a sentinel between them kept, a fixed stick with `\stormboot` and a USB stick untouched), `freshno` (`install`: nothing written) and `freshic` (`wipe: fresh` with `storage: drives: [FRESH002]`: only that drive).

### 2026-11-23
- **docs:** #259: CLAUDE.md's Status line reworded where stormcentral's secret scan (gitleaks `generic-api-key`) read `Ed25519-signed` as a key. A false positive: no secret, nothing to rotate.

### 2026-11-21
- **fix:** #242 (6406ecfd9ee8): the handoff no longer opens the boot medium. `handoff_watchdog =` is read at start with the rest of the media (`handoffguard::prepare`). Before, it was read as the attached image's bootloader was started, the window in which nothing on the medium is opened (#46). `config` now prints a line whenever the medium is read with an image attached.
- **test:** #242: net-ovmf `watchdog`: the medium's 15 s is armed, and no medium read may be reported with the image attached.
- **fix:** #238 (72491726eb32): a signed `hold` taken while a failed boot holds with `hold_retry =` stops the retry. Before, it only made the hold endless: the retry still restarted the boot minutes after an operator paused it, unlike the same command at a boot's fixed points.
- **fix:** #238 (c231b2695f8c, 4f8442f65a87): a command is taken only once its id is saved. stormbootx writes `StormBootCommandId` and reads it back before it queues the command. If the write fails, the command is refused with 503 and never run. Before, it ran with only a warning, and the next boot would take the same signed command again. A floor that cannot be read, or holds no number, is no floor: no command is taken that boot. Only an absent variable reads as 0.
- **fix:** #238 (d5f305f99f7a): a hold's deadlines are on the clock. The end, the retry, the record reads and the log flushes now count the time spent in record reads, commands and flushes. Before, each pass counted only its 100 ms, and every record read from an engine gone quiet added an uncounted 30 s. Each record read in a hold is bounded, from its connect to the reply's end, by 5 s and by what is left of the hold. The engine's `done` report is bounded by 10 s.
- **test:** #238: api-boots `apiretry`, `apistall`, `apifloor` (a `StormBootCommandId` already in the store with other attributes, so the firmware refuses the write: `format` is refused and the disk keeps its GPT) and `apifloorbad`; `command.rs`'s `a_floor_is_a_number_or_nothing`; `tests/bootvar.py --var` writes any variable.
- **fix:** #239 (7e4c6aff3459): the engine's boot port is asked on every NIC with a lease before it is declared missing. The probe had a fixed 15 s, and each leased NIC on the wrong wire takes 5 s. So with four leased NICs and only the fourth on the engine's wire, the fourth was never asked, and the boot fell back to `api_port`, which is an engine this boot cannot talk to once that port is TLS. `TcpSocket::connect_each` keeps the 15 s as a least wait: past it every leased NIC that has had no try still gets its 5 s, and the reply's bound is set apart from the connect's. Other connections are unchanged.
- **test:** #239: net-ovmf `bootport-fourth`: three leased NICs ahead on the bus whose SYNs to the engine never leave (`BOOT_DEADNICS`), and the fourth must reach the boot port, never `api_port`.
- **fix:** #237 (9ddc02f6bbad): an update keeps the machine's `name =`/`tag =`, or does not happen. When the release's `stormboot.conf` drops a name the medium's had, stormbootx's self-update and `stormbootx-stick` move it to `local.conf`. Before, a failed write was only logged, and an unreadable `local.conf` was read as empty, and the update went on to its trial and swapped in the nameless conf. Now `carry_identity` returns a `Result`: a read or write failure stops the update before the trial is recorded, its `.new` files and payload removed ("nothing changed"). The new `local.conf` is written as `local.conf.new` and read back. Then the old one moves to `.prev`, the new one takes its place, and `.prev` is deleted. Between those renames `config::local_conf` (and both updaters) read the `.new`, and the next carry finishes the renames.
- **test:** #237: `tests/stick.sh` `idro` (the reviewer's case, a read-only `local.conf`: the name is kept now; before, the write failed, was only logged, and the nameless conf went in), `idfail` (`local.conf.new` cannot be written: the stick byte for byte as it was), `idread` (`local.conf` cannot be read: the same) and `idcut` (a carry cut between its renames: the `.new` is read and put in place). `tests/update-boots.sh` `idfail`: the UEFI self-update stops with nothing changed, then the next boot takes serial 5 as before.

## [v0.45.5] — 2026-11-21

### Fixed
- #236 (89b3587e2182): an attached image's bootloader that is not stormuefi gets the firmware's console. The panel stays up under the bootloader only for a stormcos image: one whose GPT carries a stormcos pallet (`esp::has_pallets`), whose bootloader is stormuefi, which prints lines and reads no keys (#220's no-flash hand-over is unchanged there). For any other image stormbootx prints `handover : the firmware's console, for a bootloader that is not stormuefi (no stormcos pallet on the image)`, suspends the panel before `StartImage` on both paths (the firmware's FAT and stormbootx's own read), and resumes it if the bootloader returns. Before, every bootloader ran under the panel: a text menu or prompt was not shown, its keys went unanswered, and F2 was dead.

### Tests
- #236: `esp.rs`'s `pallets_are_seen_in_the_gpt`; espprobe says `pallets : …` for each disk (esp-ovmf requires `none`). `tests/gpt4k.py --pallet`: the stub's image carries a pallet partition, as a stormcos image does, so the existing boots keep the panel (`shipped` still checks the frame). New net-ovmf boots `plainimg` and `plainimg-bridge` attach the same image without one: the console line, the 96 MiB attach, the payload, and no frame on the screen under it.

## [v0.45.4] — 2026-11-21

### Fixed
- #235 (c3c3cbf2d83b): the failure console's `pci` opens each PCI root bridge with `GET_PROTOCOL` rather than `EXCLUSIVE`. An exclusive open can disconnect PciBusDxe and every driver under it: the NICs whose SNP the stack still holds, and the local disk the fall-through is about to boot. Where the open was refused, the bridge was skipped silently; it is now named.
- #234 (ad40f4d4558e): `build-boot-agent.sh --pin` (and `--portal`) writes `claim = no`. Before, it wrote only the portal, port, nqn and nsid, and the claim defaults to on. So a pinned stick still read the engine's intent and claimed: an engine's answer replaced the pinned namespace, and an intent of `local` skipped it.

### Tests
- #235: net-ovmf's `pcicmd` boot types into the console (`BOOT_TYPE`, `tests/screen.py type`). `pci` must list the virtio NIC, `connect` to the stub engine must then open over the live stack, and `boot` must fall through: the NIC is given back and the local disk starts.
- #234: net-ovmf's `pinned` boot. The stub engine is up, says `local` for this MAC and answers the claim. The pinned medium must say `claim : disabled by the config file`, attach its own namespace (96 MiB read) and start the payload. The stub must see no health read, intent or claim.

## [v0.45.3] — 2026-11-21

### Fixed
- #233 (85c49e1e33d3, security): the self-update's HTTP framing (`manifest::response`, also `stormbootx-stick`'s) can no longer be made to panic by a chunk size. `dechunk` added a hexadecimal chunk length to its position unchecked: `ffffffffffffffed` wrapped the end to 1 on 64-bit, the length check passed, and the slice panicked, before the manifest's signature is checked. The chunk's end and its CRLF's end are now `checked_add`, both ranges are read with `get`, and a chunk longer than what is left is refused.

### Tests
- #233: `chunk_sizes_cannot_wrap` (the finding's body, sizes near `usize::MAX`, a size past the input, a missing CRLF), each `None`. On the old code it panicked at the length check.

## [v0.45.2] — 2026-11-21

### Fixed
- #232 (b96775eacdee, security): the NVMe/TCP initiator checks every PDU's common header before it allocates or reads the body. A CapsuleResp or R2T must be 24 bytes. A C2HData must have a 24-byte header, data starting within the PDU, and at most 512 KiB of data, the largest command this client issues. A termination is 24 to 152 bytes, an ICResp 128, and any other type is refused unread. Before, a CapsuleResp of plen = hlen = 8 panicked, short R2T and C2HData PDUs panicked in the field reads, and an 8-byte header could ask for an allocation of nearly 4 GiB. DATAO + DATAL and R2T ranges are checked without wrapping.

### Build
- #232: the sc-build command runs `cargo clippy -p nvme-tcp-initiator --all-targets -- -D warnings`, so a lint in the initiator crate fails the build.

### Tests
- #232: host tests (`cargo test -p nvme-tcp-initiator`) feed the queue short CapsuleResp, R2T and C2HData PDUs, a near-4 GiB plen (refused with its body unread), PDO before and past the PDU, DATAL past the PDU, DATAO at `u32::MAX`, an R2T past the write, an unknown type, an oversized termination and a malformed ICResp. Each must be an error.

## [v0.45.1] — 2026-11-21

### Fixed
- #231 (47063dda87c6): a NIC whose start fails after stormbootx's exclusive SNP open is given back to the firmware at once: the open is closed and the NIC reconnected (`SnpOpen`, a guard made at the open; `release` gives back through it). Before, only NICs that started were ever given back, so a failed one kept its firmware PXE and HTTP boot away on the very fall-through that needs them, and with every NIC failed nothing was given back at all.
- #231 (26ccc36ac667): the API's `GET /api/v1/status` no longer takes the stack a second time while the NIC it answers on is borrowed (two `&mut` over one NIC). The poll hands the answer the leased addresses it took before borrowing a NIC, and `net()` refuses while a NIC is polled.

### Tests
- #231: `tests/nicfail-ovmf.sh`, a stormbootx built with `STORMBOOTX_NET_TEST_FAIL=0` (a test build), and net-ovmf's `nicfail` boot: nic 0 fails after its open, is given back, and the firmware's PXE on it starts the payload. api-boots' status still carries the lease's address.

## [v0.45.0] — 2026-11-20

### Breaking
- #229: the medium layout. stormbootx is `\stormboot\stormbootx.efi` on every golden, and the removable path is the launcher. `build-boot-agent.sh` takes `--launcher` (default: `stormbootx-launch.efi` beside `--binary`, else it builds one) and `--no-launcher`. Goldens carry `bin/stormbootx-launch.efi`, and manifest paths may not name `stormboot/boot.a`, `boot.b` or `stormboot/payload/*`.

### Added
- #229 (1e8c7deb4259), the master's call on #229: a medium's `\EFI\BOOT\BOOTX64.EFI` (`BOOTAA64.EFI`) is now **stormbootx-launch** (`src/launch.rs`, a fourth binary). It is never rewritten, and it starts the stormbootx payload the newest whole boot record names (`\stormboot\boot.a`/`boot.b`, `src/bootrec.rs`, hash-checked), else the older record's, else `\stormboot\stormbootx.efi`. The self-update writes the release's stormbootx as `\stormboot\payload\<serial>.efi` beside the running one and pruning any other, so a medium holds two at most. It records the trial (`payload =`, `good =`), then activates the new payload with one record write. At no step can a power loss leave the medium without a bootloader. A revert names the good payload again and deletes the failed one. A trial payload the launcher did not start is put back on that start. A medium from before #229 takes the launcher by the old swap, once. `stormbootx-stick` does the same activation.

### Fixed
- #241 (dbebc4b303b0, security): a stormdist medium is never the local disk. Before, only the first medium that verified was excluded from `find_local`, so a refused stick that says it is fixed, one under `install_source = off`, or a second checked medium could be booted unchecked by the fall-through through its hybrid GPT's ESP. `localinstall::find` now looks at every disk, even under `off`, and marks each one recognised as stormdist (or a broken ISO 9660 volume) before its signatures are checked. `blockio`'s exclusion is a set, and `local_disks` honours it too.
- #229 (#243): `tests/update-boots.sh`'s `newest` reads a boot-record slot not yet written as empty. Under `set -e` and `pipefail`, the missing `boot.b` had ended the run silently after the canary boot.
- #230 (376240a9715a): `espfs::withdraw` reports a filesystem it could not uninstall, for example one held by an `EXCLUSIVE` opener, instead of dropping it silently. It keeps that filesystem's record, and `blockio::withdraw` returns the error, so the fall-through resets rather than letting the firmware unload an image whose `OpenVolume` is still installed. `espprobe` (`tests/esp-ovmf.sh`) holds the filesystem open, requires `withdraw` to refuse and keep it, then closes it and requires the withdraw to succeed.
- #229 (f0736064aeff): a rollback that cannot put every file back keeps its journal. `\stormboot\state` keeps the trial (start 3: unfinished), `prev` and `files`, and nothing half restored is chain-loaded. The start goes on as it is, and the next start finishes the rollback. `apply`'s swap-failure path and `stormbootx-stick`'s do the same instead of writing the old state over a partial revert.
- #229 (a689832bcbe2): the self-update reads `dns =` before it opens the medium exclusively. Before, a lease with no DNS server could never fall back to it. The lease wait itself was #148.
- #84: tcp4probe opens its own architecture's bootloader (`BOOTAA64.EFI` on aarch64), not always `BOOTX64.EFI`.
- #221: `tests/net-ovmf.sh`'s check that api_port saw nothing in the `bootport` boot runs only when that boot ran. `NET_ONLY=<another boot>` failed on the other boot's stub log.

### Tests
- #241: `tests/dist-ovmf.sh` boots `fixed-otherkey`, `fixed-off` (a fixed USB stick: nothing to fall through to, nothing started) and `two` (a checked CD and a checked fixed stick: the first installs). `ONLY=` picks boots.
- #229: host suite `src/bootrec.rs` (torn, flipped and zeroed records; slot choice; launch order) and `a_trial_payload_that_did_not_start_goes_back`. `tests/update-boots.sh` starts from a pre-launcher medium (the migration) and checks payloads, pruning and records on the disk. Its `cut` boot is a trial whose record was never written. Its `launch-*` boots cover the newest record, a torn record, a payload off its hash and no record. `tests/stick.sh` adds `launcher` and `launcher2`. `iso-layout.sh` and `usb-layout.sh` require `\stormboot\stormbootx.efi`.
- #229: host test `an_unfinished_rollback_keeps_its_journal`; `tests/update-boots.sh` boot `held` (a read-only `README.txt.prev`: the rollback stops, the journal stays, nothing is chain-loaded), then `revert` finishes it.
- #84: the arm64 media boot under AAVMF on every build (`ARCH=arm64 tests/net-ovmf.sh`, `tests/aavmf-boots.sh`; stormcentral#604 put qemu-system-aarch64 and edk2-aarch64 on the build template). The `stormbootx-arm64` ISO and the `stormbootx-arm64-disk` stick start and say `media : fw arm64`. The golden's binary claims from the stub engine, sets the RTC, attaches the NVMe/TCP stub, reads 96 MiB (87 MiB/s under TCG) and starts `\EFI\BOOT\BOOTAA64.EFI`, and the payload reads the hand-down back.

### Documentation
- `docs/presentation.md` brought up to v0.44.0: no FEC pin or `fec` console command (#202), `prefer_media_drivers` ignored, the fw goldens retired, last.log, handoff guard, boot panel, thirteen host suites, arm64 booted under AAVMF (#84).

## [v0.44.0] — 2026-11-17

### Added
- The boot panel in the boot screen's look (#220, stormblock#618). It is drawn on the screen's pixels with stormblock-screen-spec (stormblock#637, pinned at b74b783): its palette, Antonio Bold, its 1920×1080 grid, its frame and its shapes. The header frame gives the name, lease, machine, build and clock, and the step at work in large capitals. The lower frame lists the steps with state pills, the read's bar, the reason and what happens next. F2's log sits in the same frame. Serial output is unchanged, and `ui = log` stays.
- The hand-over has no flash (#220). At the handoff the frame becomes the boot screen's first frame (`STORMCOS  BOOT`, or `INSTALL`) and stays up under the bootloader. #219's ExitBootServices row is drawn at `arm` and Blt'd in the handler, with nothing allocated.

### Breaking
- #201: the `nic-drivers` golden is retired. `deploy/build-golden.sh nic-drivers` refuses, naming #201. Every medium carries its own drivers, built from the pins in `scripts/build-nic-drivers.sh`. No medium had taken the golden as an input since #52, and the owner left it out of the release (stormcos#881).

### Changed
- #73: `mlx5` joined `build-nic-drivers.sh`'s default `STORMNIC_DRIVERS` (d11b572), so every medium built with the default carries `stormnic-mlx5.efi`. It passed on metal on C2NR0Q2 and forge1 (stormnic-mlx5#1).

### Documentation
- README *The boot screen* and its screenshots, the CLAUDE.md module map. `screen.py panel`/`frame` check the spec's frame by colour at its grid places. net-ovmf's `shipped` boot requires `handover : the spec's frame stays up`.
- #220 planned behind stormblock#637 (2026-11-16). #202 closed, verified on metal: stormnic-mlx5 sets RS at bind on all four ConnectX-4 Lx ports. #201: README, the presentation, CLAUDE.md and `build-nic-drivers.sh` no longer list a nic-drivers golden.

## [v0.43.0] — 2026-11-14

### Added
- The handoff's guard (#219). A line on the serial consoles and the panel when the bootloader calls ExitBootServices. A green line along the bottom of the screen once every driver's ExitBootServices handler has returned. The UEFI watchdog (`handoff_watchdog =`, default 300 s) until ExitBootServices.

### Fixed
- The serial console stays alive past the NIC drivers' binding (#219). The consoles are read again after every connect, after the take-over and at the handoff.

## [v0.42.0] — 2026-11-14

### Added
- A failed self-update trial explains itself (#213). Each start keeps its console in `\stormboot\last.log` on a writable medium. A revert keeps the failed set's last start as `\stormboot\trial.log`. The claim's `agent` carries `trial_log` (with `failed:<n>`), `last_log` and `log`, within the engine's 16 KiB. New API routes: `GET /api/v1/log/last` and `/api/v1/log/trial`.

### Changed
- The rustnic media carry the stormnic port contract from every driver: mlx5 09b0615 (#212), ixgbe 02fcc5d (#211), virtio 2dcafd3 (#210), igb 6990341 (#209), e1000e bd67192 (#207) and mlx4 398a1a4 (#208). Each driver sets the IEEE standard FEC itself and prints one line per port.

### Breaking
- Our drivers only (#202): every stormnic driver on the medium takes the NICs it matches by vendor:device, and `prefer_media_drivers` is ignored.
- stormbootx sets no FEC (#202, #203). Removed: the FEC pin, `fec =` sticks, `GET /api/v1/fec`, and the `fec`/`fec-reset` commands.
- The fw goldens (`stormbootx`, `stormbootx-disk`) are retired. They build only with `STORMBOOTX_FW_MEDIA=1`.


### 2026-11-14
- **feat:** The handoff's guard (#219; forge1 froze twice for hours on `EFI stub: Loaded initrd` with stormnic-mlx5 bound). When the attached image's bootloader calls ExitBootServices, a one-shot, allocation-free `BEFORE_EXIT_BOOT_SERVICES` handler writes `handoff : ExitBootServices called by the bootloader; …` to the serial consoles and the panel's handoff step. Once every driver's ExitBootServices handler has returned, a green line is painted along the bottom of the screen. The UEFI watchdog is armed as the bootloader starts (`handoff_watchdog =`, default 300 s, `off`), so a hang before ExitBootServices resets the machine. It is off again if the bootloader returns. `src/handoffguard.rs`. net-ovmf's `ebs` and `watchdog` boots drive tcp4probe by an SMBIOS OEM string.
- **fix:** The serial console stays alive past the NIC drivers' binding (#219; forge1's serial log ended at `binding the platform's own drivers first`). The panel kept the serial consoles' `ConOut` pointers from before any `ConnectController`, and a connect that rebuilds a terminal left them stale. The consoles are now read again after every connect over all handles, after the take-over and at the handoff, and a change is printed as `console : the consoles changed under a connect: …`.
- **fix:** The rustnic media carry stormnic-mlx5 d11b572 (#218, stormnic-mlx5#13) in place of 9d86045: under a port with no link once bring-up is done, the driver prints the card's own account of why, one indented line per register group (PDDR troubleshooting, operation info, last link-down, module monitors, latched module flags; PTYS, PAOS, PPLM raw, PMLP), all read-only queries. A linked port stays one line. Contains 9d86045. Device IDs are unchanged. The label says `mlx5@d11b572`.
- **fix:** The rustnic media carry stormnic-mlx5 9d86045 (#216, stormnic-mlx5#12) in place of 32ddb3f: the driver's `Receive` and `WaitForPacket` drain the receive CQ themselves, so a DHCP OFFER reaches the stack before the next DISCOVER replaces its xid and an mlx5 port can take a lease (none was taken on C2NR0Q2 or forge1). Contains 32ddb3f. Device IDs are unchanged. The label says `mlx5@9d86045`.
- **fix:** The rustnic media carry stormnic-mlx5 32ddb3f (#215, stormnic-mlx5#8) in place of 09b0615: `fec_mode_active` is decoded as the bitmask it is, so a port with link no longer prints `FEC FAILED: standard rs … set, but the link runs other` (seen on C2NR0Q2 and forge1), and a FEC FAILED line carries the raw PPLM values. Device IDs are unchanged. The label says `mlx5@32ddb3f`.
- **feat:** A failed self-update trial explains itself (#213; C2NR0Q2's serial 8 left only `failed:8`). Every start on a writable medium keeps its console in `\stormboot\last.log` (at most 64 KiB, head and tail), rewritten whenever it grew at fixed points from the first: after the trial count, before each media driver starts, after the drivers, after the network is up, and at every log flush. Never after an image is attached (#46) until it is withdrawn, never on a read-only medium or a RAM disk. The start that puts a failed set back keeps the previous start's file as `\stormboot\trial.log`. The claim's `agent` carries `trial_log` (with `failed:<n>` only), `last_log` (the previous start) and `log` (this start so far), cut to stay within the 16 KiB the engine keeps; the logs are dropped before `update` could be. `GET /api/v1/log/last` and `/api/v1/log/trial` serve the two files. `src/lastlog.rs`; `logwire::excerpt`/`json_excerpt` are host-tested. update-boots checks both files and the revert's `trial_log`; the net-ovmf stub checks the agent's size. stormcentral's half is stormcentral#1405.
- **change:** The rustnic media carry stormnic-mlx5 09b0615 (#212, stormnic-mlx5#8): the stormnic port contract. At bind the driver sets the IEEE standard FEC for the port's media and speed (PPLM read-modify-write: RS at 25G/50G/100G, none at 10G/40G) and prints one line per port with driver, PCI address, MAC, media, speed, module, FEC and link; `FEC FAILED: …` if it could not. stormbootx configures nothing. Device IDs are unchanged. The label says `mlx5@09b0615`.
- **change:** The rustnic media carry the stormnic port contract (#202) from every driver: stormnic-ixgbe 02fcc5d (#211, supersedes #194), stormnic-virtio v0.2.0 2dcafd3 (#210), stormnic-igb v0.2.0 6990341 (#209) and stormnic-e1000e v0.2.0+ bd67192 (#207), beside mlx4 v0.3.0 (#208). Each prints one line per port with driver, PCI address, MAC, media, speed, the standard FEC (`none` at their speeds) and link. A port with no link gets a `link DOWN: error: …` line. Device IDs are unchanged. net-ovmf now expects the new lines (`… FEC none, link UP`, versions 0.2.0).
- **change:** The rustnic media carry stormnic-mlx4 v0.3.0 (398a1a4, #208, stormnic-mlx4#31): the stormnic port contract, one line per port with driver, PCI address, MAC, media, speed, FEC (`none`, the standard at the ConnectX-3's 1G/10G/40G) and link; `ERROR: … LINK DOWN …` for a port with no link. The label says `mlx4@398a1a4`.
- **BREAKING:** The fw medium is retired (#202; the owner, 2026-11-14: "the fw medium should go too, our drivers only"). `deploy/build-golden.sh stormbootx` and `stormbootx-disk` now refuse unless `STORMBOOTX_FW_MEDIA=1`; the code is kept for a later need. The rustnic goldens are the media. The arm64 goldens are unchanged: no aarch64 stormnic driver is pinned yet.
- **BREAKING:** Our drivers only (#202; the owner, 2026-11-14: "we only use our drivers going forward"). Every stormnic driver on the medium takes each NIC it matches by vendor:device from whatever firmware driver holds it, and gives the NIC back if it does not bind. This is no longer opt-in: `prefer_media_drivers` is ignored, and the console names it (`ours : prefer_media_drivers is ignored since #202`), and no golden writes it. ixgbe, mlx4 and igb join virtio, mlx5 and e1000e as families. `scripts/build-nic-drivers.sh` checks every family's ids against its driver's at the pin (`same_ids`). The console says `ours : no NIC here for …` for the drivers with nothing to take. net-ovmf's `virtio-kept`, `e1000e-kept` and `mlx5-absent` boots are gone, and `virtio-oldkey` is new.
- **docs:** `docs/pci-ids.md`: OEM relabels (Dell, HP, Supermicro, Lenovo) keep the chip's vendor:device and change only the subsystem. Linux matches on vendor:device with any subsystem, and so do we. Each driver's list is compared with the kernel's table.
- **feat:** The rustnic media carry stormnic-mlx5 (66de545) and take a ConnectX-4/5/6 from FlexBoot: `prefer_media_drivers = virtio,mlx5` on `stormbootx-rustnic` and `stormbootx-rustnic-disk` (#202, stormbootx#73; the owner, 2026-11-14: "stormbootx cannot be reliable without a proper driver"). The label adds `mlx5@<sha>`.
- **BREAKING:** stormbootx sets no FEC (#202; the owner, 2026-11-14: "Stormbootx calls the driver, the driver resposible for the nic getting up - speed and fec"; "the port poking is a driver problem"). The driver is chosen by PCI ID; each stormnic driver applies the IEEE standard FEC for its media and speed and reports it per port, and stormbootx hands nothing down. Removed: the FEC step and its `nic fec` lines and timing mark, the FEC pin (`fec_pin`, `fec_pin.<BDF|MAC>`, `fec_table.<speed>`, `StormBootFecPin`, the hold on a stuck pin), `fec =` recovery sticks, the console's `fec`, `GET /api/v1/fec`, and the `fec`/`fec-reset` commands (unknown commands since #203 was withdrawn: "with the new approach, there is no api for fec"). Also removed: `src/mlxfec.rs`, `src/fecpin.rs`, `src/connectx.rs` (its bus-range parser is now `src/pcibus.rs`, still host-tested; the mlx5 take-over ids are in `drivers.rs`), `tests/fecpin-ovmf.sh`, net-ovmf's `pxb` boot, and `build-boot-agent.sh --fec`/`--fec-pin`, which now refuse. A PPLM register route (212d8ec) and a `StormnicFec` policy hand-down (fdaa0c4) were tried the same night and taken out unshipped.

### 2026-11-13
- **change:** No `auto` in the FEC pin (#203; owner: "no auto - 25gig = rs", then "set the fec standard per card nic optic speed standard. Double auto is a problem"). `fec_pin = rs` is the 25G ports' FEC; a port of another speed takes its speed's standard (10g/40g none, 50g/100g rs, PAM4 rs-544), from PTYS capability, never the link; `fec_table.<speed>` overrides a speed, a port's own key overrides everything. `default` (the card's negotiated value) is no longer a pin or `fec` command value; a recovery stick's `fec = default` remains. `build-boot-agent.sh --fec-pin` takes `rs` or `off`. `tests/fecpin-ovmf.sh`'s `auto` boot is now `table`.
- **feat:** The FEC over stormbootx's API (#203; owner: "why not do a stormbootx with a api, for you to poke the fec"). `GET /api/v1/fec` lists every ConnectX port with what it runs, its next-boot value and what it wants and why. A signed `fec <all|BDF|MAC> <rs|fc|none|default>` writes the next-boot value, and a signed `fec-reset` warm-resets so the card loads it. It never adds a reset past the pin's warm, cold, hold. `tests/fecpin-ovmf.sh` adds an `api` boot: read, write, reset, then the card runs rs.
- **feat:** The FEC pin decides per port (#203; owner: "nothing is to be hard-coded"). Each ConnectX port is named by its own function (`0000:84:00.1`), its MAC (from the firmware's SNP on that function) and its speed. The speed comes from PTYS's **capability** bits, never from the link. Under a `fec_pin`, a port takes the FEC IEEE specifies for its speed (10g and 40g: none; 25g, 50g and 100g NRZ: rs; the PAM4 speeds, 200g and 400g: rs-544, the same RS to the card). `fec_table.<speed> = …` overrides the standard for that speed, and `fec_pin.<BDF|MAC> = …` overrides everything for one port (`off` leaves it alone). A dual-port card is read once, through its first function. `tests/fecpin-ovmf.sh` adds `portoff` and `bymac`.
- **chore:** `warnings = "deny"` in Cargo.toml, and #202's unused `WRITER_ID_MLXCONFIG` removed (its value is in `connectx::nv_hdr`) (stormcentral#193)
- **feat:** The FEC pin decides from what the card **runs**, not only what it will load next boot (#203). The owner's words: "make sure there using the right fec! before you try to boot". A port running another FEC than `fec_pin` names gets a warm reset first, writing the value only if its next-boot value differs. If it still does not run that value, it gets one cold reset. If it still does not, there are no more resets, and the boot holds with its API up rather than network-booting on the wrong FEC. A machine with no lease falls through to the local disk as before. `StormBootFecPin` names the stage (`warm: …`/`cold: …`) and is written before every write and reset: at most two resets, ever. `fec_pin` also takes `fc`, `none` and `default`. `tests/fecpin-ovmf.sh` adds the `cold` and `stuck` cards.
- **fix:** The FEC pin reads a ConnectX that was never configured (#202, forge1). A TLV never stored in NV makes MNVDA answer "resource not available". mlxfec read that as "no such port" and stopped silently at `fec pin : rs …: 0 port(s) read`. It now re-reads with the header's `default_` bit, as mlxconfig does, so the port's firmware default stands in for it. The port line says `(never written: the firmware's default)`, and `rs` is written from that default. A card whose first port has no FEC TLV at all, even as a default, now prints an error instead of reading 0 ports. `connectx::nv_hdr`/`nv_fallback` are host-tested.
- **docs:** The work plan moved from CLAUDE.md to `docs/work-plan.md`.
- **docs:** Refreshed the docs against the code since 2026-11-06 (v0.40.0 → v0.41.0: `install_source`, stormnic-igb/mlx4 pins, `deploy/check-slides.sh`). README, CLAUDE.md and the deck already match `src/config.rs` and the build scripts; no drift found, no new issues.

### 2026-11-10
- **feat:** A stormdist release medium installs offline (#198). stormbootx finds a stormdist full ISO, on a CD or written to a USB stick. It checks `BOOT.sig` and `RELEASE.sig` against stormcentral's release key (`distmedia::DIST_KEYS`) and `RELEASE.toml` against `BOOT.toml`. Then it reads `boot/esp.img` timed, which gives the medium's read rate (MiB/s, USB 2.0 or 3.x, and the release's time at that rate), checks it against `esp_sha256`, and starts the release's own `BOOTX64.EFI` from those bytes. The release's initramfs lays the disk (stormblock#442). `install_source = forge` (the default) uses the medium only when the network boot gave no image and nothing local boots; `local` uses it before the network; `off` never. `src/distmedia.rs` (host-tested), `src/localinstall.rs`.
- **test:** `tests/dist-ovmf.sh` boots a medium made by the real `stormdist make` (`scripts/build-stormdist.sh`, v0.5.0) as a CD and as a USB stick: before the network, after a failed network boot, an installed disk that wins, a tampered ESP, another key, `off`. `build-golden.sh` refuses `STORMBOOTX_DIST_TEST_KEY` and `STORMBOOTX_UPDATE_TEST_KEY`.
- **docs:** #198 (a local stormdist ISO/stick install) asked of the owner: chain-load the release's own ESP or lay the disk in firmware; work plan updated.
- **docs:** #71 (stormnic-i40e): the driver closed simulation-only at v0.1.0; its pin waits on stormnic-i40e#2 (hardware), as decided there. Work plan updated.
<!-- New unreleased changes go here -->

## [v0.41.0] — 2026-11-10

### Added
- A stormdist release medium installs offline (#198). stormbootx finds a stormdist full ISO on a CD or a USB stick and checks both signatures against stormcentral's release key. It reads the ESP timed (the medium's read rate, USB 2.0 or 3.x), checks it against `BOOT.toml`, and starts the release's own bootloader, which installs from the medium (stormblock#442). New `install_source = forge | local | off` key.
- `tests/dist-ovmf.sh` and `scripts/build-stormdist.sh`: six boots of a medium made by the real `stormdist make` (#198).

### Changed
- The rustnic media and the nic-drivers golden carry stormnic-igb 80c9ea5 (v0.1.0, #69) and stormnic-mlx4 f3d3bc2 (v0.2.8, #195).
- `build-golden.sh` refuses `STORMBOOTX_DIST_TEST_KEY` and `STORMBOOTX_UPDATE_TEST_KEY`.

### 2026-11-07
- **build:** the rustnic media and the nic-drivers golden carry stormnic-igb 80c9ea5 (v0.1.0, #69): Intel 82575/82576/82580, I350/I354, I210/I211, for an igb nothing else drives (no `prefer_media_drivers` key: it has never run on igb silicon). net-ovmf's `igb` boot (`IGB_EFI`) and `NIC=igb` in media-ovmf.
- **build:** the rustnic media and the nic-drivers golden carry stormnic-mlx4 f3d3bc2 (v0.2.8, #195): one console line per port (stormnic-mlx4#16), a reproducible image (#13), and a ConnectX-3 whose `GetLocation` fails is driven with `?` as its location (#7).

## [v0.40.0] — 2026-11-07

### Added
- `prefer_media_drivers = e1000e` (#70): stormnic-e1000e takes an Intel 82574L, 82579 or I217/I218/I219 from Intel's UNDI or iPXE. No golden sets it.
- net-ovmf's `e1000e`, `e1000e-take` and `e1000e-kept` boots (`E1000E_EFI`), and `NIC=e1000e` in media-ovmf (#70).

### Changed
- The rustnic media and the nic-drivers golden carry stormnic-e1000e d0bc5ec (v0.1.0, #70), for an e1000e nothing else drives. `build-nic-drivers.sh` fails if the driver's `src/ids.rs` and `drivers.rs`'s list differ.

## [v0.39.2] — 2026-11-07

### Changed
- The rustnic media carry stormnic-ixgbe 4b4813d (#192): jumbo frames on the Intel 10G, so a lease offering DHCP option 26 runs at 9000 (#165).

### 2026-11-07
- **docs:** #192 done in the work plan; v0.39.2 in the README status and the deck.
- **build:** The rustnic media pin stormnic-ixgbe 4b4813d (#192, was 728b328): jumbo frames (stormnic-ixgbe#33), the SNP's `MaxPacketSize` 9000, so a lease offering DHCP option 26 runs the 82599 at 9000 (#165's close condition, on an X9 blade).

### 2026-11-06
- **test:** The parked cap9 rule moved to `connectx::parked` and host-tested (#99): the R230's tickets are taken after 50 tries, a value that moves keeps the whole wait, 0 and all ones are never parked. No change in behaviour.

## [v0.39.1] — 2026-11-06

### Fixed
- A clean `local` boot no longer waits 5 s at `press c` on every reboot (#189). A failure keeps the wait.

### 2026-11-06
- **perf:** A clean `local` boot does not wait 5 s at `press c` (#189): when the intent or a command asked for the local disk and it can boot, the fall-through goes straight on, and a `c` pressed during the boot still opens the console. A failure, or a `local` with nothing local to boot, keeps the 5 s. The `timing :` line gives the fall-through's clock its own `clock` entry.
- **test:** net-ovmf `localdisk`, `localdisk-key`, `localdisk-fail` (#189).
- **docs:** Refreshed from the code since 2026-10-30: README status line and golden table (arm64 media are registered), `docs/presentation.md` version and status (v0.39.0). Config keys, ports and shipping already matched the code (`fec_pin`, `boot_port`, `prefer_media_drivers = mlx5`, `-usb.img`).

## [v0.39.0] — 2026-11-04

### Added
- The FEC pin at boot (#186): `fec_pin = rs` on every golden writes RS to a ConnectX port whose NV next-boot value differs, with one warm reset. No link state is read.

### Changed
- BREAKING for what the boot may do: a golden's boot now writes the NIC's persistent FEC where it differs. The owner's choice on #186, reversing 2026-09-07's read-only boot.

### 2026-11-04
- **test:** `fecpin-ovmf`'s stick is a removable scsi-hd: OVMF missed the USB one, at a boot and after a warm reset (#188).
- **feat:** The FEC pin at boot (#186, the owner's choice, reversing the read-only boot of 2026-09-07): `fec_pin = rs` (`build-boot-agent.sh --fec-pin`, every golden) writes RS to a ConnectX port whose NV next-boot value differs, says which port, from what and why, and warm-resets once. No link state is read. `StormBootFecPin` (NV) is set before the write, so a card that loses the value costs one reset and a line on each boot after; `fec_pin = off` forgets it. A `fec =` stick wins.
- **test:** `connectx.rs` `pin_action` host tests; `tests/fecpin-ovmf.sh`, real warm resets and the NV variable with a pretend card (`STORMBOOTX_FEC_TEST`, refused by `build-golden.sh`), because QEMU has no ConnectX (#186).

## [v0.38.1] — 2026-11-04

### Fixed
- The ConnectX scan finds a card behind a root bridge whose buses do not start at 0 (#186).

### 2026-11-04
- **fix:** The ConnectX scan finds a card behind a root bridge whose buses do not start at 0 (#186): the R6415's EPYC has bridges at 00, 40, 80 and c0 and its ConnectX-4 Lx at 84:00.x, and `no ConnectX on the bus` came from every walk starting at bus 0. Each walk now starts at the bridge's first bus, from `Configuration()`; the shell's `pci` too.
- **feat:** `nic fec` prints `root bridge buses XX-YY: N function(s)` per bridge, so `no ConnectX` says what was looked at (#186).
- **test:** `connectx.rs` host tests on the R6415's shape, the descriptor table and a bridge loop; net-ovmf `pxb`, a second root bridge at bus 0x40 (#186).

## [v0.38.0] — 2026-11-04

### Added
- `boot/<golden>-usb.img` in every ISO golden (#185): a GPT + FAT32 stick, because a Dell R6415 (BIOS 1.12.2) refuses the hybrid ISO on a stick and over HTTP boot. `build-boot-agent.sh --fat 32`.

### Fixed
- The RAM-disk lines say `image`, not `ISO`: UEFI HTTP boot can mount either (#185).

### 2026-11-04
- **feat:** `boot/<golden>-usb.img` in every ISO golden (#185): a protective MBR, a GPT and one 64 MiB real FAT32 ESP (`build-boot-agent.sh --fat 32`) with the ISO's files, because a Dell R6415 (BIOS 1.12.2) refuses the hybrid ISO on a stick and over HTTP boot and boots this layout. The ISO and the FAT16 `-disk` goldens are unchanged.
- **fix:** The RAM-disk lines say `the downloaded image` and `the served image`, not ISO: UEFI HTTP boot can mount either (#185).
- **test:** `tests/usb-layout.sh`; `media-ovmf` boots the `-usb.img` as a USB stick; net-ovmf `httpimg` HTTP-boots it as `application/vnd.efi-img`; update-boots `fat32` takes a self-update and passes its trial on it (#185).
- **docs:** README: a Dell 14G needs the stick image, not the ISO (#185).

## [v0.37.0] — 2026-11-04

### Added
- `prefer_media_drivers = mlx5` (#131) and the `stormbootx-mlx5test` test golden, for stormnic-mlx5#1's boot on the Dell. The shipped media do not carry the driver.

### Changed
- A take-over is announced before its disconnect, says what is left on the handle, and says when a give-back left a NIC with no driver (#131).

### 2026-11-04
- **feat:** `prefer_media_drivers = mlx5` (#131): stormnic-mlx5 can take a ConnectX-4/4 Lx/5/6 from FlexBoot, by the same leaf-first disconnect and give-back as virtio. ConnectX-7 is left out: the driver does not claim it. Pinned at 66de545 and built only when named, never in the default set.
- **feat:** The `stormbootx-mlx5test` golden (#131): the rustnic medium plus stormnic-mlx5, both families, verbose, no `update =`, for stormnic-mlx5#1's boot on the Dell. Every other golden refuses the driver.
- **feat:** A take is announced before its disconnect, and `after the disconnect:` says what is left on the PCI handle (#131). A give-back the firmware does not accept now says `this NIC has no driver`, where it used to say `given back`. `prefer : <family>: no such NIC on this machine` when there is none.
- **test:** net-ovmf's `mlx5-giveback`, `mlx5-none` and `mlx5-absent` boots (#131); the test medium is in the sc-build command and `REPRO_MEDIA`.

## [v0.36.0] — 2026-11-03

### Added
- The engine's boot port (#183): `boot_port` (default 9089, `off`) asked first, `api_port` the fallback; `engine : reached …` says which; `StormBootEngine` hands it to the initramfs.

### 2026-11-03
- **feat:** The engine's boot port (#183, stormcos#374, stormblock#524): `boot_port` (default 9089, `off`) is asked first and `api_port` is the fallback, decided once per boot by the health read, so a new stick still boots from an engine with no boot port. `engine : reached <addr>:<port> (the boot port|api_port)` says which. The volatile `StormBootEngine = <addr>:<port>` hands it to the initramfs.
- **test:** `net-ovmf` `bootport` (every request on the boot port, `api_port` sees none), `bootport-silent`, `bootport-off`; `shipped` and `laptop-ovmf` (the real stormboot-serve) the fallback.

## [v0.35.1] — 2026-11-03

### Fixed
- `startup.nsh` starts one medium only: a stormbootx that returned is no longer followed by the next `fsN`'s (#180).
- The tests' exit trap never kills its own process group (#181).

### Changed
- stormbootx's last line on the screen names the build (#180).

### 2026-11-03
- **fix:** `startup.nsh` starts one medium only (#180). When a stormbootx returned, its `for` loop went on to the next `fsN`: on server7 the stick's v0.24.0 fell through, then a BMC's v0.10.0 CD started and fell through too. A shell with no `set -v` behaves as before.
- **feat:** stormbootx's last line on the screen names the build (#180): `stormbootx <version> (<commit>): handing over to the local disk's bootloader` or `…: returning to what started it (nothing booted)`. Clearing the panel removed its header, and a log's banner has scrolled off by then.
- **fix:** `tests/shell-ovmf.sh`, `tests/screen-ovmf.sh`, `tests/stick.sh`: the exit trap never `kill 0`s: with `qemu` unset that killed the job's whole process group, which the build VM reports as a lost job (#181, from #180's first version of the trap in shell-ovmf; the other two had the same pattern unreached).
- **test:** `tests/shell-ovmf.sh` `SECOND_CD=1` (a second medium mapped after the first) and `SCREEN_PNG=1`.

### 2026-10-30
- **docs:** refreshed from the code since 2026-10-23: CLAUDE.md's module map names `config::boot_from_ram_disk` (UEFI HTTP boot, #172) and the arm64 stick updater; README already carried v0.35.0's HTTP boot, arm64 disk and stick goldens (checked against `src/`, `deploy/build-golden.sh`). No promise of the docs found that the code does not keep.

### 2026-10-28
- **docs:** #166 withdrawn (the master, for the owner): an attached release ISO boots the release itself and its initramfs lays the system half (stormblock#442); the work plan says so. No code change.
- **docs:** #89: the work plan records server1's metal self-update (stormcentral's serial 2 = v0.29.0 to a canary, written by stormbootx-stick, trial passed); the firmware's own swap still waits on a newer promotion.

## [v0.35.0] — 2026-10-28

### Added
- UEFI HTTP boot of the medium's ISO (#172): `media : a RAM disk (UEFI HTTP boot)`, and the self-update leaves the RAM disk alone.
- `stormbootx-arm64-disk` golden: the arm64 medium on a USB stick (#172).
- `bin/stormbootx-stick-arm64` in the `stormbootx-stick` golden (#172).

### Changed
- `tests/net-ovmf.sh` `httpboot` (OVMF HTTP-boots the ISO; `tests/bootvar.py` writes the URI boot option); the sc-build command builds the arm64 disk golden.

### Fixed
- `stormbootx-stick` declares libc's `char` as `c_char`, so it builds for aarch64.

### 2026-10-28
- **feat:** UEFI HTTP boot of the medium's ISO (#172, the Orion O6N): an image loaded from a RAM disk prints `media : a RAM disk (UEFI HTTP boot)`, and the self-update declines it (the served ISO is what updates).
- **feat:** `stormbootx-arm64-disk` golden (#172): the arm64 medium on a 64 MiB GPT USB stick (`BOOTAA64.EFI`, `update =` the `stormbootx-arm64` boothelper).
- **feat:** `stormbootx-stick` for arm64 (#172): `bin/stormbootx-stick-arm64` (aarch64-unknown-linux-musl, linked with rust-lld) in the `stormbootx-stick` golden; it looks for `BOOTAA64.EFI` and its family is `stormbootx-arm64`.
- **test:** `tests/net-ovmf.sh` `httpboot`: OVMF HTTP-boots the ISO from a stub (a `Uri()` boot option written by `tests/bootvar.py`), and stormbootx runs off the RAM disk, claims, attaches and starts the payload.

## [v0.34.0] — 2026-10-22

### Added
- `maint` boots the maintenance image (#167, stormblock#497): the claim with `"image":"maint"`, never the media's fallback, attached only when the reply says `"image":"maint"`; a failed maint claim holds.

### Changed
- `tests/api-boots.sh` `apimaint`; `tests/laptop-ovmf.sh` `maint`; the stormboot-serve pin moves to stormblock v22.3.0.

### 2026-10-22
- **feat:** `maint` claims the maintenance image (#167, stormblock#497, v22.3.0): the usual claim with `"image":"maint"`, down the same names (DNS name, `default` by MAC, the tag); never the media's fallback; a reply without `"image":"maint"` is not attached; a failed maint claim holds. Taken before the intent, in a hold, or before the chain-load (a boot again). Was refused.
- **test:** `tests/api-boots.sh`: `maint` with no `boothost/maint` holds again; `apimaint`, the record's signed `maint` with the stub engine serving it, attaches the maintenance clone and starts its `BOOTX64.EFI`. `tests/laptop-ovmf.sh` `maint`: stormboot-serve answers with server7's own image, refused. The stormboot-serve pin moves to stormblock v22.3.0 (89846a6).

## [v0.33.1] — 2026-10-22

### Fixed
- The host the intent was answered for is one of the machine's names (#167), so a machine known by a MAC alias takes the engine record's commands before its claim.

### Changed
- `tests/laptop-ovmf.sh` boots the real `stormboot-serve`'s command record (`record`); the pin moves to stormblock v22.2.0.

### 2026-10-22
- **fix:** the host the intent was answered for is one of the machine's names (#167): a machine the engine knows by a MAC alias can take the command record's commands, which name the host, before its claim.
- **test:** `tests/laptop-ovmf.sh` `record`: the real `stormboot-serve`'s command record (stormblock#494, v22.2.0): a signed `hold` taken before the claim and reported done, then a `poweroff` read while holding. The stormboot-serve pin moves to v22.2.0 (10d3b46).
- **docs:** `docs/remote-control.md` (#167): console input dropped from stormbootx (master's decision: the API covers its own shell; the installer and the maintenance image carry their own); `maint` is what is left, after stormblock#494.

## [v0.33.0] — 2026-10-22

### Added
- stormbootx's own API on port 9180 of every leased NIC (#167): `/api/v1/status`, `/api/v1/inventory`, `/api/v1/log`, `POST /api/v1/command`.
- Signed commands (#167): `reboot`, `poweroff`, `boot-next`, `install`, `local`, `retry`, `hold`, `inventory`, `format <serial>` (fast wipe), `maint` (refused until served); Ed25519 by stormcentral's release key or the media's `command_key =`; a non-volatile replay floor; the engine's host record as the fallback (stormblock#494).
- A failed network boot holds with its API up (`hold =`, `hold_retry =`; the goldens 120 s; nothing local that boots: until a command).
- The claim's `agent` names `api_port`.

### Documentation
- README *The API, commands and the hold*; `docs/remote-control.md` phase 1 as built.

### 2026-10-22
- **feat:** stormbootx's own API (#167, the owner: "more important to have api control"). HTTP on port 9180 of every leased NIC (`api =`), from the moment the stack is up until the image's bootloader starts: `GET /api/v1/status`, `/api/v1/inventory`, `/api/v1/log` (every console line, `netlog` keeps them), and `POST /api/v1/command`. Served from every poll of the stack; `src/api.rs`, the sockets in `net.rs`.
- **feat:** signed commands (#167): `reboot`, `poweroff`, `boot-next NNNN`, `install`, `local`, `retry`, `hold`, `inventory`, `format <serial>` (the fast wipe: the drive's first and last MiB; never the boot medium) and `maint` (refused until baremetalservices' image is served). Ed25519 over `stormbootx-command v1\n<host>\n<id>\n<command>\n<args>\n<issued>\n`, by stormcentral's release key or the media's `command_key =` (the master's decision); the host one of the machine's names; the id above `StormBootCommandId` (non-volatile), raised before the command runs. The engine's host record carries the same object (stormblock#494): read before the intent and while holding, reported with `…/command/done`. `src/command.rs` (core + alloc, 8 host tests).
- **feat:** a failed network boot holds with its API up (#167) for `hold =` seconds (`forever`, `off`; `hold_retry =` minutes boots again; install-config.yaml's `stormbootx_hold:`), then falls through as before; nothing local that boots holds until a command. The binary's default is off; the goldens write `hold = 120`. `build-boot-agent.sh --hold`, `--command-key`.
- **feat:** the claim's `agent` names `"api_port"`.
- **test:** `tests/api-boots.sh`, sourced by `net-ovmf.sh`: two boots driven from the host through slirp.
- **docs:** README *The API, commands and the hold*; `docs/remote-control.md` phase 1 as built.

## [v0.32.0] — 2026-10-21

### Added
- The inventory says everything the firmware can (#167, `"v":2`): every drive's bus, model, serial, firmware, WWN, size, sector sizes, media and partitions (an ESP's `\EFI` directories), the drive count, each NIC's MTU, SMBIOS system, board and firmware, CPU and memory always; a console line per drive.
- A `timing :` line before each boot's result (#168).

### Changed
- Two seconds off every boot before the claim (#168): stormbootx ARPs the next hops itself, past smoltcp's one-request-a-second limit.
- A parked ConnectX cap9 lock is taken after 50 ms, not 2 s (#99): ~4 s on the Dell.

### Documentation
- `docs/remote-control.md` (#167).

### 2026-10-21
- **perf:** two seconds off every boot, before the claim (#168). smoltcp sends one ARP request a second per interface and silences a socket for a second while its neighbour is unknown. So the reverse-DNS lookup after the engine and the NTP exchange after it each waited a whole second, on the Dell, the X9 blades and pve. Once a NIC holds a lease, stormbootx sends its own ARP requests for the router and the lease's DNS and NTP servers, and for each connection's or datagram's next hop before its first packet. smoltcp caches the replies. `dnsname::{next_hop, arp_request, addresses}` (core-only, host-tested).
- **perf:** a ConnectX-4/5 cap9 lock parked by the Mellanox UEFI driver is recognised after 50 ms of the same ticket, not 2 s (#99). That was ~4 s a boot on the Dell. A value that moves still gets the full wait.
- **feat:** a `timing :` line before each boot's result (#168): the time each step took (`nic fec`, `drivers`, `nics`, `lease+engine`, `name`, `intent`, `claim`, `clock`, `attach` or `fall-through`) and the total, so a metal boot says where its seconds go. `src/profile.rs`.
- **feat:** the inventory says everything the firmware can (#167, `"v":2`), for a machine whose BMC answers nothing (server8). Every disk with a BlockIO, counted (`disk_count`), with its bus, device path, model, serial, firmware revision, WWN, size, logical and physical sector size, media (`ssd`, `hdd`, `nvme`) and partition table: the GPT's entries by kind, size and name, an ESP's directories under `\EFI` (the installs on it), else an MBR's entries. From `EFI_DISK_INFO` (ATA IDENTIFY, SCSI/USB INQUIRY, NVMe Identify Namespace), NVMe pass-thru Identify Controller, `EFI_SCSI_IO` VPD pages 0x80/0x83/0xB1 and the disk's first blocks, all read-only; every mass-storage controller is connected first, so a drive fast boot left unconnected is counted. Each NIC's MTU. SMBIOS's system (vendor, product, serial, UUID), board and firmware (vendor, version, date); CPU and memory now always, not only with no BMC (this supersedes #20's option 2). The console prints a line per drive and its partitions, so the list also reaches the log collector (#162). `esp::partitions` walks the GPT for it (and `espprobe` prints it under OVMF). net-ovmf's shipped boot has an NVMe, a SATA and a SCSI drive and must report each.
- **docs:** `docs/remote-control.md` (#167): stormbootx as the front end of a machine with no working BMC. The fuller inventory first, then signed commands beside the intent (`reboot`, `poweroff`, `boot-next`, `maint`, `hold`, …), console input, and the controls in stormcentral and the laptop app; who does what.

## [v0.31.1] — 2026-10-21

### Fixed
- A key stated in `\stormboot\local.conf` is reported as from `local.conf`, not `stormboot.conf`: `syslog`, `ntp`, `name`/`tag`, `esp`, `local_when_bootable`, `nic_verbose` and the portal's source (#164).

### Added
- `tests/laptop-ovmf.sh` and `scripts/build-stormboot-serve.sh` (#164): the `stormbootx` golden as the laptop app makes it, booted against stormblock's real `stormboot-serve`.

### Documentation
- README "Booting from a laptop" (#164).

## [v0.31.0] — 2026-10-21

### Changed
- Several NVMe reads in flight (#100): up to 8 commands per BlockIO read; `nvme_depth` in `stormboot.conf`. Under OVMF against a stub target answering in 0.5–2 ms, 122 MiB/s against 42 MiB/s one at a time.

### Added
- The MTU comes from DHCP option 26, within what each NIC's SNP carries (#165).

### Fixed
- The boot panel's DHCP step showed the MTU plus the Ethernet header.

### 2026-10-21
- **perf:** several NVMe reads in flight (#100). `Namespace::read` (`crates/nvme-tcp-initiator`) keeps up to 8 commands in flight (`QUEUE_DEPTH`, fewer when the I/O queue holds fewer), matching C2HData and responses to their command by CCCID in any order, and returns once all are done; a failed command is reported after the rest finish, so the queue is clean for the next call. One command at a time held the Dell to 46–80 MiB/s on 25 GbE; stormuefi reads the kernel and initramfs in 1 MiB calls, now eight 128 KiB commands at once against stormblock. Writes stay one at a time. `nvme_depth = N` (1–8) in `stormboot.conf` lowers it; `1` is the old behaviour. The attach line says it: `transfer : 128 KiB per command, 8 in flight (…)`. `complete` now also skips a C2HData PDU of another command. Host tests: a controller that holds reads and answers them newest first, and a failed read mid-flight. net-ovmf's NVMe stub answers reads from worker threads after 0.5–2 ms, out of order, and logs the most it held at once; the shipped boot must reach 2, the new `depth1` boot must never.
- **feat:** the MTU comes from DHCP option 26 (#165). DHCP now asks for option 26, and once a NIC holds a lease it runs at what the lease offers (1500 with no offer), capped at its SNP's `MaxPacketSize`; smoltcp's TCP MSS follows it, and the `transfer` line's `path MTU` is that figure. The lease line names it and why: `nic 0: leased … mtu 9000 (DHCP option 26)`, or `mtu 1500 (DHCP offers 9000; the SNP of <driver> carries at most 1500, and EFI_SIMPLE_NETWORK has no call to raise it)`. `EFI_SIMPLE_NETWORK` cannot change an MTU, so a 9000 network needs a driver that carries 9000: the Dell's ConnectX-4 Lx runs Mellanox's own driver at 1500, and the stormnic drivers are fixed at 1500 until their jumbo issues land. The NVMe/TCP transfer size stays the controller's MDTS (#6). `dnsname::{interface_mtu, link_mtu}` (core-only, host-tested).
- **fix:** the boot panel's DHCP step showed the MTU plus the Ethernet header (`MTU 1514`); it shows the link MTU.

## [v0.30.0] — 2026-10-21

### Added
- The boot's log goes over the network (#162): see 2026-10-21 below.

### 2026-10-21
- **feat:** the boot's log goes over the network (#162). A BMC's serial-over-LAN that dies mid-boot (server8, stormblock#476) no longer loses what stormbootx printed. Every console line, from the banner on, including the media's NIC drivers' (`src/netlog.rs`: tapped in the boot panel's `ConOut`, or a `ConOut` of its own when there is no panel, taken out again before the image returns), is kept while no NIC holds a lease and then sent as a stormcast frame (`src/logwire.rs`, core-only and host-tested against stormcast's `docs/wire.md`: RFC 5424, `local0`, APP-NAME `stormbootx`, severity from the line) to the group `239.255.42.1:5514` (TTL 4) on every leased NIC, and to a unicast collector when one is named: `syslog =` in `stormboot.conf` (`build-boot-agent.sh --syslog`), else `syslog:` in the media's `install-config.yaml`; `off` sends nothing. Sent once the name is known, after the claim, before the chain-load, before a self-update resets and on the fall-through. HOSTNAME is the claimed host, the DNS name or stated tag, else `mac-<hex>`; TIMESTAMP is real once NTP set the clock, else `-`. The goldens name `syslog = stormcentral.g8.lo:5514`. `net::udp_send` sends datagrams with no answer. net-ovmf: a collector stub and the NIC's pcap (`filter-dump`) must hold the frames (the shipped boot by `syslog =`, `jitter` by `install-config.yaml`, `intent` with `off` none).

## [v0.29.1] — 2026-10-21

### Fixed
- `stormbootx-stick` no longer leaves a stick alone because it names no `update =` (#161). server1's stick (a v0.27.0 exe swapped in by hand, no `update =`, `version =` or `media =`) read `stormbootx 0.0.0 (commit ?), media ?, serial 0` and `left alone`, so it never took the promoted v0.29.0. With no `update =` and no `--update`, the stick now asks its family's boothelper under `--boothelpers` (default `http://stormcentral.g8.lo/api/v1/boothelpers`, as the goldens' `update =`): `stormbootx-rustnic` for `media = rustnic …` or, with no `media =`, a stick carrying NIC drivers; `stormbootx` for `media = fw` or none. A stick with no `version =` was already 0.0.0 and serial 0, older than any release; the `read` line now says so. Only `update = off` pins a stick. `tests/stick.sh`: `nourl` (server1's stick takes stormbootx-rustnic's serial 2 and the release's `stormboot.conf`, `update =` and all), `nourl-fw`, `nourl-media`, `nourl-given`.
- A claim the engine is slow to answer waits for it (#157): see 2026-10-17 below.

### 2026-10-17
- **docs:** #158 (pvetest1/2's claims at 17:39Z ending as `no HTTP status line`) is #157: those boots ran v0.29.0, before its fix, and the console's timings put the end of the read 30.0 s after the claim, v0.29.0's budget, not ~10 s. The fix ships with the next release.
- **fix:** a claim the engine is slow to answer no longer falls through as `no HTTP status line` (#157). On 12.33's parallel installs (2026-10-17) pvetest1 and pvetest2 each sat the socket's whole 30 s on their first claim, then `TcpSocket::read_to_end` returned the empty buffer of that timeout as a whole response. The fall-through and reboot cost ~45 s an install, and the second claim answered in 2 s. `read_to_end` now says which it was (`no reply within N s (the request was sent)`, `the reply stopped after N bytes`, `the connection closed (STATE) with no reply after N s`); a claim waits 90 s (`CLAIM_SECS`; a retry mints another clone), printing `waiting for the reply (N s)` every 10 s. net-ovmf's `slowclaim` boot: the stub holds the claim 40 s and the boot must wait and boot.
- **docs:** README, CLAUDE.md and the deck refreshed from the code since 2026-10-09: the build runs on a fresh build VM, not dev.g8.lo (#137); Status is v0.29.0 with the freeze and the master's 2026-10-17 promotion; open-issue tables list #138, #143, #154; stormblock#204 and stormcos#35 shown as closed (#135). Every `stormboot.conf` key in the code (`ui`, `local_boot`, `esp`, `rng`, …) is in the README's table; no doc promise found that the code does not keep.

### 2026-10-15
- **docs:** #92 handed off: stormcentral#459 is closed (a canary-only promotion needs a pve boot alone), and the promotion of v0.29.0's rustnic golden, canary server1 first, is the master's step on 2026-10-17. Nothing in this repo changes for it.
- **test:** the OVMF tests no longer stall before stormbootx starts (#124). net-ovmf's `nolease` boot ran its whole 240 s with nothing on serial on the first attempt of most full builds since 2026-10-13. It was read as a hang in PEI, but the console printed only its first 90 lines, which the debug port's PEI lines fill. A watch for the stall (stormbootx's banner not on serial after `START_LIMIT`, 60 s) caught one in screen-ovmf and printed the debug port's tail: OVMF in DXE looping ATAPI PACKET commands at q35's emulated ATA CD (`-cdrom`), QEMU at 96% CPU. net-ovmf, screen-ovmf and media-ovmf now attach the ISO as a `scsi-cd` on virtio-scsi with a bootindex, as shell-ovmf always has, and it never stalled. The watch stays: a stall prints the debug port's last 40 lines and what the guest (monitor) and the host (QEMU's threads, load, memory) are doing, and the boot is started once more; a second stall fails. A failing boot also prints the debug port's tail, and the cleanup survives a QEMU that died (it segfaulted once under the monitor). `tests/screen.py hmp SOCK CMD` prints a monitor command's output.

## [v0.29.0] — 2026-10-14

### Added
- `stormbootx-stick` (#151, stormcos#589): a static musl Linux binary with which a running node updates its own boot stick, no hands. It finds the stick (removable or USB, both markers on its ESP; never a disk that is mounted, held, or carries a stormblock slab), reads its `stormboot.conf`, `local.conf` and `state`, verifies stormcentral's signed manifest before parsing it, decides with the medium's own rules, and applies the update exactly as the self-update does (`*.new` read back, the trial in `state`, the bootloader swapped last, put back on failure, `name =`/`tag =` kept in `local.conf`). One line per step, `--dry-run`, and `/run/stormbootx-stick/status.json`. It shares `src/manifest.rs` and `src/sha256.rs` (and the release keys) by path; `config::field` moved there as `manifest::conf_field` so both read the media alike. New golden `stormbootx-stick` (`deploy/build-golden.sh stormbootx-stick`), and `tests/stick.sh` in the sc-build command.

## [v0.28.2] — 2026-10-14

### Fixed
- The ISO goldens are the same bytes on every machine too (#130). v0.28.1's `.img` golden equalled an sc-build rebuild, but its two ISOs did not: Rock Ridge recorded the build user's uid (stormcentral's builder vs sc-build's `stormbuild`). xorriso now writes `-r` (owner and group 0, readable modes), the staged files' modes are fixed, and `build-boot-agent.sh` exports `TZ=UTC` (FAT and ISO 9660 dates are local time). `tests/repro.sh`'s second media build runs as another machine's would: umask 077, `TZ=Asia/Tokyo` and, through `unshare -r`, another uid; without `-r` it reports the ISOs' uid bytes (`353 3` against `0 0`).

## [v0.28.1] — 2026-10-14

### Fixed
- The media goldens are bit-reproducible (#130): one commit builds the same `.iso`/`.img` bytes wherever and whenever it is built, so a rebuild can be checked against a sealed golden. `build-boot-agent.sh` stages every file at `SOURCE_DATE_EPOCH` (the commit's time unless set) and copies it with `mcopy -m`, gives `mkfs.fat` a volume ID from the medium's contents (`-i`, and `--invariant` where dosfstools has it), writes the GPT's disk and partition GUIDs from the same seed (`label-id`/`uuid`), and lets xorriso take its dates, UUID and hybrid GPT from `SOURCE_DATE_EPOCH`. `build-nic-drivers.sh` builds the stormnic drivers with their checkout, target dir and `CARGO_HOME` remapped and `/Brepro` `/DEBUG:NONE`, as stormbootx's own build has since #53. `tests/repro.sh` with `REPRO_MEDIA=<goldens>` builds each golden in two clones at different paths and requires every file the same; the sc-build command runs it for the four x86 media goldens.

## [v0.28.0] — 2026-10-14

### Added
- A clean boot screen (#144). On a machine with a screen, stormbootx clears it and draws one panel, redrawn in place: a header (version, the machine's name, vendor/model/serial, the time and whether NTP set it), the boot's eight steps (firmware handoff, NIC up, DHCP, forge reached, boot intent, claim, image loaded, handoff), each with a state and a time, the current one highlighted, a bar with MiB read and MiB/s while the bootloader reads the image, and on a fall-through the reason in red with what happens next. Every log line still goes to the serial console as before, and to a details screen behind F2. New `src/ui.rs` puts its own `EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL` in the system table's `ConOut` and hands the screen back before the network console, a local disk's bootloader, and any return to the firmware. `ui = log` in `stormboot.conf` keeps the scrolling console. New `tests/screen-ovmf.sh` and `tests/screen.py` check it through QEMU monitor screendumps (header bar, a red failed step, F2 and Esc, no panel text in the serial log); with `SCREEN_PNG=1` it and net-ovmf's `shipped` boot print the screens as base64 PNG lines.

## [v0.27.0] — 2026-10-14

### Fixed
- The self-update looks up a named `update =` host at the lease's DNS server (#148). `selfupdate::try_update` read the lease straight after `net::up`, before any NIC held one, so every medium whose `update =` names a host and whose `stormboot.conf` has no `dns =` printed `update : no DNS server to look up … (none in the lease, no dns =)` and never fetched a manifest: no stick has self-updated. New `net::wait_lease` waits up to 30 s for DHCP (with #88's progress line) before a name is looked up. `tests/update-boots.sh`'s new `named` boot requires the lease's DNS server to be asked.

## [v0.26.0] — 2026-10-14

### Fixed
- The fall-through starts the local disk's `\EFI\BOOT\BOOTX64.EFI` itself (#145, P0, stormblock#449). On server1 (X9, Aptio) stormbootx is not a boot option: the EFI Shell starts it from the stick's `startup.nsh`, so a `local` intent returned to the shell, which started stormbootx again, and the installed disk never booted. `blockio::boot_local` takes the disk `auto` would find (whole, non-removable, not the boot media, a GPT ESP carrying the bootloader), loads it through the firmware's FAT, else from `esp.rs`'s read (`esp =` applies), and starts it; only if nothing starts, or it returns, does stormbootx return `ABORTED` as before. `local_boot = firmware` in `stormboot.conf` keeps the old return. `tests/shell-ovmf.sh` gains `LOCAL_EFI=FILE` (the shell on a USB stick, a fixed disk with FILE as its bootloader), and the sc-build command boots it from the old EDK shell with tcp4probe as the installed disk's bootloader.

## [v0.25.0] — 2026-10-13

### Added
- the `stormbootx-arm64` golden (#84, the owner's choice of a separate boot helper): `deploy/build-golden.sh stormbootx-arm64` builds the agent for `aarch64-unknown-uefi` and writes `bin/stormbootx.efi`, `boot/stormbootx-arm64.iso` (the fw medium with `\EFI\BOOT\BOOTAA64.EFI`, `\stormboot\` and `startup.nsh`), `media/` and `media.files`, with `update =` naming its own boothelper. It carries no NIC drivers (the stormnic drivers are x86). `build-boot-agent.sh --arch arm64` lays the binary down as `BOOTAA64.EFI`, writes a `startup.nsh` that looks for it, and refuses a `--binary` whose PE machine is not the architecture's. `tests/iso-layout.sh` takes `EFI_NAME=BOOTAA64.EFI`. Until stormcentral#604 the aarch64 std is added with rustup when the toolchain lacks it.
- stormbootx compiles for `aarch64-unknown-uefi` (#84). The three TSC reads (`net.rs`'s clock, `blockio.rs`'s read timing, `snpwatch.rs`'s hang watch) go through `entropy::ticks()`, the TSC on x86_64 and CNTVCT_EL0 on aarch64, still calibrated against `Stall`. The bootloader path is the architecture's removable-media path: `espboot::BOOTLOADER`/`BOOTLOADER16`, `manifest::BOOTLOADER` and the self-update's `BOOT_PATH` are `\EFI\BOOT\BOOTAA64.EFI` on arm64, so an arm64 medium chain-loads the attached image's `BOOTAA64.EFI` and takes only a manifest that carries one. x86 behaviour is unchanged.
- every claim carries the firmware inventory (#4, #20): each NIC's firmware MAC, link and the driver that bound it (`media_driver` for a stormnic one off the media), PCI location and ID; every mass-storage controller (PCI class 01) and its driver; every whole BlockIO disk, the boot medium marked; and, with no BMC (no SMBIOS Type 38/42), CPU and memory from SMBIOS Types 4 and 17. Sent as `"inventory"` beside `"agent"`; stormblock#177 keeps it in the host's last-claim record. Collected once, before anything is attached; the console says `inventory : …`. New `src/inventory.rs` (core-only, host-tested: SMBIOS parse, JSON, cut to 15 KiB under the engine's 16 KiB) and `src/hardware.rs`; `smbios::table_bytes`, `drivers::pci_info`/`pci_functions`, `snpwatch::pci_driver`, `net::nic_summary`, `blockio::is_published`. `tests/net-ovmf.sh` requires it in the claim, and its stub checks it is what the engine keeps.
- a bootloader the bridge starts can open the other files on its ESP (#42). `src/espfs.rs` is a read-only `EFI_SIMPLE_FILE_SYSTEM`/`EFI_FILE_PROTOCOL` over `esp.rs`: Open (absolute and relative), Read (files at any position, directory listings with `.` and `..`, `BUFFER_TOO_SMALL` without losing an entry), Get/SetPosition, GetInfo (`FileInfo`, `FileSystemInfo`, the volume label); Write, SetInfo and opens for writing answer `WRITE_PROTECTED`, Delete warns. `blockio::bridge_boot` installs it on the ESP's partition handle after disconnecting the firmware's FAT (or on a new handle with that path) and loads `BOOTX64.EFI` under it, so it is the image's `DeviceHandle`; `blockio::withdraw` takes it back first. `esp.rs` gains `open_dir`/`next_entry`, `read_at` with a cluster hint, `lookup_in`, entry attributes and times and the volume label, with host tests on every FAT variant. espprobe installs it before starting the payload, and tcp4probe reports what its own boot volume serves (`boot fs :` lines); `tests/esp-ovmf.sh` requires them, and `tests/net-ovmf.sh`'s new `bridge` boot (`build-boot-agent.sh --esp stormbootx`) requires the same of the NVMe-attached image. net-ovmf gains `NET_ONLY=<boot>`, says how each boot ended, and prints a failing boot's serial console.

### Fixed
- the NIC FEC step can no longer hold the boot (#138, P0). The R230 (C2NR0Q2) sat after `02:00.0 … port 2` for 10 min, twice, and never claimed: the ConnectX-4 Lx's second function (02:00.1) was never reported. Every wait in `mlxfec` was bounded by a try count, not time, and each try is several config cycles plus window accesses, so a slow or contended cap9 stretched "bounded" without limit; the ICMD go-bit timeout counted only its stalls. The step now runs on a real-time budget (15 s reading, 60 s for a `fec =` write), checked in every wait: the function being read gives up with `gave up after N s: the FEC step's 15.0 s budget is spent — left as is`, any not yet read are named and skipped, and a release still runs after the budget is spent. The ICMD timeout is real time. A function over 1 s prints how long it took and how much of it was spent waiting for cap9, and the cap9 line says whether the held value sat still (parked) or kept changing (a live holder), which the next hung boot needs to tell the two apart.
- the FEC report knows a ConnectX-3 (#25). A ConnectX-3 or -3 Pro (15b3:1003/1007, the X9 blades' 10/40G card) was "not a ConnectX physical function this code knows", followed by "no ConnectX on the bus"; it now says `ConnectX-3 (15b3:1003): no FEC to report (10/40G, no RS-FEC)`, and "no ConnectX on the bus" is printed only when no Mellanox function was seen. New core-only `src/connectx.rs` (the id tables, from `mlxfec::KNOWN`, with host tests).
- `stormbootx.efi` is the same bytes wherever it is built (#53). One commit gave two digests in two goldens: lld-link wrote the link time into the PE `TimeDateStamp` and a PDB-derived CodeView GUID into a debug record, and a panic string carried the `uefi` crate's source path under `CARGO_HOME`. New `build.rs` links every UEFI binary with `/Brepro` and `/DEBUG:NONE`; new `scripts/cargo-repro.sh` remaps the checkout, target dir and `CARGO_HOME` (`--remap-path-prefix`), and `deploy/build-golden.sh` and `build-boot-agent.sh` build through it. New `tests/repro.sh` builds from two paths with two `CARGO_HOME`s and requires identical bytes; it is in the sc-build command.
- the golden media name no fallback namespace (#36). `fallback = none` in `stormboot.conf` (`build-boot-agent.sh --no-fallback`) makes a boot that no claim gives an image fall straight through to the local disk, with nothing attached, and say so (`fallback : none …`, `no network boot: no claim gave this machine an image, and the media names no fallback`). Every golden writes it, and `build-golden.sh` refuses a media tree that names `nqn`/`nsid`. Before this, every golden carried the script's default `nqn.2026-09.lo.g16:stormcos` nsid 2, a 32 MB namespace with no ESP on forge, so every unnamed boot attached it and fell through anyway. With no attach coming, a medium on self-update trial counts the engine's answer as good. Media without the key keep the old fallback. `tests/net-ovmf.sh`'s `release` boot is built that way.
- `esp.rs` reads a FAT32-labelled ESP whose cluster count says FAT16 as FAT32, as Linux does (`BPB_FATSz16 == 0` decides). pvetest1's 11.53 ESP (`mkfs.fat -F 32`, 16,384 clusters at 4096-byte sectors) was refused as `a FAT12/16 with no root directory`, so the #37 bridge was stricter than Linux. New host test `fat32_with_a_fat16_cluster_count` (#67).
- clippy's three lints in `crates/nvme-tcp-initiator` (`is_multiple_of`, `RangeInclusive::contains`) (#140).

### Changed
- the sc-build command builds the `stormbootx-arm64` golden and checks its ISO with `EFI_NAME=BOOTAA64.EFI tests/iso-layout.sh` (#84); CLAUDE.md work plan: #84 built and checked (sc-build of a291da0), the AAVMF boot and the golden's registration wait on stormcentral#604.
- removed the old sbregistry `/v1/clones/claim` path (#17): `registry::claim`/`registry::existing` and `main.rs`'s `USE_REGISTRY`, `REGISTRY_IP`/`PORT`/`HOST` and `GOLDEN`. It was compiled out since the boothost claim replaced it, sent no credential, and spoke plain HTTP to a node registry moving to TLS with auth (stormcos#355). No behaviour changes: every boot already claimed the engine's `boothost/<name>`.
- the NVMe/TCP initiator is its own crate, `crates/nvme-tcp-initiator` (#10), for stormboot4bios to link instead of a third copy: `no_std` + `alloc`, no dependencies, generic over a `Transport` (`send_all`, `recv_exact`, `link_mtu`) and a `Platform` (`connect`, `stall_ms`). The wire code is `src/nvme.rs`'s, moved unchanged; `src/nvme.rs` is now the UEFI end (`net::TcpSocket`, which gains `read_into`, and `boot::stall`). The repository is a Cargo workspace, and `cargo test -p nvme-tcp-initiator` (in the sc-build command) runs host tests against an in-memory controller that refuses a command without PSDT=01b and an admin command before CC.EN.

### Documentation
- #14 closed: the short, medium and long test containers are glennswest/stormbootx-test v0.1.0 (passing under `sc-build test/check.sh`); CLAUDE.md work plan and README status table updated. Its runner run, node-engine boot and golden-ISO boots are stormbootx-test#4, #2, #3.
- README: the `stormbootx-arm64` golden in the golden table, how the arm64 boot helper works and what it waits on (stormcentral#604); CLAUDE.md names it in `build-golden.sh`'s list (#84).
- CLAUDE.md work plan: #14's suites move to the new `stormbootx-test` repo (stormcentral#601; spawned 2026-10-09, its #1 carries them).
- CLAUDE.md work plan: #93's metal boots not run yet (no hardware console has carried an install-config.yaml); handed off to the master.
- CLAUDE.md work plan: #107 still unbooted on 2026-10-09 (server3's console that day is v0.12.0 media); handed off as shipped in v0.23.0+'s rustnic golden, the blade boot is the master's.
- refreshed from the code since 2026-10-02. README: the sc-build command builds stormnic-virtio and runs net-ovmf's virtio boots (as CLAUDE.md's); net-ovmf's boots listed (was "twice"); `build-nic-drivers.sh` builds ixgbe, mlx4 and virtio by default and the `nic-drivers` golden carries all three; every `build-boot-agent.sh` flag named; `cargo test -p nvme-tcp-initiator` is the one host `cargo test`; stormboot4bios links the initiator crate (#10 done); #37's "which reader" answered (the X9's own FAT loads the FAT16 4K ESP); status v0.24.0 with eight fixes awaiting v0.25.0 (#128) and a current open-issue table; component kinds (`nic-drivers` tree, `-disk` goldens unregistered, stormcentral#190). docs/presentation.md: inventory, the initiator crate, espfs, self-update, install-config and the newer conf keys; ten host suites with current counts plus repro and update-ovmf; three Rust drivers; the planned table and status. CLAUDE.md work plan (#129): #37, #46 and #2 closed, #33 points at #37's answer, #74 behind stormnic-realtek#1 at P3. `build-golden.sh`'s header names stormnic-virtio on the rustnic media.
- CLAUDE.md work plan: #84 (arm64 media) waits on the owner (separate boot helper or same media) and on stormcentral#604 (aarch64 toolchain and QEMU on the build template).
- CLAUDE.md work plan: #17 closed (sc-build of fd7c370 passing).
- CLAUDE.md work plan: #25 closed (sc-build of 3be647a passing).
- CLAUDE.md work plan: #4 closed (sc-build of 80dc3a8 passing).
- CLAUDE.md work plan: #10 closed (sc-build of e5407fa passing; no read-throughput change).
- CLAUDE.md work plan: #42 closed (sc-build of 9d6554e passing); #124 filed for net-ovmf's intermittent `nolease` PEI hang.
- CLAUDE.md work plan: #53 closed (sc-build of 123528a passing).
- CLAUDE.md work plan: #36 closed (sc-build of b2f6517 passing).
- CLAUDE.md work plan: #80/#102 closed; v0.24.0 goldens.
- CLAUDE.md work plan: #67 closed (sc-build of 71ed9fb passing).

## [v0.24.0] — 2026-10-08

### Added
- `nic_verbose = true` in `stormboot.conf` (`build-boot-agent.sh --nic-verbose`) turns on every stormnic driver's full bring-up trace (#80, #102). stormbootx sets the volatile `StormnicVerbose` variable (stormnic GUID `ce1479a2-…`, `BOOTSERVICE_ACCESS`, `01`) before it loads `\stormboot\drivers`, and says so. One already set from the EFI shell is left alone and named. No golden sets it. The mlx4 speed/autoneg keys the issue also asked for are dropped: the blades' ConnectX-3 firmware can't force a speed (stormnic-mlx4#20). `tests/net-ovmf.sh`'s `virtio-verbose` boot requires the driver's trace with the key; the quiet `virtio` boot must not print it.

### Fixed
- a refused install-config chunk now says the firmware's volatile variable store is full, how many bytes fit and the size this firmware takes (`install cfg : NOT HANDED DOWN: …`), so a node that booted without its config is visible (#93).

### Changed
- under OVMF every install-config size up to storminstall's 256 KiB cap hands down and reassembles (64/128/192/256 KiB; 342 chunks at 256), so `tests/net-ovmf.sh` now requires it (#93).
- `tests/net-ovmf.sh` hands down 64, 128, 192 and 256 KiB `install-config.yaml` files and reports which ones OVMF's volatile variable store takes; a refused one must be handed down not at all (#93).

### Documentation
- CLAUDE.md: render the deck with `< /dev/null`; on build VMs marp-cli read the piped stdin as a second markdown (#112).
- `StormBootClock` has a reader: stormblock's initramfs skips its own NTP step after `synced` (stormblock#253); README, CLAUDE.md, `clock.rs` and `handoff.rs` said stormcos#213. `docs/presentation.md`'s relationships slide says `group: boot` (the project's group, as `stormcentral check` prints it), and names the component kinds (`media`, `tree`) (#82).
- CLAUDE.md work plan: #89's metal run waits on #92 (a promotion newer than the stick); #92 and stormcentral#459 told to promote v0.23.1.
- README: the variable store is the install-config's real limit; OVMF's takes 256 KiB, and what a full store prints (#93).
- CLAUDE.md work plan: #96 closed; v0.23.1 goldens.
- CLAUDE.md work plan: #69, #70, #71 and #73 wait on their paused stormnic repos' first issues (P3, owner 2026-10-07); #72 (ice) waits on #71.

## [v0.23.1] — 2026-10-08

### Fixed
- the self-update never takes an older release than the running binary (#96). A signed manifest whose `version` is older (semver, `-pre`/`+build` ignored) than `CARGO_PKG_VERSION` is declined with `update : current (running vX; serial N offers vY, which is older); not taken`, and its serial becomes the medium's floor (`min`), so the next promotion is still judged. Before, the serial alone decided, and a v0.15.0 stick would have rewritten itself to stormcentral's serial 1 = v0.14.0 on its first boot. `downgrade true` in the manifest allows a deliberate rollback. `manifest::{version_ok, semver}` and the `downgrade` key, with host tests. `tests/update-boots.sh` boots stormcentral's real serial-1 manifest twice: declined as older, then "declined here before". Test releases now carry the running version with a `-test` suffix.

### Documentation
- CLAUDE.md work plan: #107 is the master's blade boot (v0.23.0's rustnic golden named on the issue).
- CLAUDE.md work plan: v0.23.0 goldens (#108).

## [v0.23.0] — 2026-10-07

### Added
- stormnic-virtio on the rustnic media, taking VMs' virtio-net NICs from OVMF's VirtioNetDxe (#108, #106, #75). `build-nic-drivers.sh` pins stormnic-virtio 1a04808 (v0.1.0) in the default `STORMNIC_DRIVERS`, so the nic-drivers and rustnic goldens carry `stormnic-virtio.efi` (label `virtio@1a04808`). New `stormboot.conf` key `prefer_media_drivers = virtio` (`build-boot-agent.sh --prefer-media-drivers`, set on the rustnic media only). After the media drivers start, `drivers::take_over` disconnects the firmware's driver tree from each virtio-net function (1af4:1041, 1af4:1000), leaf first, in up to three passes, judged by the `BY_DRIVER` opens left on its PciIo. It then connects the function naming only stormnic-virtio, and gives it back to the firmware's driver if ours does not bind. One console line per NIC. Without the key the platform's drivers still win. `tests/net-ovmf.sh` boots three more times with `VIRTIO_EFI` set: takeover of a transitional and a modern-only NIC with the claim and attach over stormnic-virtio, and the firmware keeping the NIC without the key.

### Changed
- `tests/media-ovmf.sh` takes `NIC=virtio` (one virtio-net NIC; otherwise none, as before), so the rustnic golden's own ISO shows stormnic-virtio taking the NIC (#108, #109: the check ran with no NIC, so there was nothing to take).
- rustnic media pins stormnic-mlx4 v0.2.5 (04e7d2c) (#104; asked for in the issue's comment, superseding v0.2.4 32083cd): per-port module EEPROM, PTYS and forced-speed diagnostics (stormnic-mlx4#17), and a quiet console with the full trace behind `StormnicVerbose` (stormnic-mlx4#16). Media label `rustnic ixgbe@728b328 mlx4@04e7d2c`.
- rustnic media pins stormnic-ixgbe 728b328 (#101; asked for in the issue's last comment, superseding 38d6f0c, ed9b719, b240082 and 32c0bfc): a quiet console, one line per NIC with link-down diagnostics (stormnic-ixgbe#22, #26), the X540/X552/X550/X553 simulation-only warnings (#17, #23), and the DMA check's 3 s receive listen only when verbose (#24). Media label `rustnic ixgbe@728b328 mlx4@0e50017`.
- `tests/net-ovmf.sh` boots a machine the engine has never seen (#15): the default claim by MAC answers the provisional host `mac-525400123456`, which must be attached, booted and handed down as `StormBootTag`/the host NQN; the stub must receive the claim carrying the MAC.
- `tests/net-ovmf.sh` checks the boot intent (#11): the stub engine answers stormblock's `intent_body` for the MAC alias. A boot told `local` must print `intent : local` and fall through with `nothing claimed`, with no claim POST and nothing attached. The `jitter` boot is told `install` and claims as before.

### Documentation
- CLAUDE.md work plan: #107 waits on the owner (who swaps the blades' rustnic ISO on minismbd and boots a blade).
- CLAUDE.md work plan: #98 closed, not reproduced (11.80 on stormbootx v0.15.0 reached Ready on pvetest2); the initramfs console after `ublk devices starting` is stormblock#321.
- CLAUDE.md work plan: #104 closed; goldens `golden-stormbootx-rustnic-0585a52012dcd66e`, `golden-nic-drivers-98976cdcd7eb`.
- CLAUDE.md work plan: #101 closed; goldens `golden-stormbootx-rustnic-5673f944f5dab62d`, `golden-nic-drivers-a5962e89b0f7`.
- #33 closed. README: the X9's NOT_FOUND was the release's ESP (stormcos#188), and the ttyS1 kernel console is stormcos#220 / stormuefi#23. The open-issue table drops #33, #11 and #15. CLAUDE.md work plan entry for #33.
- the binary's size is ~320 KB (328,704 bytes at dc09321) in CLAUDE.md and the deck's title slide (was ~230/~270 KB) (#95).
- CLAUDE.md work plan: #14 waits on stormcentral#133 alone, not a decision (#22 answered; KVM via `privileged`; no TCP4 needed since #56) (#95). `docs/presentation.md`: #11, #15 and #68 out of *Planned*, #14 waits on stormcentral#133, #22 no longer an open decision, status at v0.22.0.
- CLAUDE.md work plan: #15 closed (default claim of a new machine verified under OVMF; forge still 13.7.0).
- CLAUDE.md work plan: #11 closed (OVMF `local`/`install` boots verified; forge still 13.7.0).
- CLAUDE.md work plan: v0.22.0 goldens (#41).

## [v0.22.0] — 2026-10-06

### Added
- The USB sticks are their own goldens (#41, owner on #35; #97): `deploy/build-golden.sh stormbootx-disk` and `stormbootx-rustnic-disk` write only `boot/<golden>.img` (+ `SHA256SUMS`, `BUILD`), a GPT disk with a 64 MiB FAT16 ESP at 512-byte sectors carrying the family's medium, `update =` naming the family's boothelper. `tests/media-ovmf.sh` boots an `.img` as a USB stick.

### Documentation
- CLAUDE.md work plan: v0.21.1 goldens (#7).
- CLAUDE.md work plan: #41 closed; registering the disk goldens is stormcentral#190.

## [v0.21.1] — 2026-10-06

### Fixed
- SMBIOS serials refuse the same placeholders as stormipmi (#7, stormipmi#14): `0123456789`, `123456789`, `na`, `empty`, `serial number`, `chassis serial number`, `base board serial number`, NUL padding, and one filler repeated (`FFFFFFFF`, `XXXXXXXX`, `****`, 0xFF bytes). The check moved to `universal::serial_usable` (core-only), host-tested against stormipmi's vectors. The MAC floor's console source says `lowest NIC MAC`, which is what it is (was `first NIC MAC`).

### Documentation
- CLAUDE.md work plan: #70 (stormnic-e1000e) waits on the owner for the repo; QEMU `-device e1000e` verifies it under OVMF.
- CLAUDE.md work plan: #73 (stormnic-mlx5) waits on the owner for the repo; the R230 is the test card once #106 lands.
- CLAUDE.md work plan: #69 (stormnic-igb) waits on the owner for the repo; QEMU `-device igb` verifies it under OVMF.
- CLAUDE.md work plan: #71 (stormnic-i40e) waits on the owner: the repo, and a machine with an i40e NIC to verify on.
- CLAUDE.md work plan: v0.21.0 goldens (#68).
- CLAUDE.md work plan: #7 closed.

## [v0.21.0] — 2026-10-06

### Added
- `net::release` says on the console what it gave back on the fall-through (#68): `net : N of M NIC(s) given back to the firmware (exclusive SNP closed, reconnected)`, and `nic N: SNP not closed (…)` for any it could not. Until now a metal console could not show it.

### Tests
- `tests/net-ovmf.sh` fifth boot, `release` (#68): the firmware's own IPv4 stack on (plus a virtio-rng), stormbootx falls through (claim 404, dead NVMe port), gives the NIC back, and the firmware's PXE on that NIC leases from slirp and starts the payload over TFTP.

### Documentation
- CLAUDE.md work plan: #74 (stormnic-realtek) waits on the owner: the repo, and a machine with a Realtek NIC to verify on.
- CLAUDE.md work plan: #90 closed, v0.20.0 goldens.
- CLAUDE.md work plan: #68 closed.

## [v0.20.0] — 2026-10-06

### Added
- Every claim names the boot agent (#90, stormcentral#286): the claim body carries `"agent":{"name":"stormbootx","version","commit","media","update_serial","update"}` beside `mac`/`serial` (build stamp, `media =` label, the medium's self-update serial, `StormBootUpdate` at claim time). The engine ignores it until stormblock#177 records it. `tests/net-ovmf.sh` and `tests/update-boots.sh` check the body the stub engine received.

### Tests
- `tests/update-boots.sh` covers the self-update's unseen paths (#89): the medium is a USB stick (`qemu-xhci` + `usb-storage`; `MEDIUM=virtio` for the old bus), stormcentral's real serial-1 manifest and hex signature (`tests/fixtures/`) verify against the release key, a manifest for another machine's canary MAC is refused and one naming this MAC is taken, a driver the release drops is retired to `.prev`, and a release larger than the ESP is refused for room with nothing written. Ten boots, was six.

### Documentation
- CLAUDE.md work plan: #89, OVMF half verified (sc-build of 46048c0); the metal half waits on #96.
- CLAUDE.md work plan: #94 closed, v0.19.0 goldens.

## [v0.19.0] — 2026-10-06

### Added
- Every medium names the stormbootx on it (#94, storminstall#10): `build-boot-agent.sh` appends `version = <Cargo.toml version>` and `commit = <the binary's STORMBOOTX_BUILD stamp, or unstamped>` to `\stormboot\stormboot.conf` (ESP, ISO9660 tree, golden `media/`). It dies if the `.efi` it lays down does not carry that version. stormbootx ignores both keys. `tests/iso-layout.sh` checks them.

### Documentation
- CLAUDE.md work plan: #88 closed, v0.18.0 goldens.
- CLAUDE.md work plan: #75 (stormnic-virtio) waits on the owner: who creates the repo and its project.

## [v0.18.0] — 2026-10-06

### Added
- Waiting for the network is never silent (#88, from #78). While no NIC holds a lease, a connection prints `waiting for a lease (N s): nic 0 link UP, DHCP n out n in, n frames in; …` once a second (the shell's `state`/`dhcp` show the same counts). Each NIC's driver is named before its first SNP call (`nic N: driver <ComponentName | image file>`): the agent that opened the parent `BY_CHILD_CONTROLLER` for a MAC child, or PCI I/O / NII `BY_DRIVER` on the handle, never a consumer stacked on it (dac1712). `src/snpwatch.rs` marks every SNP call, and a 1 s periodic timer event at `TPL_NOTIFY` prints `nic N: SNP.<call> (<driver>) has not returned after N s` while one is stuck (again every 30 s; `returned after N s` if it comes back); `net::release` closes it. `tests/net-ovmf.sh` has a fourth boot, its only NIC on a dead QEMU hub.
- The rustnic media and the nic-drivers golden pin stormnic-mlx4 v0.2.3 (0e50017, #66): link diagnostics (speed, autoneg, module) at the link wait and on link changes (stormnic-mlx4#15), and a log line for the first own frame looped back (stormnic-mlx4#21). Console label `media : rustnic ixgbe@563ea8d mlx4@0e50017`; the fw medium is unchanged.

### Documentation
- CLAUDE.md work plan: #92 blocked on stormcentral#459 (no hardware test machine boots stormbootx ≥ 0.15.0, so nothing can be promoted yet).
- CLAUDE.md work plan: #91 closed, v0.17.0 goldens; README and the presentation drop #27 (closed).

## [v0.17.0] — 2026-10-06

### Breaking
- iPXE is retired from every golden (#91, owner on #81): `scripts/build-nic-drivers.sh` no longer fetches or builds iPXE (`IPXE_REF`, `IPXE_DRIVERS` and `IPXE-SOURCE.txt` are gone) and builds only the Rust stormnic drivers, as loadable `.efi` (no more `.efi.off`); `STORMNIC_ON_MEDIA`/`STORMNIC_CARRY` are replaced by `STORMNIC_DRIVERS` (default `ixgbe mlx4`). The `nic-drivers` golden holds `bin/stormnic-ixgbe.efi`, `bin/stormnic-mlx4.efi` and `STORMNIC-SOURCE.txt`.

### Documentation
- CLAUDE.md work plan: #52 closed, v0.16.0 goldens.
- README (*NIC drivers*, *How it ships*: the misplaced `nic-drivers` row put back in its table), `drivers.rs`, CLAUDE.md and the presentation say no medium or golden carries iPXE.

## [v0.16.0] — 2026-10-06

### Added
- Media with no NIC drivers say so: `drivers : none on the media; the firmware's own NIC drivers` (#52).

### Changed
- The `stormbootx` golden is the firmware-drivers medium (#52, owner on #81): no `\stormboot\drivers`, no iPXE, `media : fw`; a `--drivers` given to `build-golden.sh stormbootx` is ignored, and the component no longer takes the `nic-drivers` input. Machines whose firmware has no driver for their NICs (the X9 blades) boot `stormbootx-rustnic`.

### Documentation
- README *How it ships*, firmware requirements and the presentation describe the fw medium (#52).
- CLAUDE.md work plan: #54 closed, v0.15.1 goldens; #52's plan.

## [v0.15.1] — 2026-10-06

### Fixed
- The fall-through takes the attached disk back before returning to the firmware (#54): `blockio::withdraw` disconnects and uninstalls the published BlockIO and device path and drops the NVMe/TCP connection. An attach that booted nothing left them installed in an image the firmware then unloaded, so the boot manager probed a disk whose functions were freed: pvetest1's #UD at RIP 0x47FFFFFCA. It also counted that disk as a local one (`2 found` on a VM with one disk). A refused uninstall resets the machine instead of returning.

### Added
- A start names a disk an earlier start published and left installed (`blockio : N handle(s) an earlier start published are still installed`).

### Testing
- `tests/net-ovmf.sh` boots a third time (#54): a blank namespace from a second NVMe stub over a blank local virtio-scsi disk. It requires `blockio : withdrawn`, `(1 found)`, no stale disk when the boot manager starts stormbootx again, and no CPU exception in the 25 s after. On the old code it failed on the stale disk and `(2 found)`.

### Documentation
- README *When it fails*: step 0, the withdraw; CLAUDE.md work plan for #54; CLAUDE.md work plan: #79 closed, v0.15.0 goldens.

## [v0.15.0] — 2026-10-03

### Added
- `install-config.yaml` from the boot media to the node (#79, stormcos#82): `\stormboot\install-config.yaml` on the media's ESP (storminstall's slot, at most 256 KiB) is handed to Linux in volatile EFI variables under #76's GUID. `StormBootInstallConfig0..N-1` carry 768 bytes each; `StormBootInstallConfig` = `v1:<length>:<N>:<sha256>` is set last, so a header means the whole file. The console names size and digest, never the content. `src/installconf.rs` (core-only, the eighth host suite); `config::read_bytes`; tcp4probe reassembles and checks it. The initramfs's copy to `/state` is stormblock#275.

### Testing
- `tests/net-ovmf.sh` writes a 2 KiB `install-config.yaml` into the ISO's ESP as storminstall does (the isohybrid MBR's 0xEF volume, mtools) and requires it handed down in three chunks with a matching digest; the boot without one must hand down nothing.

### Documentation
- README *install-config.yaml* (the slot, the variables, the reader's rules); sc-build command, module map, CLAUDE.md work plan for #79; CLAUDE.md work plan: #86 closed, v0.14.0 goldens.

## [v0.14.0] — 2026-10-02

### Added
- stormcentral's release key is compiled in (#86, stormcentral#279): `RELEASE_KEYS` holds `4fe28c02…0a171bce`, the Ed25519 public key stormcentral serves at `/api/v1/stormbootx/keys`, so a writable medium with `update =` now checks and takes a release stormcentral promotes. The keys moved to `manifest.rs`, where a host test holds them to the published hex (11 manifest tests).

### Fixed
- `tests/update-boots.sh`'s bad-signature boot expects 2 compiled-in keys (the release key and the test key); the build-failure #87 was that line.

### Documentation
- README *Self-update*, open-issue table and *Not wired*; deck; CLAUDE.md module map.

## [v0.13.0] — 2026-10-02

### Added
- the boot medium updates itself from the current release (#83): `update =` in `stormboot.conf`; a text manifest signed with Ed25519 (`ed25519-compact` 2.6, verify only) and checked against compiled-in keys before it is parsed, then per-file size and SHA-256; a serial that never goes down (`\stormboot\state`, NV `StormBootMinSerial`, never a serial that failed there); `*.new`/`*.prev` swap with the bootloader last and a restart; a trial that passes on an attach (or a `local` intent) and is put back, with the previous binary chain-loaded, after two starts without one; `StormBootUpdate` for Linux; read-only media and `update = off` skip. `RELEASE_KEYS` is empty until stormcentral#279 makes its key, so no medium updates yet. `src/manifest.rs` (core-only, 10 host tests), `src/selfupdate.rs`.
- `\stormboot\local.conf`: the medium's own settings, read first, never updated.
- `build-boot-agent.sh --update URL --tree DIR`; the media goldens carry `media/` and `media.files` and name their `update =` URL on stormcentral.
- `tests/update-ovmf.sh`: six self-update boots off a writable disk with a test key; `tests/net-ovmf.sh` checks an ISO skips its update as read-only. tcp4probe prints `StormBootUpdate`.

### Changed
- `clock::lookup` is shared with the self-update; the banner prints before the trial check.

### Documentation
- README *Self-update*, the conf table (`update`, `local.conf`), outbound connections, goldens, build command; CLAUDE.md module map, load-bearing facts and work plan (#83).
- refreshed from the code (changes since 2026-09-25). README: the failure console's `state`/`dhcp [secs]` (smoltcp, not the firmware's IP4 policy) and `help`; the fall-through's NTP sync and NIC release; `rng` and `media` in the `stormboot.conf` table; the NTP and DNS/UDP outbound connections; six host suites; stormblock#148 released in v20.0.0 (not on forge); v0.12.0 status with server1's 4K boot and server3's smoltcp boot; open-issue table. Deck: v0.12.0, the clock and hand-off, the full config table, how the two media goldens ship, test counts, planned/status slides. CLAUDE.md: #56 verified on metal (#68), #37's server1 boot, the media components registered, #23 closed, #148 released, #3's v0.8.1 override, #19 decided (#32, #59).

## [v0.12.0] — 2026-10-01

### Added
- set the hardware clock from NTP before Linux starts (#77). After the claim (or on the fall-through, before the NICs are released) stormbootx sends one SNTP request over smoltcp UDP to DHCP option 42's server, else `ntp =` in `stormboot.conf` (`host[:port]`, `off`), else `pool.ntp.org` (looked up with one A query over UDP). Two tries of 1 s; a reply is believed only from a synchronised server that echoes the random transmit timestamp. If the RTC is more than a second off, UEFI `SetTime` writes UTC (time zone and daylight as the firmware had them). One `clock :` console line. The outcome goes to Linux in the volatile `StormBootClock` variable (`synced:<server>` / `unsynced`, #76's vendor GUID) for stormcos#213. `src/sntp.rs` (core-only, host-tested), `src/clock.rs`, `dnsname::{a_query, a_answer}`, `net::udp_exchange`; smoltcp gains `socket-udp`; DHCP asks for option 42. `build-boot-agent.sh --ntp`.
- `tests/net-ovmf.sh` runs a stub SNTP server: boot 1 must set the RTC to 2031 and tcp4probe must read it back with `StormBootClock = synced:10.0.2.2`; boot 2's LI-3 answer must set nothing (`unsynced`). tcp4probe prints `StormBootClock` and the RTC.

### Documentation
- README (*What it touches at boot*, step 5a, the network path, `ntp =`, tcp4probe) and CLAUDE.md (module map, sc-build command, work plan).

## [v0.11.0] — 2026-10-01

### Added
- hand the claimed name and host NQN down to Linux in two volatile EFI variables, `StormBootTag` and `StormBootHostNqn` (vendor `ab361f54-0166-44a4-a088-1ac22e98ab76`, attributes `BOOTSERVICE_ACCESS | RUNTIME_ACCESS`), so the initramfs claims as the machine stormbootx claimed as rather than as a chassis serial eight blades share (#76, stormblock#249). The tag is the claim reply's host, else the name claimed; with no claim, only a stated tag or the DNS name. `src/handoff.rs`; `universal::handoff_value_ok` (host-tested) keeps out anything Linux would ignore. tcp4probe prints what was handed down, and `tests/net-ovmf.sh`'s second boot now claims successfully and checks the payload reads both at attributes 0x6.

### Changed
- the rustnic media pins stormnic-ixgbe 563ea8d (stormnic-ixgbe#21): the 82599 MAC reset's EEMNGCTL.CFG_DONE0 wait is logged and `Start` continues, where on server3 it timed out (`EEMNGCTL 0x80000196`) and failed Start. Built `--locked`; console label `media : rustnic ixgbe@563ea8d mlx4@cf37f8b`. The normal media is unchanged (#65). Goldens `golden-stormbootx-rustnic-416b7237c78a29a3` and `golden-nic-drivers-4bd5817b92cc`.
- the rustnic media pins stormnic-mlx4 v0.2.1 (cf37f8b, stormnic-mlx4#15): the UAR's PCI I/O BarIndex comes from `GetBarAttributes`, so doorbells work on AMI Aptio 4, which numbers BARs rather than BAR registers; VPI ports are driven as Ethernet. Built `--locked`; console label `media : rustnic ixgbe@8ea722a mlx4@cf37f8b`. The normal media is unchanged (#64). Goldens `golden-stormbootx-rustnic-bde9ae3a566c4d7d` and `golden-nic-drivers-8cb3943d42f9`.
- the rustnic media pins stormnic-ixgbe 8ea722a (stormnic-ixgbe#19): `Start` no longer fails on AMI Aptio 4, which refuses the PCI I/O attribute calls; it enables memory decode and bus mastering through the command register instead. Built `--locked`; console label `media : rustnic ixgbe@8ea722a mlx4@4c2d318`. The normal media is unchanged (#63). Goldens `golden-stormbootx-rustnic-f32f6e50a16edd5e` and `golden-nic-drivers-fcb89ab03ecb`.

### Documentation
- README (*What it touches at boot*, step 6a, `tcp4probe`) and CLAUDE.md (module map, work plan) describe the handoff variables (#76).

## [v0.10.0] — 2026-09-30

### Added
- every medium carries `\startup.nsh` (`media/startup.nsh`, #60): a machine with no boot option for the media drops to the firmware's EFI Shell, which now finds the stormbootx volume on `fs0`..`fs7` (`\EFI\BOOT\BOOTX64.EFI` and `\stormboot\stormboot.conf`, so a local disk's ESP is never started) and starts it unattended.
- `tests/shell-ovmf.sh ISO old|ovmf 'LINE' …` boots an ISO from an EFI Shell under OVMF, behind a decoy ESP: the old EDK shell (`Shell_Full.efi`, edk2-stable201811, digest-pinned; the shell AMI Aptio 4 carries) and OVMF's own Shell 2.x.

### Documentation
- README, CLAUDE.md and the deck: `startup.nsh`, `tests/shell-ovmf.sh`, and the shells in the sc-build command.

## [v0.9.0] — 2026-09-30

### Breaking
- stormbootx carries its own TCP/IP and never uses the firmware's `EFI_TCP4`, `EFI_DHCP4` or `EFI_IP4_CONFIG2` (owner's decision on #56). `src/net.rs` runs smoltcp 0.14 on every NIC's `EFI_SIMPLE_NETWORK`, which it opens exclusively. That gives DHCP on every NIC at once (options 12/15/6 kept for the name, #23), ARP, and TCP for the engine API and NVMe/TCP. A machine needs only a NIC driver: server3 (X9) had one and no `EFI_TCP4`. The console prints `tcp4 : smoltcp over SNP (nic 0 <mac>, …)`, and the NIC table once. The platform's IP4 policy is no longer rewritten to DHCP in NVRAM. On the fall-through the NICs are given back to the firmware.

### Added
- `src/entropy.rs` supplies the TCP ISN seed, the DHCP xid and the local ports. It uses the firmware's `EFI_RNG_PROTOCOL` (read only; none is ever installed), then RDSEED/RDRAND (RNDR on aarch64), then cycle-counter jitter hashed with SHA-256 over the firmware time, the MAC and the SMBIOS UUID. The console prints `rng : firmware | rdrand | rndr | jitter`. It never refuses to boot for lack of entropy. `rng = cpu | jitter` in `stormboot.conf` (`build-boot-agent.sh --rng`) skips the sources above it.
- `build-boot-agent.sh --engine ADDR` names the portal and engine host with the claim left on.
- the console's `state`/`dhcp` show stormbootx's own leases.
- `tests/net-ovmf.sh` boots stormbootx under OVMF with no firmware network stack, against a stub engine and a stub NVMe/TCP target (4096-byte blocks, a 96 MiB `BOOTX64.EFI` read through BlockIO and started). It boots as shipped, then with the firmware RNG and RDRAND/RDSEED masked, which must print `rng : jitter`.

### Documentation
- README, CLAUDE.md and the deck: no firmware TCP4 requirement; the network path and entropy chain.
- work plan for #56 (the EDK2 network stack on the media): current EDK2's IPv4 drivers need `EFI_RNG` and `EFI_HASH2`, which Aptio 4 lacks. The choice of stack has gone to the owner.

## [v0.8.2] — 2026-09-30

### Fixed
- the ISO media is built the way Debian's netinst is (#55): isohybrid, with an MBR partition of type `0xef` and a GPT entry over `/esp.img` beside the El Torito catalog, and the ESP at `mkfs.fat`'s default geometry (4 MiB: FAT12, 2 KiB clusters; was FAT16 at 512-byte clusters). AMI Aptio 4 (server1, X9) read the first 12 KB of the old ESP over virtual media and hung at POST A2, while Debian's ISO booted. The `.img` stick's ESP uses the same geometry. `tests/iso-layout.sh` checks the layout.

## [v0.8.1] — 2026-09-30

### Fixed
- `auto` and every doubt claim again, as before v0.8.0 (owner's override on #3: until boot intents work on forge v20, every boot claims). The v0.8.0 local-ESP rule is off by default; `local_when_bootable = true` in `stormboot.conf` turns it on.

## [v0.8.0] — 2026-09-30

### Added
- `auto`, and every doubt (a 404, an unreachable engine, an unknown intent), boots the local disk when one can boot: a whole, non-removable disk other than the boot media whose GPT has an ESP carrying `\EFI\BOOT\BOOTX64.EFI`, read with `esp.rs` and no network. A machine with nothing to boot claims as before; `install` always claims and `local` always falls through (#3, the owner's answer; also answers #31). Console: `local : …`. `intent::decide` holds the rule, with host tests.
- the rustnic media carries `stormnic-mlx4.efi` for the ConnectX-3, pinned at cef8dc5 (stormnic-mlx4#2 firmware bring-up, #3 Ethernet data path) and built `--locked`; the nic-drivers golden carries it as `stormnic-mlx4.efi.off`. Every Rust driver is checked to be PE subsystem 11 when built, and `STORMNIC-SOURCE.txt` has a line per driver. `STORMNIC_ON_MEDIA` is now a list (`ixgbe mlx4`). Console label: `media : rustnic ixgbe@9476135 mlx4@cef8dc5`. The normal media is unchanged (#34). Goldens `golden-stormbootx-rustnic-b4f33d9566d6127e` and `golden-nic-drivers-5b867545c91e`.

### Fixed
- `tests/media-ovmf.sh` failed on any console over 20 lines: `grep | head` under `pipefail` exited on grep's broken pipe before checking a line (#49).

### Changed
- the rustnic media pins stormnic-ixgbe 0dd4267: SNP and a MAC device path on a child handle after bring-up and the DMA check (stormnic-ixgbe#4), so the firmware's MNP/IP4/TCP4 can bind to the Intel 10G. Built `--locked`; console label `media : rustnic ixgbe@0dd4267 mlx4@4c2d318`. The normal media is unchanged (#51). Goldens `golden-stormbootx-rustnic-6d88515819338a0e` and `golden-nic-drivers-56ea4782ef2a`.
- the rustnic media pins stormnic-mlx4 v0.2.0 (4c2d318): SNP on a child handle per Ethernet port with a MAC device path (stormnic-mlx4#4); `Start` keeps the ConnectX-3 (~1.5 s per NIC + up to 5 s for link, was ~20 s per port), the #3 broadcast self-test no longer runs, and ExitBootServices stops its DMA. Built `--locked`; console label `media : rustnic ixgbe@2afd319 mlx4@4c2d318`. The normal media is unchanged (#50). Goldens `golden-stormbootx-rustnic-ab4e848a4dcfcaf3` and `golden-nic-drivers-10a25ce0a5a3`.
- the rustnic media pins stormnic-ixgbe 2afd319 (RX/TX descriptor rings with DMA and a broadcast check frame in Start, stormnic-ixgbe#3; still no SNP), built `--locked`; its console label is `media : rustnic ixgbe@2afd319 mlx4@cef8dc5`. The normal media still carries no stormnic-ixgbe (#48). Goldens `golden-stormbootx-rustnic-7f260c307c5ee784` and `golden-nic-drivers-60d62cc3aee9`.
- the rustnic media pins stormnic-ixgbe 9476135 (PHY and link code matched to its spec, stormnic-ixgbe#13; 25 device IDs), built `--locked`; its console label is `media : rustnic ixgbe@9476135` (#47). Golden `golden-stormbootx-rustnic-f82a05f6013ea469`.

### Documentation
- Work plan: #3 answered by the owner and built; README's intent table and `auto`.

## [v0.7.0] — 2026-09-29

### Added
- `blockio :` console lines while the bootloader reads the attached image: a failed read with its NVMe/TCP error, a read over 2 s, and progress every 64 MiB with MiB/s (#46).

### Fixed
- `esp =` is read at start-up with the rest of `stormboot.conf`, not after the attach, so nothing on the media is opened once an image is attached, as before #37 (#46).

### Documentation
- Work plan: #3 re-scoped by the owner's #19 decision (install only on request); the no-request case is waiting on the owner.
- Work plan: #45 closed; goldens `golden-stormbootx-8732577aa6bda0ce` and `golden-stormbootx-rustnic-0e449102ceb5882d` (v0.6.0).

## [v0.6.0] — 2026-09-29

### Added
- **a second media golden, `stormbootx-rustnic` (#45):** `deploy/build-golden.sh stormbootx-rustnic OUT` writes `bin/stormbootx.efi` and `boot/stormbootx-rustnic.iso`, which carries the Rust `stormnic-ixgbe.efi` and no iPXE NIC driver, built from the commit's pins. Registered in stormcentral as a `media` component.
- **`media = <label>` in `stormboot.conf`** (`build-boot-agent.sh --media`), printed as `media : …` under the banner. The goldens write `normal` and `rustnic ixgbe@<sha>`, so the console says which variant booted (#45).
- `tests/media-ovmf.sh ISO 'LINE' …`: boots a media ISO under OVMF and requires those lines on the console.

### Changed
- `STORMNIC_IXGBE_REF` → 884cf18 (stormnic-ixgbe#2's NIC bring-up in Start; committed `Cargo.lock`, so built `--locked`) (#43, #44).
- `build-nic-drivers.sh` fetches and builds no iPXE when no iPXE driver is wanted, and then writes no `IPXE-SOURCE.txt`.

### Documentation
- README (*How it ships*: the two media), CLAUDE.md (build, work plan); work plan: #37 handed off for the metal run.

## [v0.5.1] — 2026-09-29

### Fixed
- **deploy:** the `stormbootx` media golden failed to build from 12452f6 (#29) on: `build-nic-drivers.sh` fetched the private `glennswest/stormnic-ixgbe`, and the golden builder has no GitHub credentials (`could not read Username`). The media carries only `*.efi`, so the carried `stormnic-ixgbe.efi.off` was never on it. `build-golden.sh stormbootx` now passes `STORMNIC_CARRY=no`, and the ixgbe build is skipped unless `STORMNIC_ON_MEDIA=ixgbe`. `IPXE-SOURCE.txt` is still written. The `nic-drivers` golden still fetches it.

## [v0.5.0] — 2026-09-29

### Added
- **boot a 4096-byte-sector ESP on firmware whose FAT can't read it.** Volumes stay 4K. When the firmware's own FAT loads no `\EFI\BOOT\BOOTX64.EFI` from the attached image (AMI Aptio 4 mounts a 4K FAT and then answers `NOT_FOUND`, #33), stormbootx reads the file itself and `LoadImage`s it from the buffer, with the path `Vendor(disk)/HD(n,GPT,…)/\EFI\BOOT\BOOTX64.EFI`. `src/esp.rs` (core-only) handles a CRC-checked GPT and FAT12/16/32 at any sector size from 512 to 4096, with 8.3 and long names. `src/espboot.rs` does the load. `esp = firmware | stormbootx` in `stormboot.conf` picks one reader alone; the default is the firmware first.
- **`espprobe.efi`, a third binary.** It reports whether the firmware's FAT loads a disk's bootloader, and starts it through stormbootx's reader. `tests/esp-ovmf.sh` boots it under OVMF against a 4096-byte virtio disk with a 4096-byte-sector FAT16 ESP; it is now part of the sc-build command.
- `esp.rs` host tests (12) on `mkfs.fat`/mtools images: FAT12/16/32, 512- and 4096-byte sectors on 512- and 4096-byte disks, long names, a fragmented file, nested directories and `..`, GPT CRC failures, and at most a few reads per lookup.

### Fixed
- the ESP's GPT entry is judged only after the entry array passes its CRC (#38).

### Documentation
- README (step 9, `esp =`, `espprobe`, build), CLAUDE.md (build command, module map, a load-bearing fact, work plan).

### Also in this release: the changes since v0.4.0, by date

#### 2026-09-28
- **docs(#26):** closed on server1's run of `golden-stormbootx-74a242a6f0e89f75` (a709f9f): `ipxe-intelx.efi` loaded from the media, `tcp4 : available`, the name `server1` from the PTR, a claim of `boothost/server1` and an NVMe/TCP attach with no `CreateEvent` failure. The `BOOTX64.EFI` `NOT_FOUND` after the attach is #33. README, the deck and the work plan updated
- **feat:** `stormnic-ixgbe.efi`, the Rust driver for the blades' Intel 10G, is built into the NIC drivers from a pinned commit (`STORMNIC_IXGBE_REF`, glennswest/stormnic-ixgbe) (#29). Carried as `stormnic-ixgbe.efi.off`, which is not loaded — a scaffold that binds the NIC without a network would take the blades' network away; `STORMNIC_ON_MEDIA=ixgbe` puts it on the media in place of iPXE's intelx, for the on-hardware check (stormnic-ixgbe#7). `STORMNIC-SOURCE.txt` records the commit and digest
- **docs:** refreshed README, CLAUDE.md and the deck against the code (changes since 2026-09-18):
  - the intro and flow now start with the media's NIC drivers and the name order;
  - the drivers step is in the step list;
  - universal boot applies when there is no name the engine knows;
  - the placeholder rule is the code's own (only `0`, `.`, `-` and spaces);
  - sockets and timeouts include the health read and the 5 s PTR query;
  - `build-nic-drivers.sh` builds `intelx` from `glennswest/ipxe`, with hermon opt-in;
  - the DNS server can come from `dns =`;
  - minismbd serving from the golden is marked as planned;
  - the R230 console quote is the verbatim first-attach capture (ea26be1), with the chain-load stated separately, and the server1 run is added;
  - the open-issues table is current;
  - CLAUDE.md's module map has `main.rs` and an accurate `smbios.rs` entry, and the #26 plan no longer points at an ISO on dev.
- **docs(#13):** re-checked the presentation against the code at HEAD and rewrote the slides that had drifted: 152 KB, the four host suites, NIC drivers from the media, the NIC-name and shared-serial rules, `dns =`, the intent read down the name list, the engine's open intent read, shipping as goldens (#21), the server1 run, and the planned and status slides. The R230 console quote is now verbatim from that build.
- **feat(deploy): `deploy/build-golden.sh` writes the `stormbootx` and `nic-drivers` goldens' trees (#21).** The owner decided that everything is a golden. The script compiles (`--locked`) and writes one golden into the directory it's given, and does nothing else. The `stormbootx` golden holds both `.efi`s, the ISO, the USB image and a tcp4probe ISO, with the drivers on the media. `nic-drivers` holds the iPXE driver and its source note. Each golden has `SHA256SUMS` and a `BUILD` record.
- **chore(scripts):** `build-boot-agent.sh` and `build-nic-drivers.sh` now default to `tmp/` in the checkout instead of `/build/images`, since nothing may be left on the build box. `build-boot-agent.sh` now builds `--locked`.
- **docs:** README (*How it ships*), CLAUDE.md and the presentation say stormbootx ships as goldens.
- **chore:** iPXE is built from our own copy, `glennswest/ipxe` at the same pinned commit (629e28b), never from upstream (owner: "pull the drivers out, and create our own git repo")
- **fix(build-nic-drivers):** iPXE's `make` prints a line every 20 s while it runs. Its silence once ended an sc-build with the connection closed by the build box (#28).
- **docs(build-boot-agent):** the closing hint no longer says "move the DNS record"; portal discovery over DNS was removed on 2026-09-03, and which image boots is the boothost synonym.
- **fix(intent): read the boot intent down the claim's name list (#11).** It was read under one name: a DNS name the engine did not yet know (stormblock#204) gave a 404, read as `auto`, and hid a `local` set on the host the engine knows by the machine's MAC. It now asks the DNS name, the MAC (when claiming the default) and the serial in the claim's order, moving on only on a 404; a stated name is still the only one asked. A host test covers the engine's own reply shape (stormblock 0e3c47b, #148). README and `intent.rs` describe the landed route.
- **docs(#23):** work plan records 648e366's verification (sc-build: build and all four host suites) and that the issue's test now waits on server1 booting an ISO of 648e366 or later.
- **fix(identity): the name comes through on microdns networks, and is the machine's (#26).** The reply of a lease stormbootx ran itself is kept and read for the name, since firmware may not give it back (server1 found none). `dns =` in `stormboot.conf` (`build-boot-agent.sh --dns`) names the PTR server when the reply has none. Every way the name comes up empty is printed. A reservation's NIC name (`server1a`) maps to its machine (`server1`): one lowercase letter after a digit is dropped (`dnsname::machine_label`, host-tested).
- **fix(smbios): a serial shared by several machines is no identity (#26).** A Type 1 serial equal to the Type 3 serial on a multi-node chassis (multi-system, blade, blade enclosure) is skipped along with Type 3, and `S11075924402016`, which seven X9 blades report, is rejected outright.
- **fix(tcp4): never close an event the TCP driver can still signal (#26).** A token that timed out stayed queued, and its event was closed anyway; the connection's abort (at the latest in `Drop`) then signalled freed pool. EDK2 shrugs that off, AMI Aptio 4 did not: server1 failed the NVMe/TCP connect with `CreateEvent failed: INVALID_PARAMETER`. A timed-out token now aborts the connection (`Configure(NULL)`) before its event is closed. Events are created with notify TPL `CALLBACK` instead of `APPLICATION`, and a failing `CreateEvent` names the operation and the current TPL.
- **fix(drivers): a hanging driver names itself (#26).** Each step (platform bind, each driver's start, the final connect) is printed before it runs, with seconds elapsed. On server1, `ipxe-hermon.efi` hung the boot silently.
- **chore(drivers):** `build-nic-drivers.sh` builds `intelx` only by default; hermon is opt-in (`IPXE_DRIVERS="intelx hermon"`) until its hang on server1 is understood.

#### 2026-09-27
- **chore(smbios):** removed the unused `service_tag()`; `identity()` reads the Type 1 serial (then Type 2, Type 3), so the build is warning-free again (#18).
- **docs(#26):** iPXE `.efidrv` (EFI drivers only, no PXE) is the owner-approved interim; the long-term driver is a Rust crate written from the Intel datasheets (#27).
- **feat(drivers): NIC UEFI drivers from the boot media (#26).** Every `*.efi` in `\stormboot\drivers\` on the boot volume is loaded (`LoadImage` by device path) and started before TCP4 is looked for, after one `ConnectController` pass so the platform's own drivers claim their NICs first; then every handle is connected again so the new driver's SNP gets the platform's MNP/IP4/TCP4. The console prints `drivers : N of M started` and one line per file. For the Supermicro X9 blades, which have the stack but only legacy option ROMs on their Intel 10G and ConnectX-3. `scripts/build-nic-drivers.sh` builds iPXE's `intelx` and `hermon` as EFI drivers at a pinned commit (GPL-2, separate binaries, with a source note), and `build-boot-agent.sh --drivers DIR` lays them on the media. No directory, no change.
- **docs(#15):** re-checked against stormblock v19.4.0, the first release with #200. Its default-claim reply and request body match what `universal.rs` parses and sends, so no client change is needed. What is still open is a stormblock golden with #200, forge running it, and `boothost/default` being set.
- **feat(identity): a machine claims `boothost/<its DNS name>` (#23).** With no stated name, the name comes from DHCP option 12 on the lease of the interface that reached the engine (option 15 adds the domain for the console), else the PTR of that interface's address, asked of the option 6 DNS server over DNS/TCP. microdns answers over TCP, so no UDP stack is added. The engine knows hosts by the first label, so `server3.g10.lo` claims `boothost/server3`, and the console prints `name : server3.g10.lo (from DHCP)`. That claim carries `{mac, serial}`, and a 404 moves on to #15's default-by-MAC and then the serial. The health read now runs first on every claim path, because it brings the network up and says which interface to read. The intent is read under the same name, and the host NQN falls back to it. Parsing and the wire format are in `src/dnsname.rs`, `core`-only, with host tests against microdns replies captured on g8 and g10. `dhcp4::reply_for` reads the bound lease's reply from a fresh child's mode data, and `Tcp4Socket::interface` reports the NIC and address a connection used. stormblock#204 was filed so a name the engine has not seen reaches the host its MAC or serial already belongs to.
- **feat(config):** `name =` in `stormboot.conf` states the identity; `tag =` still works.
- **docs(#23):** README, CLAUDE.md (the "no DNS" fact now says no DNS *discovery*, plus a new fact on names), and `docs/presentation.md`.
- **docs(#11):** re-checked: the client side is complete (v0.4.0, and the MAC-keyed read from #15). Still waiting on stormblock#148, which is not on stormblock main. #148 now also asks for alias resolution (the MAC read) and a GET open without a token.
- **docs(#3):** re-checked: still blocked on the owner decision #19 and on stormcos#30. New constraint recorded on #19 and in the work plan: since stormblock v17, `GET boothost/<tag>` needs a token, so the clone-free compare also needs an engine change.
- **feat(claim): universal boot — one boot medium for every machine (#15, stormblock#200).** A machine whose media states no `tag =` claims `POST …/boothost/default/claim` with `{"mac": …, "serial": …}` and gets a copy-on-write clone of the default release of its own, as host `mac-<hex>` until it is named. The console prints a `mac` line and `booting the default image as mac-<hex>`, or `booting <name>'s image` once the MAC is an alias of a named host. The MAC is the lowest usable unicast permanent address of every NIC (`tcp4::machine_mac`), so bind order can't change it. Not the SMBIOS serial, because serials are not unique (seven MicroCloud nodes share one). **Gated on the engine:** only when the public `/api/v1/health` reports a version strictly after 19.3.0. Engines from v17 to 19.3.0 would read `default` as one shared tag and release each other's clones. Older engines, or an unreadable version, are claimed by serial as before. A #200 engine's 404 (no default to give) retries by serial, which can then only find an existing host. The host NQN is the engine's name for the machine. A board with no usable serial now falls back to its MAC instead of failing (#7's floor). The logic is in `src/universal.rs`, `core`-only with 6 host tests (version gate, MAC choice, the reply's `host` object in the engine's sorted-key shape). stormblock#202 was filed so a machine the engine already knows by serial keeps its host.
- **fix(build):** `tcp4probe` carries `universal.rs` (#24).
- **fix(claim):** `host.provisional` is read when it is the last key of the reply's `host` object.
- **docs(#15):** README, CLAUDE.md (a load-bearing fact replaces "never claim `boothost/default`"; the build command runs the third host suite), `docs/presentation.md` and `build-boot-agent.sh` describe universal boot.
- **docs(#13):** `docs/presentation.md`, a 13-slide Marp deck: what it is, where it sits (matching `stormcentral check`: kind `boot`, depends on stormblock), how it works, what it does today from the code, interfaces and `stormboot.conf`, how it ships (media, no golden, #21), the R230 hardware run, planned work marked as planned, and status. Linked from the README.
- **docs:** refresh from the code since 2026-09-18. The only code changes in that window are the boot-intent read (#11) and relaying the engine's 404 text (#15), and both were already reflected in the README, CLAUDE.md and module docs by the #12 audit. CLAUDE.md work-plan entries for #2 and #4 now carry the 2026-09-27 validation findings (priorities, stormipmi's Redfish inventory, no published `stormbootx.efi`). No new promise-without-code found: every not-yet-done item in the docs is tracked (#2, #3, #4, #7, #11, #15, stormblock#148).
- **docs(#12):** documentation re-audited against the code. README: the build section uses `sc-build` (it still showed a direct cargo build on dev); the build stamp is the short commit plus `-dirty`, not `b<n>-<sha>`; the intent read is counted among the sockets; a new *Ports, health and shipping* section (no listener, no health or metrics endpoint, outbound to the engine API and the NVMe/TCP portal, and shipped as boot media with no golden); the stormblock v17 token rule and what it means for the intent route; open-issue table and the stormnetboot link corrected. `main.rs` and `registry.rs` module docs name the engine rather than sbregistry. A stray doc line moved in `config.rs`. `smbios::identity` no longer claims a MAC fallback that `main.rs` never passes (#7 tracks it). Three comments that still described the removed DNS discovery (`main.rs`, `config.rs`, `tcp4::connect_within`) corrected. Binary sizes from the sc-build run: 117,248 and 35,328 bytes. CLAUDE.md now points at `sc-build` and `tmp/`.
- **chore:** `.gitignore` covers `tmp/`, logs and key/env files.
- **feat(claim): a machine with no `boothost/<tag>` boots the default image (#15).** The fallback is the engine's: since stormblock v17.0.0 a claim for an unassigned tag pins it to `boothost/default` and boots that. stormbootx keeps claiming its own tag, because claiming `default` directly would give every new machine one shared boot clone name. The console now relays the engine's 404 text, which says whether `boothost/default` is missing too, instead of a fixed "no synonym" line.
- **docs:** README explains the default image. CLAUDE.md records the rule never to claim `boothost/default` directly.
- **docs(#15):** work plan moves #15 to blocked. The client side builds and passes under sc-build, but forge runs stormblock 13.7.0 with no `boothost/default`, so the fallback can't be served until forge is on v17 or later and stormcentral#29 sets the default.

## [v0.4.0] — 2026-09-27

### Added
- **feat(boot): a per-machine boot intent, read before the claim (#11).** `GET /api/v1/synonyms/boothost/<tag>/intent`, the contract proposed on stormblock#148. `local` falls through to the local disk at once, with no claim and so no clone minted on forge. `install` and `auto` claim and boot as before. **Any doubt reads as `auto`** (404, non-2xx, unreachable engine, no intent or an unknown one), so a failed read can't keep a machine off an install it was asked for. The console prints the intent and why it defaulted. The engine doesn't serve the route yet, so until stormblock#148 lands every boot is `auto`: unchanged behaviour. The parse-and-decide logic is `src/intent.rs`, `core`-only like `sha256.rs`, with 7 host tests run by `rustc --test`.
- **feat(ops): `scripts/fec-cycle.sh`** — the recovery, scripted. Walks the four FEC stages with a shut/no-shut each, surfaces anything clish rejects instead of swallowing it, reads link state between stages over the passwordless login, and always ends on `CL108-RS`. Never leaves a port on `off`: no FEC on 25GBASE-SR is out of spec and is what broke the fabric on 2026-09-06.
- **feat(ops): `scripts/fec-watchdog.sh`** — the recovery on a timer, because the switch-side fix is not coming: the S5148F is XPliant-based, its last OS10 build is 10.4.3.8, and upgrading is off the table. Conservative by construction: a port must read latched on **two consecutive passes** before anything is written (one sample is what the 0.3.4 self-heal believed, and it cost a card a bad NV write), a cooldown bounds a port the cycle cannot fix to one attempt per window instead of a config write per cron tick, and a powered-off peer cannot trigger it at all because the detector requires real light. Logs whether each port recovered or still needs a human.
- **feat(ops): `scripts/port-latched.sh`** — tells the latch apart from the three faults it imitates. The signature is `admin up + optic present + real light + oper down`; a genuinely dark peer reads the `−40.0` floor and an empty cage produces no media record. Read-only, no password, exits 1 when a port is latched so it can gate the recovery from cron.

### Fixed
- **fix(boot): the no-local-disk fall-through no longer says "could not reach a portal".** It is now also reached by a `local` intent, so it says "nothing booted from the network".
- **fix(ops): the S5148F latches a 25G port when the peer powers off, and only a FEC transition clears it.** C2NR0Q2's `1/1/5` and `1/1/7` dropped together at 01:33:32 UTC after six days of clean traffic (63.4M packets in, 1 CRC) and stayed down through four host power cycles, a host bounce and a switch-side `shutdown`/`no shutdown`. Nothing had changed on either end: no admin login on dsw1 since 2026-09-08 12:52, no SEL entry on the host since 09-08 00:31, card NV FEC `device-default` on all four port entries, firmware `14.32.10.10`, boot ISO 0.3.8 with no `fec =` line and the self-heal off. The switch received healthy light throughout (`+0.64` and `−1.53 dBm`) and never achieved PCS lock. Walking the port through `no fec` → `CL91-RS` → `CL74-FC` → `CL108-RS` brought both up at 25G **on the final stage — the value they had been configured with all along**, so the FEC value was never wrong; the transition is what re-programs the serdes. Second occurrence of the signature (see 2026-09-07), and it reproduces on every peer power-off.

### Changed
- **refactor(ops): the switch-side scripts move to their own repo, `dswfecfix`.** `scripts/fec-cycle.sh`, `scripts/port-latched.sh|.py` and `scripts/fec-watchdog.sh` are removed here and superseded by a static Rust binary that runs **on dsw1 itself** under cron, covering all 48 ports with a bounce → FEC cycle → autoneg-toggle ladder and a backoff that never gives up. It needs no password: `cpsusers` can write `fec`, `enabled` and `auto-negotiation` through CPS directly. This is a switch defect, not a stormbootx one, and two implementations of the same recovery would be exactly the second place for the answer to live that this project's own history warns about. Recoverable from history; the shell versions worked and are what proved the mechanism.

### Documentation
- **docs:** README documents the intent step. CLAUDE.md's Build section uses `sc-build` instead of `ssh root@dev.g8.lo` and names the full build-and-test command. The module map gains `intent.rs`, and the work plan notes that stormblock#123 is closed.
- **docs: module comments in `main.rs` and `blockio.rs` said "firmware boots it".** They predated the chain-load (2026-09-05). They now say the agent loads the attached ESP's `BOOTX64.EFI` itself and why. Comment-only change.
- **docs: README rewritten from the code.** Step-by-step as `run()` executes it; the exact SMBIOS placeholder list; the three-phase socket open (existing address → wait for platform DHCP → own `EFI_DHCP4` client) with its 30 s budget; the NVMe/TCP specifics (no PDU digests, MDTS formula, 64 KiB/512 KiB bounds); the full `stormboot.conf` key table with compiled defaults; the failure console's commands; what the agent writes at boot, including that it switches any `STATIC` IP4 policy to `DHCP`, which the old README never mentioned; and what is in the code but inactive (`USE_REGISTRY`, the self-update helpers, the switched-off FEC self-heal). Corrects this morning's edit, which said `--iso` writes an ISO *as well as* the `.img` (it is instead). Packaging (`build-boot-agent.sh`) is now a short subsection under Build rather than a section of its own.
- **docs: README and CLAUDE.md caught up with the code.** The README still said "not yet run on hardware" and described the boot as "publish BlockIO and the firmware boots it"; both have been wrong since 2026-09-05. Now documented: the two-stage chain (stormbootx attaches, the image's `BOOTX64.EFI` — stormuefi on stormcos — selects and boots a pallet; a locally installed node runs stormuefi alone), why chain-load and the strict vendor-node ESP match, identity via SMBIOS types 1→2→3 with placeholder rejection and the `tag =` override, multi-NIC ranking and the DHCP fallback, Proxmox's OVMF as the working emulator, the fall-through console, `--iso`/`--fec` and the `tag`/`fec` config keys, the real binary size (~110 KB, not 57 KB), and the module map (`dhcp4`, `shell`, `mlxfec`, `sha256`). CLAUDE.md notes that the FEC work's `#7` references do not match GitHub #7 (boot identity), and lists #8–#11. stormboot4bios is named as the planned legacy-BIOS counterpart.
- **docs(#3):** work plan records why the local-disk skip is still blocked — stormblock#123 (installed disks have no ESP to boot), stormcos#30 (no installed marker), and the compare key, an owner decision. Notes that `GET /synonyms/boothost/<tag>` names the intended golden without minting a clone, and that #11's rule (new golden **and** requested) supersedes "different → reinstall".

## [v0.3.8] — 2026-09-07

### Added
- **feat(config): `fec = MODE` on the media, and `--fec MODE` to build a recovery stick (#7).** Stated in `stormboot.conf` and read by `config::stated_fec()` before the network is touched, it writes the ConnectX NV FEC override once and warm-resets. Needed because the v0.3.7 shell command is only reachable *after* the attach fails, and on a machine with no link that means sitting through four DHCP timeouts before the prompt appears — with the SOL session dropping mid-boot more often than not. A recovery stick does it unattended, on the first boot, with no console at all. **Absent from every normal stick, and that is the point:** this is an operator saying so on one piece of media, not the boot path inferring it from link state, which is exactly the distinction step 2b exists to draw. An unparseable value is ignored rather than guessed at.

## [v0.3.7] — 2026-09-07

### Added
- **feat(shell): `fec [MODE]` and `reset` — the operator-driven way back (#7).** `fec` alone reads every ConnectX port's current and next-boot FEC; `fec default|rs|fc|off|autoneg` writes the NV override; `reset` warm-resets so firmware re-reads it. This is now the **only** thing in stormbootx that writes FEC, and a person has to type it. Needed because switching the self-heal off in v0.3.6 stops the write recurring but does not undo the one already on the card: C2NR0Q2 booted v0.3.6 and reported `02:00.0/02:00.1 ConnectX-4 Lx port 1/2: current rs, next boot rs` on all four entries — the self-heal's write, confirmed on the metal. Both ports lit and neither linked against a switch on `fec CL108-RS`, so the card's NV `rs` (TLV value 2) is not the same RS the S5148F means by CL108. `fec default` restores value 0, which is what carried these links for 16 h 51 m before anything wrote to them.

## [v0.3.6] — 2026-09-07

### Fixed
- **fix(fec): switch off the boot-time FEC self-heal (#7).** The step that pinned the ConnectX NV FEC override to RS and warm-reset when every 25G port read link-down no longer runs. Its first live firing is the R230's last: on 2026-09-07 both of C2NR0Q2's 25G ports (dsw1 `1/1/5` and `1/1/7`) dropped together at 16:22 UTC and never came back, after **16 h 51 m of continuous link** on a fabric already correctly set to `fec CL108-RS`. dsw1 was not involved — up 4 days, no login since the previous evening, FEC `CL108-RS` configured *and* operational on all 48 ports, uplinks forwarding throughout. The card stayed powered with one port lasing at −2.1 dBm without PCS lock and the other dark, which is a card-configuration state, not a fabric one. The trigger is the defect: `matched_all_down` samples `snp.media_present` **once, with no settle wait**, so a healthy card probed early enough in UEFI reads all-down — the exact trap `ensure_available` already documents and retries around, because a 25G RS link needs seconds after a reset and *time was the answer*. The write self-limits (skipped once FEC is already RS), which is why this cost one bad write and not a boot loop. There was nothing to fix regardless: the ConnectX-4 Lx device-default *negotiates* cl108-rs, so a correct fabric matches it with no card-side change. `mlxfec` keeps the write path and `apply(None)` still reports current/next-boot FEC per port at boot.

### 2026-09-06
- **docs:** the bring-up history's item 4 recorded `fec off` on all 48 dsw1
  SFP28 ports as the fix for the 25G link-down; that was the wrong conclusion
  and the change that later broke the fabric (ports dark for days, faults on
  the links that came up). Rewritten to name it as the breaking change and to
  point at the `#7` correction: switch ports on `fec CL108-RS`, card untouched.

### 2026-09-06
- **fix(tcp4): stop running our own DHCP on every NIC before the platform answers.** `connect_within` ran its own EFI_DHCP4 client on all interfaces (four failing rounds, "no client reached BOUND") before waiting for the platform DHCP that `request_dhcp` had already kicked off — which is the path that actually works. Swapped: wait for the platform lease first (the common case), then our own client only as a last resort when the platform produced nothing in the whole budget (STATIC policy or no EFI_DHCP4). Same fallback, no noisy failing rounds when the platform was about to answer.
- **feat(fec): self-heal when the 25G ConnectX links are down (#7).** If every recognised ConnectX 25G port is link-down after the stack binds (matched by the interface device-path PCI device/function against the card BDFs — never a 1G onboard NIC), stormbootx pins the card FEC override to RS and warm-resets once. Idempotent: skipped when FEC is already RS, so it resets at most once then falls through instead of looping; a machine with any live 25G link never reaches it. Read path stays the boot diagnostic.
- **RESOLVED (#7): the flaky 25G links were switch-side, not the card.** The Dell S5148F fabric was pinned to `fec off` while the ConnectX-4 Lx device-default negotiates cl108-rs; setting the switch to `CL108-RS` (a standalone, uppercase OS10 interface command) matched both ends and every SR link came up stable, including a port dead for days, with no shut/no-shut. Rolled to all 48 SFP28 ports. `mlxfec` is kept **read-only** (`apply(None)`) — a boot-time FEC diagnostic. The proven write path (`apply(Some(Fec::Rs))`) is retained but uncalled: the card negotiates RS on its own.
- **fix(fec): correct OperationTlv dword 1 bit layout (#7).** With the parked cap9 lock cleared, the MNVDA access-register ICMD came back status 4 (bad parameter). The OperationTlv dword 1 mirrored its fields — tlv_class at bit 24, method at 17, register_id at 0 — where packets_layout.h places tlv_class[0:8), method[8:15), register_id[16:32). Dword 0 (Type[27:32), len[16:27)) was already right; only dword 1 was wrong. Now `register_id<<16 | method<<8 | 1`.
- **fix(fec): clear the parked cap9 semaphore and take the window (#7).** The R230 boot showed the Mellanox UEFI driver parks cap9 for its whole lifetime (held value 0x3/0x7, vsec @ 0xc0 — a good read, not 0xffffffff), so mlxconfig-style access never gets in cooperatively. It parks the lock to keep tools out but does not use the address/data window itself (its path is the HCA command queue), so after waiting out a genuine holder, a parked ticket is cleared and retaken. Guarded to a plausible ticket, never a dead bus (0x0/0xffffffff). Still read-only (want=None): only the FEC is read.
- **fix(fec): report the stuck VSC semaphore value; drop the build-count stamp.** The FEC scan reached the card (confirmed ConnectX-4 Lx on the R230) but the VSC semaphore never read zero. The error now prints the held value and the VSC offset, to tell a driver-held semaphore (small non-zero ticket) from a bad read (0xffffffff). Version now increments per build (0.3.1) instead of a separate build counter.
- **build: monotonic build number in the banner.** The stamp was just the short SHA, which does not order — `7141486` vs `1a9e601` gives no clue which is newer. Prepend the git commit count (`b<n>-<sha>`), so every commit-then-build shows a higher `b<n>` and the console always says which build is newest.
- **fix(fec): open the PCI root bridge with GetProtocol, not exclusively (#7).** `mlxfec::apply` opened `EFI_PCI_ROOT_BRIDGE_IO` exclusively; an exclusive open makes UEFI `DisconnectController` every BY_DRIVER agent under the bridge — PciBusDxe and the NIC drivers with it — so running before `tcp4` tore down the network stack (both NICs down) and often failed outright when PciBusDxe would not detach mid-boot (empty FEC output, and the boot could not attach). Borrow the interface with `GetProtocol` instead; nothing is disconnected.
- **build: `--iso` output on `build-boot-agent.sh`.** The hand-built El Torito UEFI ISO the iDRAC mounts over NFS had no script — reconstructed from the working ISO (`esp.img` as the no-emul UEFI boot image, `.efi` and `stormboot.conf` also loose in the tree) and folded into the build script, reusing the same ESP as the raw `.img`. `--iso` writes `/build/images/stormbootx.iso`.
- **feat: wire `mlxfec` into the boot, read-only first (#7).** The FEC module was written but never compiled — declared `mod mlxfec` and called `mlxfec::apply(None)` right after identity, before the network is used. It names every ConnectX on the bus (`15b3:XXXX <model>`) and prints each port's current and next-boot FEC, so the exact silicon and its FEC state are on the console before any write is enabled. Nothing is written and no reset is issued in this mode; an unrecognised card is named and skipped. Placed before `tcp4` because the eventual write path warm-resets the card and that must happen before the link is needed.
- **feat: `tag = <id>` in `stormboot.conf` states the machine's identity (#9).** A stated tag wins over anything SMBIOS says. Discovery is a convenience for a machine nobody has told; one that has been told should not have its answer second-guessed by firmware. It is also the only way to bench-test a box as another host without touching the boot server, and the only way to name a board whose SMBIOS serial is a placeholder.
- **feat: identity falls through the SMBIOS structures that actually carry it (#7).** Type 1 (System) covers Dell, HPE, Lenovo and Cisco — the same field, named differently by each. Type 2 (Baseboard) is second because the ODM boards commonly leave the system serial as a placeholder and burn the real number into the baseboard; Type 3 (Chassis) catches the remainder. Placeholders are now rejected rather than used: `Default string`, `To be filled by O.E.M.`, `System Serial Number`, all-zero and the rest are shared by every board of a model, so a node claiming one boots as somebody else. The console line names which source answered, because a machine identified by one thing and later re-identified by another is a failure nobody connects to a hardware change unless it was on screen the day it worked.

### 2026-09-05
- **COMPLETE: full diskless boot on real hardware.** A PowerEdge R230 (service
  tag C2NR0Q2) booted stormcos end to end over 25 GbE NVMe/TCP: stormbootx read
  the service tag, claimed `boothost/C2NR0Q2`, attached the 4K golden from
  forge, published it as `EFI_BLOCK_IO`, and chain-loaded `\\EFI\\BOOT\\
  BOOTX64.EFI` — which is stormuefi 0.5.2, now finding all 4 pallets (kernel1/
  system1/kube1/data1), verifying the manifest, and starting Linux
  6.17.1-300.fc43. The mlx5 25G port came up and stormcos began bridging. Every
  fix in v0.3.0 plus the chain-load, strict-ESP, 4K image geometry (stormcos#31)
  and stormuefi GPT-LBA probe (stormuefi 0.5.2, stormcos#32) converged in one
  boot. stormbootx's job — get a machine from firmware to a booting OS image
  over the network, with nothing local — is proven.


### 2026-09-05
- **fix (blockio): chain-load, and boot only the attached disk.** The agent now
  loads `\\EFI\\BOOT\\BOOTX64.EFI` off the attached image's ESP and starts
  it, instead of publishing a block device and hoping the firmware boot manager
  picks it up (it does not — a disk that appears mid-boot-option is not in
  BootOrder, so the machine dropped to setup). Two parts: a vendor device-path
  node is installed on the published handle so EDK2's PartitionDxe will bind and
  parse the GPT (BlockIO alone is skipped on real firmware; OVMF was lenient and
  hid this), and the ESP is matched **strictly** by that vendor node — an early
  loose version booted a stale Windows install off a local SAS disk instead of
  the image, which a boot agent must never do.
- **milestone: the chain-load hands off to stormcos's own bootloader.** On the
  R230, stormbootx started `\\EFI\\BOOT\\BOOTX64.EFI` off the attached
  image and it was `stormuefi 0.5.1`, which ran and took over — the full path
  is proven: tag → claim → attach → publish → chain-load → stormcos's loader.
- **diagnostic (stormcos#31):** `stormcos-sno-10.22` is built for **512-byte
  sectors** but served on a **4096-byte-block namespace**, confirmed at every
  layer: the GPT header is at byte 512 (zeros at 4096), and each pallet
  superblock's `STORMPAL` magic sits at `LBA*512`, not `LBA*4096`. So stormuefi,
  reading the media at its 4096-byte block size, finds 0 pallets and exits. The
  image is intact; the geometry is wrong for how it is served. stormbootx read
  the 4096-byte block size from the namespace and published it faithfully — the
  fix is to compose the golden at 4096-byte geometry. Not a stormbootx bug.


### 2026-09-05
- **milestone: first complete NVMe/TCP attach on real hardware.** A Dell R230
  (service tag C2NR0Q2) booted the agent over iDRAC virtual media and attached a
  32 GiB clone from forge over a 25 GbE Mellanox port: `claimed a clone of this
  machine's image`, `namespace 8388608 blocks x 4096 bytes`, `transfer 128 KiB
  per command (controller MDTS 5)`, `blockio published`, `RESULT: remote image
  is a local disk`. Every v0.3.0 fix confirmed on metal in one boot — the
  4096-byte LBA read from FLBAS, the MDTS-derived transfer size, multi-NIC
  selection, and the service-tag claim end to end. The three-day bring-up hit
  five walls (UEFI stack disabled, wrong-NIC `NO_MAPPING`, `GlobalSlotDriver`
  hiding both add-in cards, a switch/Mellanox FEC mismatch, and a red-herring
  DHCP relay), every one infrastructure or firmware rather than the binary. See
  the Status section in CLAUDE.md.


### 2026-09-04
- **fix (tcp4): try every network interface, not the first one.** `connect_within`
  took `handles.first()` and never looked at the others. A server has more than
  one NIC — a 1 GbE management port and a 25 GbE data port — and each carries its
  own network stack, so that was a coin flip. Landing on the port with no cable
  produces exactly the symptom seen on the Dell: `tcp4 : available`, because
  *some* interface has a stack, then `NO_MAPPING` forever, because *that* one has
  no link and never will. No amount of waiting fixes a socket on the wrong NIC.
- **feat (tcp4): try the fastest interface first.** This is the storage path, so
  the NIC that matters is the one somebody wired for it. Interfaces are ranked
  before any is tried: link state, then descending MTU, then enumeration order.
  MTU stands in for speed because it is the honest signal available — 9000 means
  somebody configured that port for storage, 1500 means they did not — and
  because it costs nothing, coming from the SNP mode `EFI_TCP4.GetModeData`
  already returns. No `EFI_ADAPTER_INFORMATION_PROTOCOL`, which is another
  optional stack. A port with no media is ranked last rather than skipped: SNP
  may not know, and dropping the only working interface is worse than one extra
  attempt.
- **feat (dhcp4): get an address ourselves instead of hoping firmware did.**
  `Configure` with `use_default_address` needs the platform's IP4 driver to
  already hold an address, i.e. somebody else's DHCP client to have run. On a
  server that is not a given — the policy may be `STATIC`, or the platform may
  only run DHCP as part of a PXE attempt nobody asked for — and the symptom is
  `NO_MAPPING` with nothing to wait for. `EFI_DHCP4_PROTOCOL` is now driven
  directly and the lease goes into `Tcp4ConfigData` as an explicit
  `station_address`, so nothing downstream depends on the platform's IP4 setup.
  Matched by MAC, since a DHCP4 and a TCP4 binding on the same NIC are different
  handles. A **fallback**, never the first move: DHCP4 is an optional stack, so
  a machine whose firmware lacks it is exactly as well off as before.
- **feat (tcp4): ask the platform to run DHCP before waiting on it.**
  `EFI_IP4_CONFIG2`'s policy is set to `DHCP` on every interface not already on
  it, so leases are in flight everywhere while the retry loop runs.

### 2026-09-03
- **fix (tcp4): wait for the network stack instead of asking once.** On the Dell
  (C2NR0Q2), same firmware and same boot session, the *first* boot option
  reported `EFI_TCP4 is not present` and the *second* — seconds later — found it
  available and already bound. `ensure_available` ran one `ConnectController`
  pass and checked immediately, so a platform that had not yet dispatched the
  NIC's driver was recorded as one that carries no network stack at all.
  `ConnectController` cannot bind a driver the platform has not loaded, so more
  passes were never the answer: it now retries the full pass every 250 ms for up
  to 5 s and reports how long it took, which also tells the two candidate causes
  apart — a driver dispatched late, or a stack that binds asynchronously. The
  window is spent only on a machine that was going to fail anyway, against a
  boot that falls through to the local disk because the network was a moment
  late, which is a machine nobody provisioned. `tcp4probe` reports the new
  verdict too.
- **verified: the UEFI network stack is a setup switch, and flipping it works.**
  With it enabled the Dell reports `tcp4 : available`, already bound.
- **feat (smbios): print the model next to the service tag.** Whether a platform
  carries the TCP/IP driver stack at all is a per-*model* fact — the first
  hardware run stopped at `EFI_TCP4 is not present` — so the console now names
  the machine it is running on, which makes that a note someone can write down
  against a model rather than against one machine. Manufacturer and product come
  from SMBIOS Type 1 offsets 0x04 and 0x05.
- **fix (smbios): bounds-check the Type 1 field offset.** A short Type 1 is
  legal, the fields having been added over successive SMBIOS versions, and
  reading past the structure's own length walks into the string table and
  returns whatever byte sits there as a string index.
- **verified: the agent runs on real hardware.** A Dell (C2NR0Q2) booted it from
  USB and read its own service tag out of SMBIOS with no network, no DHCP and no
  BMC. It stopped at `EFI_TCP4 is not present`, after the full
  `ConnectController` pass — the UEFI network stack disabled in firmware setup,
  not a fault in the binary.

## [v0.3.0] — 2026-09-03

The release that stops asking the network where to boot and starts asking the
appliance which image is this machine's. First code to run on real firmware.

### Breaking
- **DNS discovery is gone — the code, not just the default.** `src/dns.rs`,
  `scripts/publish-portal-dns.sh` and `tests/dns-wire/` are removed, along with
  the `zone` and `discover` settings and `Defaults.zone`; `config::resolve` no
  longer takes a `note` callback because nothing in resolution talks to the
  network any more. Discovery was the default while the portal was the thing a
  machine had to be told. The portal is now a fixed appliance address and the
  question worth answering is *which image*, which the service tag answers
  against that appliance — so DNS in front of it was a second place for the
  answer to live, a resolver that had to be right before a machine could boot,
  and a timeout on every boot in a zone nobody published (`storm.lo` does not
  exist on the g8 resolver). This reverses #1 and is in history if a network
  ever needs one image booting everywhere with no per-network config. A stick
  carrying `zone` or `discover` is now unaffected by either.

### Added
- **A machine claims its own image by service tag (#4).** Which image a machine
  boots is a fleet decision and it lives next to the images, as a
  `boothost/<service tag>` synonym on the storage engine rather than on the
  media or in DHCP. `POST /api/v1/synonyms/boothost/<tag>/claim` returns a
  copy-on-write clone of the assigned golden *and* the address, NQN and NSID
  reaching it, in one request — so moving a box to a new version is a `PUT` on
  its name, with nothing on the stick to change and nobody visiting the machine.
  Keyed on the service tag because that names the chassis and survives a NIC
  being swapped. `api_port` (default 9090) says where the engine API is;
  `claim = no` opts a stick out. Verified against forge: `boothost/C2NR0Q2` →
  `stormcos-sno-10.22`, claim answers 201, and that exact body parses correctly.
  **A claim that fails is not a failed boot** — no synonym, a 404, an engine
  that is down: the console says which and the boot continues on whatever
  resolution produced, because a claim that fails must not be what keeps a
  fleet down.
- **SHA-256 in-tree** (`src/sha256.rs`), the half of #2 that waited on nothing.
  `EFI_HASH2` is an optional driver stack, the same trap `EFI_HTTP` already set
  here. Streaming, so the update path can hash a file as it reads it rather
  than holding a whole payload in pool. `Digest::matches_hex` tolerates a
  `sha256:` prefix, either case and surrounding whitespace, and nothing else:
  #2 reads "not a match" as "do not swap". It names no `crate::` item and
  touches only `core`, so `rustc --edition 2021 --test src/sha256.rs` runs the
  FIPS vectors despite the crate having no host target — 7 tests, 0 failed.
- **An attach is read in either spelling.** sbregistry answers `address`/`port`;
  stormblock answers `traddr`/`trsvcid` inside an `addresses` array. Both are
  accepted rather than one being chosen, because the alternative is a boot path
  that fails on a field name while the two ends move independently.

### Fixed
- **The transfer size inverted on a jumbo path.** `chunk_for_mtu` sized a
  command so one reply landed in one frame, so a 9000 path rounded down to
  **8 KiB** while a 1500 path took the 64 KiB fallback — eight times less data
  per round trip on the faster network. The frame argument does not survive
  contact with TCP: NVMe/TCP rides a byte stream, the stack segments it to the
  MSS and IP never fragments it. `read` keeps one command outstanding, so
  throughput is transfer ÷ RTT and bigger is strictly better up to what the
  controller accepts. It now asks — Identify Controller (CNS 01h) after `CC.EN`
  gives MDTS in `CAP.MPSMIN` pages, capped at 512 KiB and floored at one block;
  MDTS 0 or a silent controller keeps the 64 KiB every controller accepts.
  Against the stormblock target (MDTS 5, MPSMIN 0) that is **128 KiB per
  command instead of 8 KiB**, 16× the bytes per round trip. The MTU is still
  read and printed, and the console says `jumbo` when it sees one.
- **A transfer shorter than one block could wrap.** CDW12 carries NLB as a
  0-based count, so a limit below the block size computed `blocks - 1` on zero.
  Reachable on a namespace reporting a block size above the transfer limit,
  which the format permits up to 64 KiB.
- **`config::write_file` claimed to truncate and did not.** `FileMode::
  CreateReadWrite` opens an existing file without truncating, and seeking to
  the new end does not shorten it, so a shrinking rewrite left the tail of the
  previous file behind — a stale `stamp` or `portal` line surviving past the
  value that replaced it is a machine attaching somewhere nobody chose. Latent
  until #2 calls it.

### Changed
- **`Cargo.lock` is tracked.** It was neither committed nor ignored, so every
  build resolved fresh — and the whole dependency surface here is two crates
  that move: a build offered `uefi` 0.40 against the 0.39 the code was written
  for. A firmware binary should not change because a dependency did while
  nobody was looking.

### Documentation
- **The network path runs under Proxmox OVMF.** `tcp4probe` on VM 2062 reports
  every network protocol absent as found and all nine present after a
  `ConnectController` pass, then configures a TCP4 child. Fedora's OVMF cannot
  do this, which had left the network path with no emulator; Proxmox's build
  carries HTTP boot and so carries TCP4. A Proxmox VM can present a service tag
  too — `smbios1` takes a base64 `serial=`, the SMBIOS Type 1 field the agent
  reads, empty unless set.
- The README claimed stormblock exposes no discovery controller. It does —
  `DISCOVERY_NQN`, log page `0x70`, `CNTRLTYPE=2`.

## [v0.2.0] — 2026-09-02

### Breaking
- No failure stops the boot any more (#3). Every path — no service
  tag, no TCP stack, no resolver, no portal, a target that refuses — falls
  through to the local disk, because a boot path that needs the network in
  order to boot *without* the network turns one provisioning outage into a
  fleet outage. The console says which case it is, and `blockio::local_disks`
  counts what there actually is to fall back to so the message is honest: five
  seconds when a local disk exists, thirty when nothing does and a human is
  genuinely needed.

### Added
- The portal is discovered over DNS (#1). `_nvme-disc._tcp.<zone>`
  SRV and TXT, resolved over DNS/TCP (RFC 7766) through the existing `tcp4.rs`,
  against the resolvers `EFI_IP4_CONFIG2` holds from DHCP. Resolution order is
  now config file, then DNS, then the compiled floor; a `portal` line in the
  file pins a machine and turns discovery off.
- `scripts/publish-portal-dns.sh` publishes the A/SRV/TXT records to a
  network's microdns, and `tests/dns-wire/` exercises the wire parser — the one
  part of this that can be tested without a machine to boot — against a real
  resolver and against compression pointers, pointer loops, priority/weight
  selection and every truncation of a valid answer.
- `Tcp4Socket::connect_within` bounds a connect, so a resolver that is
  not there costs five seconds rather than thirty. The attach keeps the long
  budget: by then there is nothing to fall through to.
- `tcp4probe`, a second UEFI binary (24 KB) that answers "will
  stormbootx run on this server model?" before anyone writes a stick (#5). It
  surveys the nine protocols of the network stack layer by layer, runs a
  `ConnectController` pass if TCP4 is missing, surveys again, then creates and
  configures a TCP4 child — because presence is necessary and not sufficient.
- `stormbootx` binds the firmware's own layered network drivers before
  declaring `EFI_TCP4` absent (#5). Drivers that are built in but unbound are
  the likeliest cause on enterprise firmware and the fix for them is free; the
  console says which of the three ways TCP4 turned out to be reachable.

### Fixed
- `scripts/build-boot-agent.sh` pointed `cargo build` at
  `crates/stormbootx/Cargo.toml`, which does not exist in this repo — the script
  could not have built anything. It now takes `--pin` (write a portal and
  disable discovery) and `--probe` (a stick that boots `tcp4probe`), and
  defaults to a stick that names no target at all.
- The NVMe transfer size is derived from the path MTU rather than a
  hand-edited constant (#6). `EFI_TCP4.GetModeData` reports the link MTU; a
  jumbo path gets a command sized to one frame (8 KiB at MTU 9000) and every
  other path gets 64 KiB, which is faster where nothing aligns to a frame
  anyway because this client has no read pipelining. The chosen size and the
  MTU it came from are printed on the console.

### Documentation
- Build is warning-free, so a new warning is visible as one.
- Project `CLAUDE.md` (build, module map, load-bearing facts, work plan)
  and this changelog.

## [v0.1.0] — 2026-09-02

### Added
- `stormbootx`, a UEFI NVMe/TCP boot extension: read the service tag out of
  SMBIOS, attach a remote image over `nvme-tcp://`, publish it as
  `EFI_BLOCK_IO_PROTOCOL` and let the firmware boot it.
- `smbios.rs` — SMBIOS type 1 serial number, read with no network.
- `tcp4.rs` — a blocking socket over `EFI_TCP4_PROTOCOL`.
- `nvme.rs` — NVMe/TCP initiator: ICReq/ICResp, Fabrics Connect, admin and I/O
  queues, R2T/H2CData writes.
- `blockio.rs` — install `EFI_BLOCK_IO_PROTOCOL` and `ConnectController`.
- `registry.rs` — claim an image from sbregistry over plain HTTP on TCP4.
- `config.rs` — read the target from `\stormboot\stormboot.conf` on the volume
  found via `EFI_LOADED_IMAGE_PROTOCOL`.
- `scripts/build-boot-agent.sh` — build the GPT/ESP boot image.
