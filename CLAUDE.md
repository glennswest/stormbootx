# CLAUDE.md — stormbootx

A UEFI application that attaches a remote image over NVMe/TCP, publishes it
as `EFI_BLOCK_IO_PROTOCOL` so the firmware's partition and FAT drivers see its
GPT and ESP, and chain-loads the image's `\EFI\BOOT\BOOTX64.EFI`. ~320 KB,
`no_std`. It carries its own TCP/IP (smoltcp on SNP, #56), so the one thing it
needs from the firmware's network side is a NIC driver's `EFI_SIMPLE_NETWORK`.

**It is stage one of two, not a duplicate of stormuefi.** stormbootx answers
*which image* and attaches it; the `BOOTX64.EFI` it starts on a stormcos image
is **stormuefi**, which selects, verifies and boots a pallet off that disk and
has no network code at all. A node booting from its own drive runs stormuefi
alone. Legacy BIOS is **stormboot4bios** (planned, own repo; both stages in one
loader; it will link `crates/nvme-tcp-initiator`, #10).

Read the cross-project rules in `../CLAUDE.md` first — in particular **build
with `sc-build` after pushing, never on this VM and never as root**, and
scratch files go in `tmp/`.

## Build

Push first, then `sc-build` from this checkout. It builds the pushed commit
on a fresh build VM as `stormbuild`. There is no checkout there, and no `ssh root@`.
The plain `cargo build && cargo test` default does not suit a `no_std` UEFI
crate, so name the command. This builds the five binaries, runs the nineteen
host suites and the initiator crate's tests, boots `espprobe` and stormbootx under OVMF, boots an ISO's
`startup.nsh` from two EFI Shells, and runs the self-update's boots:

```bash
sc-build 'cargo build --release --target x86_64-unknown-uefi && mkdir -p t && \
  rustc --edition 2021 --test src/intent.rs -o t/intent-test && ./t/intent-test && \
  rustc --edition 2021 --test src/sha256.rs -o t/sha256-test && ./t/sha256-test && \
  rustc --edition 2021 --test src/universal.rs -o t/universal-test && ./t/universal-test && \
  rustc --edition 2021 --test src/dnsname.rs -o t/dnsname-test && ./t/dnsname-test && \
  rustc --edition 2021 --test src/esp.rs -o t/esp-test && ./t/esp-test && \
  rustc --edition 2021 --test src/sntp.rs -o t/sntp-test && ./t/sntp-test && \
  rustc --edition 2021 --test src/manifest.rs -o t/manifest-test && ./t/manifest-test && \
  rustc --edition 2021 --test src/installconf.rs -o t/installconf-test && ./t/installconf-test && \
  rustc --edition 2021 --test src/inventory.rs -o t/inventory-test && ./t/inventory-test && \
  rustc --edition 2021 --test src/pcibus.rs -o t/pcibus-test && ./t/pcibus-test && \
  rustc --edition 2021 --test src/logwire.rs -o t/logwire-test && ./t/logwire-test && \
  rustc --edition 2021 --test src/command.rs -o t/command-test && ./t/command-test && \
  rustc --edition 2021 --test src/distmedia.rs -o t/distmedia-test && ./t/distmedia-test && \
  rustc --edition 2021 --test src/bootrec.rs -o t/bootrec-test && ./t/bootrec-test && \
  rustc --edition 2021 --test src/wipe.rs -o t/wipe-test && ./t/wipe-test && \
  rustc --edition 2021 --test src/litehandoff.rs -o t/litehandoff-test && ./t/litehandoff-test && \
  rustc --edition 2021 --test src/gptfix.rs -o t/gptfix-test && ./t/gptfix-test && \
  rustc --edition 2021 --test src/spcr.rs -o t/spcr-test && ./t/spcr-test && \
  rustc --edition 2021 --test src/installed.rs -o t/installed-test && ./t/installed-test && \
  cargo test -p nvme-tcp-initiator && cargo clippy -p nvme-tcp-initiator --all-targets -- -D warnings && \
  R=${CARGO_TARGET_DIR:-target}/x86_64-unknown-uefi/release && \
  tests/esp-ovmf.sh $R/espprobe.efi $R/tcp4probe.efi && \
  STORMNIC_DRIVERS="virtio mlx5 e1000e igb realtek" scripts/build-nic-drivers.sh $PWD/t/nd && \
  VIRTIO_EFI=t/nd/stormnic-virtio.efi MLX5_EFI=t/nd/stormnic-mlx5.efi E1000E_EFI=t/nd/stormnic-e1000e.efi IGB_EFI=t/nd/stormnic-igb.efi tests/net-ovmf.sh $R/stormbootx.efi $R/tcp4probe.efi && \
  tests/pin-conf.sh $R/stormbootx.efi && \
  scripts/build-boot-agent.sh --iso --binary $R/stormbootx.efi --media shelltest --output $PWD/t/s.iso && \
  LAYOUT=cd-last tests/shell-ovmf.sh t/s.iso old "media       : shelltest" && \
  LAYOUT=cd-last tests/shell-ovmf.sh t/s.iso ovmf "media       : shelltest" && \
  STALE_GUARD=1 LAYOUT=cd-last tests/shell-ovmf.sh t/s.iso old "media       : shelltest" && \
  STALE_GUARD=1 LAYOUT=cd-last tests/shell-ovmf.sh t/s.iso ovmf "media       : shelltest" && \
  LOCAL_EFI=$R/tcp4probe.efi LIMIT=120 tests/shell-ovmf.sh t/s.iso old "from the local disk" "handing over to the local disk" "EFI\BOOT lists" && \
  STALE_DISK=1 LOCAL_EFI=$R/tcp4probe.efi LIMIT=120 tests/shell-ovmf.sh t/s.iso ovmf "from the local disk" "handing over to the local disk" "EFI\BOOT lists" && \
  SECOND_CD=1 SCREEN_PNG=1 LIMIT=180 tests/shell-ovmf.sh t/s.iso old "returning to what started it" && \
  SECOND_CD=1 LIMIT=180 tests/shell-ovmf.sh t/s.iso ovmf "returning to what started it" && \
  STALE_GUARD=1 SECOND_CD=1 LIMIT=180 tests/shell-ovmf.sh t/s.iso old "returning to what started it" && \
  tests/screen-ovmf.sh t/s.iso'
```

The suite is three jobs (#290): in one it passed sc-build's 60-minute limit,
and on 2026-12-29 the first of two did. All must pass. The media goldens and
the boots from them, the laptop and arm64 boots among them:

```bash
sc-build 'cargo build --release --target x86_64-unknown-uefi && mkdir -p t && \
  R=${CARGO_TARGET_DIR:-target}/x86_64-unknown-uefi/release && \
  tests/stick.sh && deploy/build-golden.sh stormbootx-stick $PWD/t/stick && \
  STORMBOOTX_FW_MEDIA=1 deploy/build-golden.sh stormbootx $PWD/t/fw && scripts/build-stormboot-serve.sh $PWD/t/serve && \
  tests/usb-layout.sh t/fw/boot/stormbootx-usb.img t/fw/media && ! tests/usb-layout.sh t/fw/boot/stormbootx.img && \
  NIC=virtio tests/media-ovmf.sh t/fw/boot/stormbootx-usb.img "media       : fw" "fallback    : none" && \
  deploy/build-golden.sh stormbootx-rustnic $PWD/t/rn && tests/usb-layout.sh t/rn/boot/stormbootx-rustnic-usb.img t/rn/media && \
  NIC=virtio tests/media-ovmf.sh t/rn/boot/stormbootx-rustnic-usb.img "media       : rustnic" "; stormnic-virtio.efi drives it" && \
  NIC=e1000e tests/media-ovmf.sh t/rn/boot/stormbootx-rustnic-usb.img "e1000e@976f0d5" "stormnic-e1000e 0.2.0: " "nic 0: driver stormnic-e1000e.efi" && \
  NIC=igb tests/media-ovmf.sh t/rn/boot/stormbootx-rustnic-usb.img "igb@6990341" "stormnic-igb 0.2.0: " "nic 0: driver stormnic-igb.efi" && \
  tests/laptop-ovmf.sh t/fw/boot/stormbootx.iso $R/tcp4probe.efi t/serve/stormboot-serve && \
  deploy/build-golden.sh stormbootx-mlx5test $PWD/t/mlx5 && tests/iso-layout.sh t/mlx5/boot/stormbootx-mlx5test.iso && \
  tests/usb-layout.sh t/mlx5/boot/stormbootx-mlx5test-usb.img t/mlx5/media && \
  NIC=virtio tests/media-ovmf.sh t/mlx5/boot/stormbootx-mlx5test.iso "mlx5@6d762b4 test" "stormnic drivers verbose" "stormnic-mlx5.efi started" "; stormnic-virtio.efi drives it" "ours      : no NIC here for stormnic-mlx5.efi" && \
  deploy/build-golden.sh stormbootx-arm64 $PWD/t/arm && \
  EFI_NAME=BOOTAA64.EFI tests/iso-layout.sh t/arm/boot/stormbootx-arm64.iso && \
  EFI_NAME=BOOTAA64.EFI tests/usb-layout.sh t/arm/boot/stormbootx-arm64-usb.img t/arm/media && \
  deploy/build-golden.sh stormbootx-arm64-disk $PWD/t/armdisk && \
  cargo build --release --target aarch64-unknown-uefi --bin tcp4probe && \
  ARCH=arm64 A64_GOLDEN_ISO=t/arm/boot/stormbootx-arm64.iso A64_GOLDEN_DISK=t/armdisk/boot/stormbootx-arm64-disk.img \
    tests/net-ovmf.sh t/arm/bin/stormbootx.efi ${CARGO_TARGET_DIR:-target}/aarch64-unknown-uefi/release/tcp4probe.efi'
```

The third (with `repro.sh`
since #292: the first had reached 3282 s; with `lite-ovmf.sh` since #293):

```bash
sc-build 'cargo build --release --target x86_64-unknown-uefi && mkdir -p t && \
  R=${CARGO_TARGET_DIR:-target}/x86_64-unknown-uefi/release && \
  STORMBOOTX_FW_MEDIA=1 REPRO_MEDIA="stormbootx stormbootx-rustnic stormbootx-disk stormbootx-rustnic-disk stormbootx-mlx5test stormbootx-arm64 stormbootx-arm64-disk" tests/repro.sh && \
  tests/repro.sh stormbootx-lite && \
  cargo build --release --target aarch64-unknown-uefi --bin stormbootx-lite && \
  tests/lite-ovmf.sh $R/stormbootx-lite.efi ${CARGO_TARGET_DIR:-target}/aarch64-unknown-uefi/release/stormbootx-lite.efi && \
  scripts/build-stormdist.sh $PWD/t/sd && tests/dist-ovmf.sh $R/tcp4probe.efi t/sd/stormdist && \
  tests/ping-ovmf.sh $R/stormbootx.efi && \
  tests/nicfail-ovmf.sh $R/tcp4probe.efi && \
  tests/update-ovmf.sh $R/tcp4probe.efi'
```

`deploy/build-golden.sh stormbootx-arm64` (#84) builds the agent for
`aarch64-unknown-uefi` and lays its ISO down with `BOOTAA64.EFI` and
stormnic-realtek (#172);
`iso-layout.sh` checks it. `ARCH=arm64 tests/net-ovmf.sh` (#84, since
stormcentral#604 put qemu-system-aarch64 and edk2-aarch64 on the template)
sources `tests/aavmf-boots.sh` after net-ovmf's stubs and boots under AAVMF
(QEMU `virt`, TCG, `-cpu max`, Fedora's `QEMU_EFI-silent-pflash.raw`: the
default build is DEBUG and its lines land in the middle of ours on the
PL011): the arm64 golden's ISO and the `-disk` golden's stick must start,
say `media : rustnic arm64 realtek@<pin>` and start their one driver,
stormnic-realtek built for aarch64 (#172: `STORMNIC_TARGET=aarch64-unknown-uefi
scripts/build-nic-drivers.sh`, the O6N's RTL8125/8126, taken from the board
firmware's driver as every family is since #202; QEMU has no Realtek, so
`no NIC here for stormnic-realtek.efi`); the golden's binary on a test ISO must claim from
the stub engine, set the RTC from the SNTP stub, attach the NVMe/TCP stub,
read the 96 MiB payload (tcp4probe for aarch64, as `BOOTAA64.EFI`) through
its BlockIO and start it, and the payload must read the hand-down back.

`tests/repro.sh` (#53) builds `stormbootx.efi` from two paths with two
`CARGO_HOME`s and requires the same bytes: `build.rs` links with `/Brepro`
and `/DEBUG:NONE` (lld-link's time stamp and PDB GUID), and
`scripts/cargo-repro.sh` remaps the checkout, target dir and `CARGO_HOME`
out of panic locations. Goldens and `build-boot-agent.sh` build through it;
any new build of a shipped `.efi` must too. `REPRO_MEDIA` (#130) builds
those media goldens twice, from two clones, and requires every file the
same: `build-boot-agent.sh` takes its dates from `SOURCE_DATE_EPOCH` (the
commit's time) and its FAT volume ID and GPT GUIDs from the medium's
contents; xorriso writes Rock Ridge with owner 0 (`-r`), `TZ=UTC`; the
stormnic drivers build remapped with `/Brepro`. The second build runs with
umask 077, another zone and (`unshare -r`) another uid. Nothing on a medium
may come from the clock, a random number or the build user.

`tests/lite-ovmf.sh LITE.EFI [ARM64-LITE.EFI]` (#272) boots `stormbootx-lite`
under OVMF from a GPT disk whose ESP holds the Lite contract
(`docs/lite-handoff.md`), with a real Linux EFI-stub kernel (the build VM's
`/usr/lib/modules/$(uname -r)/vmlinuz`, or `LITE_KERNEL`) and a newc
initramfs whose `/init` is `tests/lite-init.rs` (static musl): `good` must
print `lite-init: pid 1` and `/proc/cmdline` exactly the pinned line and
` lite.set=storm`;
`tampered` (a kernel byte changed after pinning), `nordinit` and
`nohandoff` are refused with no kernel started. With a second set in
`\storm\next` and `\storm\select` (#293): `try` twice on one disk (the new
set, then the old), `trypanic` (the trial panics and the machine comes back on
the old set by itself), `next`, `trybad`, `goodbad`, `readonly` and
`badselect`; the select file is read back off the disk after each. Both
builds must carry the text `storm/select`, which Lite's kernel-install looks
for. The arm64 build is checked
as a PE32+ aa64 EFI application only (no aarch64 kernel on the build VM).
StormKernel through it is unproven until Lite's exact-image run.

`tests/ping-ovmf.sh STORMBOOTX.EFI` (#217) boots stormbootx on QEMU's UDP
socket netdev with a Python peer on the other end (`tests/dhcp-peer.py
--tcp rst --ping`, shared with #271's boots). The peer serves DHCP
(10.9.0.10), ARP and a RST to every SYN, and then pings the lease while
stormbootx holds (`hold = forever`). Three of five echoes must be answered
(smoltcp's `auto-icmp-echo-reply`). slirp never pings its guest. It boots
twice with DHCP option 26 in the lease (#165): 9000, above OVMF's virtio
SNP, must read `mtu 1500 (DHCP offers 9000; the SNP of …`, and 1400 must
read `mtu 1400 (DHCP option 26)`.

Its third boot, `norouter` (#286), leases with router 0.0.0.0, the engine and
a second pinger off the subnet: no panic, the pings answered, `no route to`
the engine. net-ovmf's `norouter` is the two-NIC case, booting over the other.

`tests/nicfail-ovmf.sh PAYLOAD` (#231) rebuilds stormbootx with
`STORMBOOTX_NET_TEST_FAIL=0` (a test build: nic 0 fails after its exclusive
SNP open, Start and Initialize) and boots net-ovmf's `nicfail` with the
firmware's IPv4 stack on: stormbootx must say `nic 0: given back to the
firmware`, and the next boot option, the firmware's PXE on that NIC, must
lease and start the payload. It replaces `stormbootx.efi` in the target
dir, so it runs just before update-ovmf.

`tests/update-ovmf.sh` (#83) must stay last: it rebuilds `stormbootx.efi`
with an Ed25519 test key compiled in (`STORMBOOTX_UPDATE_TEST_KEY`) and boots
a writable GPT medium on a USB stick twenty times through
`tests/update-boots.sh`, sourced by `net-ovmf.sh` for its stubs (#89):
an `update =` naming a host must be looked up at the lease's DNS server
(#148);
stormcentral's real serial-1 manifest (`tests/fixtures/`, v0.14.0) verifies
and is declined as older than the running version, writing only `min = 1`,
then "declined here before" (#96); test releases carry the running version
with a `-test` suffix; bad
signature refused; serial 5 not taken while the medium's `name =` cannot be kept in `local.conf` (#237); serial 5 written, restarted, trial passed on the attach;
serial 5 `current`; serial 6 refused as another machine's canary, then taken
as this one's, retiring a driver; serial 7 refused for room; serial 8 (a
dead NVMe port in its conf) fails two trial starts and the third puts serial
6 back, first with a read-only `.prev` so the rollback stops with its
journal kept and nothing chain-loaded, then finished on the next start
(#229); the medium starts in the layout before #229 (`--no-launcher`), so
serial 5 is the migration to the launcher, and serials 6 and 8 are payloads
named by the boot record (two on the disk at most); `cut` is a trial whose
record was never written, put back by the payload the launcher starts; four
`launch-*` boots on a fresh launcher medium: the newest record, a torn one,
a payload off its hash, no record; a fresh FAT32 medium (#185) takes serial 5 and passes its trial; `restick` (#289) boots an ISO beside a real v0.35.0 stick, a launcher stick and a pinned one: the first two take serial 5, the third is left, and each passes its trial alone; beside them sticks laid down by the real v0.12.0, v0.24.0 and v0.43.0 (the blades', built by update-ovmf) do the same; `own-forge` (#289) passes a trial on the local disk when the portal is the machine's own lease, and `own-nodisk` does not. mtools
checks the disk after each boot, and `last.log`/`trial.log` on it (#213): the
failed trial's last start is kept and goes with the restored binary's claim.

`tests/net-ovmf.sh` (#56) boots stormbootx under OVMF with no firmware
network stack, against a stub engine, a stub NVMe/TCP target (4096-byte
blocks, a 96 MiB `BOOTX64.EFI`) and a stub SNTP server (#77: boot 1 must set
the RTC to 2031, boot 2's unsynchronised answer must set nothing). It runs twice: as shipped, and with the
firmware RNG and RDRAND/RDSEED masked (`rng : jitter`). The shipped boot's
ISO names an `update =`, which must be skipped as read-only (#83). With
`VIRTIO_EFI` (stormnic-virtio, built in the job) it boots three more times
(#108): stormnic-virtio must take a transitional and a modern-only
virtio-net NIC from OVMF's drivers and carry the claim and the attach, and an
older medium's `prefer_media_drivers` is named and ignored (#202: our drivers
only, no key).
Its `ebs` and `watchdog` boots (#219) tell tcp4probe what to do with an SMBIOS
OEM string (`-smbios type=11,value=tcp4probe:ebs`): call ExitBootServices
(stormbootx's line before it, its `every ExitBootServices handler returned`
line by port I/O within it, tcp4probe's own on COM1 after it, the screen's
bottom rows green and the handoff row poked in as done, #219) or hang before it (`handoff_watchdog = 15` must reset the
VM; the 15 s must be the value read at start, and `config.rs`'s `read from the boot medium with an image attached` line must not appear, #242). Its `httpboot` boot (#172) has no CD: `tests/bootvar.py` writes a
`Uri(http://…/httpboot.iso)` boot option and BootNext into OVMF's variable
store, the firmware's HTTP boot downloads the ISO into a RAM disk, and
stormbootx must say `media : a RAM disk`, decline the self-update for it,
claim, attach and start the payload. `httpimg` (#185) does it with the
FAT32 stick image, as `application/vnd.efi-img`. Never name a stub `http.py` (#173).

A boot that has not started stormbootx (its banner on serial) after
`START_LIMIT` (60) seconds never does (#124): net-ovmf and screen-ovmf print
the firmware's debug port's last 40 lines, what the guest (monitor: status,
RIP) and the host (QEMU's threads and wait channels, load, memory) are
doing, then boot it once more; only a second stall fails. The stall it
caught (2026-10-15, screen-ovmf) was OVMF in DXE looping ATAPI PACKET
commands at q35's emulated ATA CD (`-cdrom`), QEMU at 96% CPU; so the
tests attach the ISO as a `scsi-cd` on virtio-scsi with a bootindex, as
shell-ovmf always has (it never stalled). It was not PEI: the console
showed only its first 90 lines, which the debug port's PEI lines fill. A
failing boot prints the debug port's tail too. Never `-cdrom` in a test.

Its `portal-*` boots (#271) give the VM a second NIC, a UDP socket to
`tests/dhcp-peer.py`, which leases it with option 17 (`BOOT_ROOTPATH`), and
a second forge, `forge1`, at 10.0.2.50: its own engine and NVMe/TCP stubs,
reached only through slirp `guestfwd … cmd:` forwards (`tests/tcp-relay.py`,
one per connection; a `tcp:` target is one connection for the VM's life).
`portal-forge1` must claim and read the image there with forge asked
nothing; `portal-default` (no option 17) the reverse, from the same ISO
bytes; `portal-iscsi` ignores another scheme; `portal-dead` and
`portal-name` stop with `no network boot:` and nothing claimed anywhere.
`own-forge` (#289) names the guest's own lease: nothing asked, the local disk
at once; `own-forge-nodisk` stops with its reason.

Its `intentsplit` boot (#265): the stub's MAC record says `auto` and has
no image, the SMBIOS serial's (`BOOT_SERIAL`) says `local`; once the
default claim 404s, the claim's move to the serial must read that intent
first and fall through, never claiming under the serial.

Its `sameimage`, `newimage`, `halfinstall` and `reinstall` boots (#291) offer
an installer image laid as Lite's ISO is attached (512-byte blocks, a FAT32
ESP with `\storm\installs`), with an installed disk (`\storm\installed`) and, in
the first two, a stale disk ahead of it: the same digest boots the disk;
another digest, zeros or the intent `install` start the image.

Its `fresh`, `freshno` and `freshic` boots (#262) put five drives beside
the CD (`fresh_drives`: NVMe with a GPT, SATA, a fixed SCSI stick whose ESP
has `\stormboot`, a USB stick): intent `fresh` must zero the NVMe and SATA
disks' planned ranges (read back on the host, a sentinel between them kept)
and leave the CD, the stick and the USB stick byte for byte; `install` wipes
nothing; `wipe: fresh` with `storage: drives: [FRESH002]` wipes only that.

With `MLX5_EFI` net-ovmf boots three more (#131): QEMU has no ConnectX, so
`mlx5-giveback` loads the real stormnic-mlx5 under the virtio family's file
name, where it must decline the NIC and the firmware must have it back and carry
the boot, the failure the Dell can hit; `mlx5-none` both families on one medium;
`mlx5-absent` the key with no driver.

`tests/shell-ovmf.sh ISO old|ovmf 'LINE' …` (#60) boots an ISO from an
EFI Shell with no boot option for it, and requires its `startup.nsh` to
start stormbootx: `old` is the EDK shell Aptio 4 carries, `ovmf` the build
box's Shell 2.x. OVMF connects only devices in the boot order, so the test's
CD carries a bootindex after the shell's; without it the CD is never mapped.
With `LOCAL_EFI=FILE` (#145) the shell sits on a USB stick and a fixed disk
carries FILE as its `BOOTX64.EFI`: the fall-through must start it (the
command uses tcp4probe, whose `boot fs : \EFI\BOOT lists …` proves it ran).
With `SECOND_CD=1` (#180) a second medium is mapped after the first, and
`startup.nsh` must start only one; `SCREEN_PNG=1` prints the screen as a PNG. With `STALE_GUARD=1` (#263) the store already
holds the old `stormbootx_started = yes` as a non-volatile shell variable,
as server8's AMI shell kept it across a reset; the script ignores it and
must still start stormbootx. `goto done` leaves the loop after the first
agent returns. `MEDIA_DISK=1 START_ONLY_BANNER=…` boots the signed-update
test's writable stick through either shell. The returning agent's 30 s
line remains visible on `SECOND_CD` boots. `STALE_DISK=1` with `LOCAL_EFI`
(#191) puts a fixed disk whose ESP has another OS's bootloader first in the
firmware's order and a stormcos pallet on the installed disk: both must be
listed, the installed one marked `->`, and LOCAL_EFI must start.

`tests/stick.sh` (#151) builds `stormbootx-stick` for
`x86_64-unknown-linux-musl` with a test key and runs it against signed
releases from a local HTTP stub: a directory as the stick's ESP (update,
trial, failed serial, `update = off`, older, tampered and other-key
manifests, canary, dry run) and a machine of image files for the refusals
(fixed disk, slab, mounted, held, and an empty drive, #178). The mount
itself needs root: not here. `gptdry`/`gpt`/`gptagain` (#179) give `--esp`
a `--disk` whose image file is a 66 MiB GPT grown to 200 MiB: the backup
header must move to the end, `sfdisk --verify` clean, the partition the
same, and a second run do nothing.

`tests/laptop-ovmf.sh GOLDEN.ISO PAYLOAD STORMBOOT-SERVE` (#164) boots a
golden's ISO as the laptop app makes it (`\stormboot\local.conf` and
`install-config.yaml` added with mtools) against stormblock's real
`stormboot-serve`, built from the commit pinned in
`scripts/build-stormboot-serve.sh` (stormblock v22.3.0): by name, by MAC,
`--intent local`, a name not served, and `record` (#167: a signed `hold`
and then `poweroff` PUT on the laptop's command record, stormblock#494), and `maint`
(#167: stormboot-serve answers with the node's own image, which must not be
attached). Bump that pin deliberately.

`tests/screen-ovmf.sh ISO` (#144) boots the shell test's ISO with no
network and checks the panel through QEMU monitor screendumps
(`tests/screen.py`): the header bar drawn, the failed step red, F2 to the
details and Esc back, and no panel text in the serial log. `SCREEN_PNG=1`
(it and net-ovmf's `shipped` boot) prints each dump as a base64 PNG line.

`tests/pin-conf.sh STORMBOOTX.EFI` (#275) reads `build-boot-agent.sh`'s stormboot.conf heredocs (`<<CONF`, unquoted, so they expand): no backquote or `$(` in their text, which bash would run. It then builds a `--pin` stick, with no bash error on stderr, and its stormboot.conf must carry the comment whole and the pinned values.

`tests/iso-layout.sh ISO …` checks an ISO is isohybrid with a FAT12 ESP,
the layout Aptio 4 boots (#55). `tests/usb-layout.sh IMG [TREE]` (#185) checks
a golden's `-usb.img` is a GPT with one real FAT32 ESP, the layout the R6415
boots, with its `media/` files byte for byte. `tests/media-ovmf.sh ISO 'LINE' …` boots a media ISO under OVMF and requires
console lines (#45: `media : …`); build the goldens under `t/` in the same
job to use it. `NIC=virtio` gives it a virtio-net NIC (#108).

The last line boots `espprobe` under the build VM's OVMF (KVM there) against a
4096-byte disk (#37). `R=` is the one place the target dir is named, and it
reads `CARGO_TARGET_DIR` rather than assuming `target/`.

Don't `ls target/...` afterwards. the build VM sets its own `CARGO_TARGET_DIR`, so the
`ls` fails, and sc-build files that as a `build-failure` issue (#16 was one).

There is no `cargo test`: this is a `no_std` UEFI binary with no host target, so
the compile *is* the check. A macOS build is not possible at all here — the
target is `x86_64-unknown-uefi` and the code is entirely firmware-facing.

`src/sha256.rs` is the one exception, and it is worth keeping. It touches only
`core` and names no `crate::` item, so it compiles standalone as its own crate
and the FIPS vectors can actually be run (the `rustc --test` lines in the
`sc-build` command above).

`--edition 2021` is not optional: bare `rustc` defaults to edition 2015, where
`core` is not in scope and the file will not compile even though it is correct.

Anything that gives that module a dependency on the rest of the crate takes
those vectors out of reach. Don't.

`src/intent.rs` follows the same rule for the same reason: it parses the boot
intent reply and decides, using `core` only, and the HTTP exchange stays in
`registry.rs`. Its tests are the proof that every doubt reads as `auto`. `src/universal.rs`
(#15) is the third: the engine-version gate, the MAC choice, the serial
placeholders (#7, stormipmi's vectors) and the claim
reply's `host` object, `core` only. `tcp4probe.rs` includes it by `#[path]`
because `tcp4.rs` uses it, so a new `crate::` use in `tcp4.rs` must be
carried there too (#24 was that). `src/dnsname.rs` (#23) is the fourth:
DHCP option parsing and the PTR wire format, tested against microdns
replies captured on 2026-09-27. `src/esp.rs` (#37) is the fifth: GPT and
FAT, tested on images `mkfs.fat` and mtools build inside the test, so they
must be on the build box's `PATH` (they are on the build VM). `src/sntp.rs` (#77) is
the sixth: the SNTP packet, the reply checks and the UTC calendar.
`src/manifest.rs` (#83) is the seventh: the self-update's manifest, state
file, start/serial decisions and HTTP framing. `src/installconf.rs` (#79) is
the eighth: `install-config.yaml`'s chunk variables and header; tcp4probe
includes it and `sha256.rs` by `#[path]` to read the hand-down back.
`src/inventory.rs` (#4) is the ninth: the firmware inventory sent with the
claim, its SMBIOS parse (BMC, CPU, memory) and its JSON under the engine's
16 KiB; it alone carries `extern crate alloc` (it builds strings).
`src/pcibus.rs` (#186) is the tenth: a PCI root bridge's bus range from its
`Configuration()` table, where the failure console's `pci` starts its walk.
`src/command.rs` (#167) is the eleventh: the signed command's text and body,
the verbs, and the API's HTTP request parser; `extern crate alloc` like
`inventory.rs`. The signature check is `api.rs`'s (ed25519-compact).
`src/logwire.rs` also cuts a log for `last.log` and the claim
(`excerpt`, `json_excerpt`, #213). `src/distmedia.rs` (#198) is the twelfth: a stormdist medium's ISO 9660
directory records, `BOOT.toml`, `RELEASE.toml`'s console fields, the release
key `DIST_KEYS` and the read-rate line; core + alloc. Its signature check is
`localinstall.rs`'s.

`tests/dist-ovmf.sh TCP4PROBE STORMDIST` (#198) makes a signed bootable full
ISO with the real `stormdist make` (`scripts/build-stormdist.sh`, stormdist
v0.5.0 pinned; the build VM can fetch the private repo and mkfs.iso.rs), whose
ESP's `BOOTX64.EFI` is tcp4probe beside `RELEASE.MRK`, and boots a stormbootx
built with `STORMBOOTX_DIST_TEST_KEY` (its own target dir) with no network:
`cd-local` (a CD, `install_source = local`), `usb-forge` (a USB stick, the
network gives nothing, nothing local boots), `installed` (a fixed disk that
boots wins), `tampered` (an ESP byte flipped after signing), `otherkey`,
`off`; and (#241) on a stick that says it is fixed (`removable=off`):
`fixed-otherkey` and `fixed-off` (never the local disk: nothing to fall
through to, nothing started), `two` (a CD and the fixed stick: the first is
used, the other is not a local disk). `ONLY="name …"` boots only those. The medium boots on its own after stormbootx returns, so a positive
boot needs `starting … from the stormdist medium` before tcp4probe's lines.

`tests/api-boots.sh` (#167), sourced at the end of `net-ovmf.sh`, boots
eight times with slirp forwarding the guest's API (9180) to the host: a failed
claim holds (`hold = 30`, but nothing local boots, so until a command);
status, inventory and log read; a non-command, another key, another host
and a replayed id refused; `format APIDISK1` zeroes that disk's first and
last MiB and nothing between; `boot-next FFFF` and an unknown serial
refused; `maint` with no `boothost/maint` holds again; `inventory` again;
`poweroff`. Then the engine's record carries a signed `hold`, reported
done; `boot-next 0000` resets. A third, `apimaint`: the record's signed
`maint`, the stub serving `boothost/maint`: the claim carries
`"image":"maint"` and the clone boots. Then four for #238: `apiretry`
(`hold_retry = 1`, a signed `hold` turns the retry off and the machine is
still held past its minute), `apistall` (the engine takes every record read
and never answers: the retry still comes within its minute, the hold timed on
the TSC and each read bounded by what is left), `apifloor`
(`tests/bootvar.py --var` puts `StormBootCommandId` in the store as NV|BS,
so the firmware refuses the floor's write: `format` is refused with 503 and
never run) and `apifloorbad` (the variable holds `garbage`: no command is
taken that boot, never a floor of 0). `apihold` (#294): two NICs and a 30 s hold;
both addresses must answer through all of it, three silent clients connected,
`hold_left_s` going down, then the local disk.

`Cargo.lock` is tracked, as it should be for anything that produces a binary.
Without it every build resolved fresh, and this is a firmware binary whose
whole dependency surface is two crates that move: a `cargo build` on 2026-09-02
offered `uefi` 0.40 against the 0.39 the code was written for. Nothing here
should change under a build nobody asked to change it. Bump the pin
deliberately, in its own commit, and rebuild.

`./scripts/build-boot-agent.sh` is packaging only: it puts the built `.efi` and a
`stormboot.conf` onto a GPT `.img` (or, with `--iso`, an `.iso` instead), by
default in `tmp/images` in the checkout. Nothing in the agent creates media.

**What ships is a golden, never a file on a build VM** (owner, 2026-09-28, #21).
`deploy/build-golden.sh stormbootx|stormbootx-rustnic|stormbootx-disk|stormbootx-rustnic-disk|stormbootx-mlx5test|stormbootx-arm64|stormbootx-arm64-disk|stormbootx-stick OUT` writes that golden's tree
into OUT and nothing else (README, *How it ships*). Every build gets a fresh
drive, and anything left on the VM is destroyed, so never write outside the job
(no `/build/images`, no `/build/stormbuild/images`). There is no
`nic-drivers` golden (#201): every medium builds its own drivers with
`scripts/build-nic-drivers.sh`. To look at media in an
`sc-build`, build it under `t/` and inspect it in the same job. The golden
request is `stormcentral component build stormbootx-rustnic --url
http://stormcentral.g8.lo` (and `stormbootx-rustnic-disk`; the arm64 pair
likewise). **Never the `stormbootx` component:** it is the retired fw medium
and its recipe refuses (#214, stormcentral#1880), so a request for it
builds nothing; v0.47.2 to v0.49.0 were requested that way and got no
golden (#278). A tag is not a release: the sticks take only what
`stormcentral stormbootx promote` serves. The fw goldens (`stormbootx`, `stormbootx-disk`: no NIC drivers, the
firmware's own) are retired by #202 (the owner, 2026-11-14: "the fw medium
should go too, our drivers only") and build only with `STORMBOOTX_FW_MEDIA=1`,
kept for a later need; the test command sets it to keep the code honest.

## Version locations

| File | Field |
|---|---|
| `Cargo.toml` | `version` |
| `crates/stormbootx-stick/Cargo.toml` | `version` (the same) |
| `CHANGELOG.md` | latest release heading |
| git tag | `vX.Y.Z` |

## Module map

| File | Job |
|---|---|
| `src/main.rs` | `run()`: the boot, step by step; the hold and the boot again (#167); the fall-through |
| `src/launch.rs` | fourth binary, `stormbootx-launch` (#229): the medium's `BOOTX64.EFI`/`BOOTAA64.EFI`, never rewritten; starts the payload of the newest whole boot record (hash checked), else the older, else `\stormboot\stormbootx.efi`; writes nothing |
| `src/bootrec.rs` | the boot record (#229): `\stormboot\boot.a`/`boot.b`, `seq`, `payload`, `sha256`, `check`; which slot the next write goes to, the launcher's order (core-only, digest handed in, host-tested; shared with the launcher and stormbootx-stick) |
| `src/api.rs` | stormbootx's own API (#167): `/api/v1/status`, `/inventory`, `/log`, `POST /api/v1/command`; Ed25519 over `RELEASE_KEYS` and `command_key =`, the `StormBootCommandId` floor (NV); the engine's record (stormblock#494); the commands done at the boot's fixed points; the hold (`hold =`, `hold_retry =`), timed on `net::now_ms` with every engine read bounded by what is left (#238); a command is taken only once its floor is written and read back (#238) |
| `src/command.rs` | the signed command's text, body and verbs (no `fec` verbs since #202/#203: the FEC is the driver's), and the API's HTTP parsing (core + alloc, host-tested) |
| `src/smbios.rs` | the serials (Type 1 → 2 → 3, placeholders and shared chassis serials rejected), before any network exists; the MAC as the floor |
| `src/net.rs` | the TCP/IP stack (#56): smoltcp on every NIC's SNP (opened exclusively, the open a guard that gives a NIC that fails to start back at once, #231), DHCP, `TcpSocket`, the TSC clock; its own ARP for the next hops (#168); the API's listening sockets, served from every poll (#167), whose answer gets the addresses from the poll and may not take the stack again (`net()` refuses during a poll, #231); `release` gives the NICs back on the fall-through; `lease_replies` and `settle_leases` for #271's portal choice |
| `src/profile.rs` | the `timing :` line (#168): a mark at the end of each step, durations on the TSC |
| `src/snpwatch.rs` | which driver is under each SNP (named before the first call), and a `TPL_NOTIFY` timer that names an SNP call that has not returned (#88) |
| `src/entropy.rs` | randomness for the ISN, DHCP xid and ports: firmware `EFI_RNG`, then RDSEED/RDRAND (RNDR on aarch64), then jitter through SHA-256; never fails |
| `src/tcp4.rs` | tcp4probe only since #56: a blocking socket over the firmware's TCP4 |
| `src/drivers.rs` | load NIC drivers from `\stormboot\drivers` on the media (#26), after the platform's own bind; `take_over` gives every NIC a stormnic driver on the media matches by vendor:device to that driver, from whatever firmware driver holds it (#108, #131; since #202 every family, unasked), each family's ids checked against its driver's by `build-nic-drivers.sh`; `nic_verbose` sets `StormnicVerbose` before the drivers load (#80) |
| `src/dhcp4.rs` | tcp4probe only since #56: DHCP through the firmware's `EFI_DHCP4` |
| `src/nvme.rs` | the NVMe/TCP initiator's UEFI end: `TcpSocket` as its `Transport`, `boot::stall` (#10) |
| `crates/nvme-tcp-initiator` | the NVMe/TCP initiator itself (#10): `no_std` + `alloc`, no dependencies, generic over a `Transport` and a `Platform`, shared with stormboot4bios; reads up to 8 in flight (#100); every PDU's header checked before its body is read (`check_header`, #232: a malformed target is an error, never a panic or a 4 GiB allocation); host tests against a fake controller (`cargo test -p nvme-tcp-initiator`) |
| `src/handoffguard.rs` | the handoff's guard (#219): a one-shot, allocation-free `BEFORE_EXIT_BOOT_SERVICES` line on the serial consoles and the panel (UEFI 2.8 firmware only), a green framebuffer line, the handoff row written as done (`Mark::poke`) and a serial line by port I/O to the SPCR's UART (`spcr.rs`, x86), on any firmware, after the drivers' ExitBootServices handlers, the UEFI watchdog (`handoff_watchdog =`, 300 s, read at start by `prepare`, never at the handoff: #242) until ExitBootServices; `disarm` when the bootloader returns |
| `src/handoff.rs` | `StormBootTag`/`StormBootHostNqn`, volatile EFI variables naming the machine to Linux's initramfs (#76, stormblock#249); `StormBootEngine` (#183); `StormBootClock` (#77); `StormBootUpdate` (#83); `StormBootInstallConfig` + chunks (#79) |
| `src/lastlog.rs` | each start's console on the medium (#213): `\stormboot\last.log` at fixed points before the attach (sealed after it, #46), the failed trial's as `trial.log`, and the claim's `trial_log`/`last_log`/`log` within the agent's 15 KiB |
| `src/selfupdate.rs` | the boot medium updates itself (#83): trial count and revert at start (a trial payload the launcher did not start goes back at once; a rollback that cannot finish keeps its journal, #229); fetch, Ed25519 check, the new stormbootx as `\stormboot\payload\<serial>.efi` activated by a boot record (others pruned), `*.new`/`*.prev` swap for the rest, restart after `net::up`; on a medium with no launcher the old swap (the migration); `mark_good` after the attach; `StormBootMinSerial` (NV); from a read-only medium, `update_sticks`: the same `take` on every other stormbootx stick (#289) |
| `src/manifest.rs` | the self-update's signed manifest, `RELEASE_KEYS` (stormcentral's, #86), `\stormboot\state`, trial and serial decisions, HTTP framing, `update =` (core-only, host-tested) |
| `src/installconf.rs` | `install-config.yaml` (#79): the media slot, the chunk variables' names and the `v1:<len>:<N>:<sha256>` header (core-only, host-tested) |
| `src/clock.rs` | the RTC set from NTP before Linux (#77): option 42 / `ntp =` / `pool.ntp.org`, one bounded SNTP exchange, `SetTime` in UTC |
| `src/sntp.rs` | SNTP request and reply checks, NTP era → Unix, the UTC calendar (core-only, host-tested) |
| `src/blockio.rs` | publish the namespace as a block device, then chain-load its `BOOTX64.EFI` (the firmware's FAT, then `esp.rs`) |
| `src/distmedia.rs` | a stormdist release medium (#198): ISO 9660 primary-volume lookup, `BOOT.toml`, `RELEASE.toml`'s version/kind/bytes, `DIST_KEYS` (stormcentral's release key, not the boothelper key), the read-rate line (core + alloc, host-tested) |
| `src/localinstall.rs` | install from a stormdist medium (#198): find and check it before the network (both signatures, `release_sha256`), every stormdist medium marked never the local disk before its check, under `off` too (#241); read `boot/esp.img` timed and check `esp_sha256`, start its `BOOTX64.EFI` from those bytes under the firmware's filesystem on the medium's ESP; `install_source =` |
| `src/intent.rs` | the boot intent (`install`/`fresh`/`local`/`auto`) read before the claim; every doubt is `auto` |
| `src/wipe.rs` | the fresh install's wipe (#262): `wipe: fresh` and `storage: drives:` from install-config, which drives are never wiped (boot media, removable, USB, `\stormboot`, stormdist, unlisted, read-only), the zeroed ranges (64 MiB ends, every partition's 1 MiB ends and btrfs's mirror) (core-only, host-tested); `hardware::wipe_fresh` writes and reads back |
| `src/inventory.rs` | the firmware inventory with the claim (#4, #20, #167 `"v":2`): SMBIOS Type 0/1/2/4/17/38/42, ATA IDENTIFY, NVMe Identify, SCSI INQUIRY and VPD parsers, partition kinds, the JSON and its budget, the console lines (core-only, host-tested) |
| `src/hardware.rs` | what the inventory is collected from: the stack's NICs, their drivers and MTU, PCI class 01 (connected first), BlockIO disks with `EFI_DISK_INFO`, NVMe pass-thru, `EFI_SCSI_IO` VPD and their GPT/MBR and ESP `\EFI`, the SMBIOS table; once, before anything is attached |
| `src/registry.rs` | `find_engine`: the boot port (asked on every leased NIC, `connect_each`, #239), else `api_port`, for the whole boot (#183); read the intent; claim `boothost/<tag>`, or `boothost/default` by MAC, every claim naming the agent (#90); read the engine's version. The old sbregistry `/v1/clones/claim` path was removed (#17) |
| `src/dnsname.rs` | the machine's DNS name (#23): DHCP options 12/15/6, PTR query and answer over DNS/TCP; option 17's `stormboot://` portal and the choice across leases (#271) |
| `src/universal.rs` | universal boot (#15): is the engine new enough, which MAC is the machine's, what host the reply named; which SMBIOS serial is a placeholder (#7, matches stormipmi) |
| `src/esp.rs` | the attached ESP read without the firmware's FAT (#37): GPT, FAT12/16/32 at 512..4096-byte sectors; listings, reads at any position and lookups from a directory for `espfs.rs` (#42); `partitions`, every GPT entry, for the inventory (#167) |
| `src/espboot.rs` | read `BOOTX64.EFI` through `esp.rs` and `LoadImage` it from the buffer, under the ESP's path |
| `src/espfs.rs` | a read-only `EFI_SIMPLE_FILE_SYSTEM` over `esp.rs` on the bridged ESP's partition handle (#42), so the bootloader opens its other files; `withdraw` before the disk goes, `Err` (and the record kept) when one stays installed, which resets rather than returns (#230) |
| `src/lite.rs` | fifth binary, `stormbootx-lite` (#272): StormCOS Lite's `BOOTX64.EFI`/`BOOTAA64.EFI`; reads `\storm\handoff` and the kernel, initramfs and cmdline it pins from its own ESP, and starts the kernel through the Linux EFI-stub ABI (`LoadOptions`, a LoadFile2 on the Linux initrd media path); no network; refuses and returns `LOAD_ERROR` on anything unpinned (`docs/lite-handoff.md`); a second set in `\storm\next`, tried once by `\storm\select`, its `try` line off the disk before that kernel starts (#293) |
| `src/spcr.rs` | the serial console's UART as an I/O port (#219): the ACPI SPCR's (RSDP, XSDT/RSDT), else a serial device's `Acpi(PNP0501, UID)`; for `handoffguard`'s line at `EXIT_BOOT_SERVICES` by port I/O (core-only, host-tested; x86 only) |
| `src/gptfix.rs` | a stick's backup GPT moved to the stick's end (#179): the plan, the header checks, the new primary and backup headers, the protective MBR (core-only, host-tested on `sfdisk` images); stormbootx-stick includes it by path and does the I/O |
| `src/installed.rs` | which image a disk was installed from, `\storm\installed`, and which one an image installs, `\storm\installs` (#291, `docs/installed-marker.md`): parse and compare by digest, every doubt "not the same" (core-only, host-tested); `blockio::same_install` reads both before the publish and picks the disk |
| `src/litehandoff.rs` | the Lite handoff's contract (#272): `\storm\handoff`'s parse, the pins, the PE/newc/cmdline checks, the UCS-2 load options, the initrd media path; `\storm\select`'s parse, the order of the sets, the `try` line blanked in place (#293) (core-only, digest handed in, host-tested) |
| `src/espprobe.rs` | third binary: who can read a 4K ESP; booted under OVMF by `tests/esp-ovmf.sh` |
| `src/sha256.rs` | the digest, because `EFI_HASH2` is optional |
| `src/config.rs` | the target, read from the media rather than compiled in; `local.conf` read before `stormboot.conf` (#83); `boot_from_ram_disk` (#172: the image's volume has a RAM-disk device-path node, i.e. UEFI HTTP boot of the ISO; `media : a RAM disk (UEFI HTTP boot): the downloaded image, gone at reset`, and `selfupdate` declines it) |
| `src/shell.rs` | timed, never-forced failure console before the fall-through; `pci` opens each root bridge `GET_PROTOCOL`, never exclusively (#235: that disconnects the NICs and disks under it) |
| `crates/stormbootx-stick` | the node's stick updater (#151): static musl Linux; `src/manifest.rs` and `src/sha256.rs` by path; find (sysfs, refusals), verify, decide, apply as `selfupdate.rs`; built for x86_64 and, since #172, aarch64 (`bin/stormbootx-stick-arm64`, `BOOTAA64.EFI`, family `stormbootx-arm64`); `tests/stick.sh` |
| `src/ui.rs` | the boot panel (#144, #220): its own `ConOut` in the system table; every line to the serial consoles and F2; the panel drawn with **stormblock-screen-spec** (stormblock#637, pinned in `Cargo.toml`: palette, Antonio Bold, the 1920×1080 grid, the frame, the shapes; never a colour or size of our own) into a RAM buffer per screen and Blt'd to its GOP; at `handoff` the boot screen's first frame, left up (no flash), for a stormcos image only (a pallet in its GPT: stormuefi); any other image's bootloader gets the firmware's console, the panel back if it returns (#236); `raw_targets` pre-draws #219's ExitBootServices row; `rescan` reads the consoles again after a connect (#219); `end` hands the screen back |
| `src/pcibus.rs` | a PCI root bridge's bus range, for the console's `pci` (#186) (core-only, host-tested) |
| `src/tcp4probe.rs` | second binary: does this machine's firmware carry TCP4? |

## Load-bearing facts

These have each cost a debugging session. Do not "simplify" them away.

- **PSDT = 01b (`FLAGS_SGL`) on every NVMe command.** A zero FLAGS byte says
  "PRPs are used", and there are no PRPs over a fabric. stormblockmk does not
  validate it; the Linux target rejects the command with Invalid Field.
- **`CC.EN` before any admin command.** Fabrics Connect only establishes a
  queue. Identify before the controller is enabled gets Command Sequence Error.
- **`Poll` or nothing completes.** EFI networking is asynchronous; a token that
  is never pumped never retires and the boot hangs with no error.
- **`ConnectController` after installing BlockIO.** Installing the protocol
  alone leaves a block device nothing has looked at — no GPT parsed, no ESP.
- **Chain-load; never leave the boot to the boot manager.** A disk that appears
  mid-boot-option is not in `BootOrder`; the machine drops to setup. Real EDK2
  also skips a bare BlockIO in `PartitionDxe`, so the handle carries a vendor
  device-path node, and the ESP is matched **strictly** by it — a loose match
  once booted a stale Windows install off a local SAS disk.
- **stormbootx's TCP/IP is its own (#56, owner 2026-09-30).** smoltcp on SNP,
  on every machine, and the firmware's TCP4 is never asked for: server3 (X9)
  had a NIC driver loaded and still no `EFI_TCP4`. EDK2's own stack is not
  an alternative: since edk2-stable202405 Ip4/Udp4/Dhcp4/TcpDxe refuse to
  start without `EFI_RNG` (`PseudoRandomU32` in their start), and TcpDxe
  without `EFI_HASH2`. SNP is opened `EXCLUSIVE` so a firmware MNP can't
  steal frames; `net::release` gives the NICs back on the fall-through.
  Never install an `EFI_RNG`: the Linux EFI stub seeds its RNG from it.
  Several facts below are about the firmware stack; they remain true of
  firmware and of `tcp4probe`, and each is kept where it still applies to
  `net.rs` (multiple NICs, the late-driver wait, never trusting one link
  sample).
- **Fedora's OVMF has no upper network stack.** SNP present, MNP/IP4/TCP4
  absent, and `ConnectController` over every handle does not change it. Since
  #56 that makes it exactly the emulator to test with: `tests/net-ovmf.sh`
  runs stormbootx's whole network path on it.
- **A server has more than one network stack, and the first is not yours.**
  Each NIC carries its own `EFI_TCP4` service binding, so `handles.first()` is a
  coin flip between the 1 GbE management port and the 25 GbE storage port. The
  wrong one gives `tcp4 : available` and then `NO_MAPPING` forever. Every
  interface is tried, ranked by link then descending MTU — this is the storage
  path, so the jumbo port goes first.
- **Never assume the platform ran DHCP.** `use_default_address` needs an address
  the platform already holds, and nothing guarantees one: the policy may be
  `STATIC`, or DHCP may only run as part of a PXE attempt nobody asked for.
  `dhcp4.rs` leases one directly and states it in `Tcp4ConfigData`. Fallback
  only — `EFI_DHCP4` is optional, like every other stack this refuses to need.
- **The first boot option may run before the network stack exists.** On the
  Dell (C2NR0Q2), same firmware and same boot session: the *first* boot option
  reported `EFI_TCP4 is not present` and the *second*, seconds later, found it
  **already bound**. `ConnectController` cannot bind a driver the platform has
  not dispatched, so more passes were never the answer — time was.
  `ensure_available` now retries for up to 5 s and reports the delay. Do not
  "optimise" that wait away: without it, whichever stick happens to be first in
  the boot order is the one that silently decides the machine has no network.
- **A real server may not carry the stack either, and that is a setup switch.**
  2026-09-03, first hardware run: a Dell (service tag C2NR0Q2) booted
  stormbootx, read its own tag out of SMBIOS, and reported `EFI_TCP4 is not
  present` — *after* the full `ConnectController` pass, so the drivers were not
  in the loaded firmware at all rather than merely unbound. On Dell the switch
  is the UEFI network stack: Integrated NIC set to **Enabled with PXE**, or
  **UEFI Network Stack** under Network Settings. Enabling PXE is not because
  anything wants PXE — it is what makes firmware load MNP/IP4/TCP4.
- **The stack can be there with no driver under it** (#26, Supermicro X9,
  2026-09-27). SnpDxe…TcpDxe all loaded, Network stack = Enabled, and the
  only UEFI NIC driver in the firmware (`PRO/1000`) manages no device: the
  Intel 10G and the ConnectX-3 carry legacy option ROMs only. No SNP, so no
  TCP4, and no setup switch fixes it. The media carries the driver
  (`\stormboot\drivers` on the rustnic medium: the Rust stormnic drivers;
  iPXE's was the first, and no medium carries it since #91). The platform's own drivers
  bind first, and then every NIC a stormnic driver on the media matches is
  taken from them for ours (#202; the owner, 2026-11-14: "we only use our
  drivers going forward"), and given back if ours does not bind. Judge a disconnect by the
  `BY_DRIVER` opens left on PciIo, never its status (pve's OVMF answers
  `NOT_FOUND` when every driver came off).
- **Never close an event the TCP driver may still signal** (#26, server1,
  2026-09-28). A token that timed out is still queued; closing its event and
  then aborting the connection (`Drop`'s `Configure(NULL)`) signals freed
  pool. EDK2 checks the signature and shrugs; AMI Aptio 4 did not, and the
  next `CreateEvent` failed with `INVALID_PARAMETER`. `Tcp4Socket::retire`
  aborts first. And `CheckEvent` *clears* what it reports, so a token's state
  is `pump`'s record, never a second `CheckEvent`.
- **microdns sends no DHCP option 12** (#26). It registers the reservation's
  name in DNS instead, so on a microdns network the name comes from the PTR,
  and the reservation names the NIC (`server1a`), not the machine (`server1`).
- **A lease's router can be 0.0.0.0** (#286). microdns sends it for a
  reservation with that gateway (server7b, server8b), and smoltcp asserts on a
  next hop that is not unicast, for answers to incoming packets too. Every
  router goes through `dnsname::usable_router`; never hand smoltcp a raw one.
- **Serials repeat within a chassis** (#26). Seven X9 blades report the
  enclosure's serial as Type 1. Placeholders are not the only non-identity.
- **Proxmox's OVMF does, and it is the emulator to use.** Verified 2026-09-03
  on pve.g8.lo (`pve-edk2-firmware`, Nov 2025) with `tcp4probe` on VM 2062:
  every protocol reads *absent* as found and all nine appear after a
  `ConnectController` pass — the `BoundAfterFullPass` case #5 added. The boot
  menu lists `UEFI HTTPv4/v6`, which is why: HTTP boot pulls TCP4 in. So the
  network path *can* be exercised in a VM, on Proxmox rather than on Fedora's
  OVMF.
- **A 4K image's ESP is a 4096-byte-sector FAT, and old firmware misreads
  it** (#37, #33). Linux won't mount a FAT whose sector is smaller than the
  device's block, and volumes stay 4096 (owner: "512 will kill our
  performance"). AMI Aptio 4 mounts such an ESP and then answers `NOT_FOUND`
  for `BOOTX64.EFI`. Fedora's OVMF (EDK2) loads it fine (`tests/esp-ovmf.sh`). When the firmware loads
  nothing, `esp.rs` reads the file and `LoadImage` takes the buffer. A 512e
  view would not have fixed Aptio: the boot sector still says 4096.
- **The transfer size comes from MDTS, never from the MTU.** Sizing a command
  to fit one frame inverts: a 9000 path lands on 8 KiB and a 1500 path on
  64 KiB. TCP segments to the MSS and never IP-fragments, so frames are not
  the constraint; round trips are. Since #100 `read` keeps up to 8
  commands in flight within one call, which is what attacks them.
- **There is no DNS *discovery* in this binary.** The portal is a fixed
  appliance address named on the media or compiled in; *which image* is a
  `boothost/<name>` synonym claimed from the engine. Discovery was removed
  rather than switched off — it was a second place for the answer to live
  and a timeout on every boot in a zone nobody published. Don't reintroduce
  it. The one DNS query here since #23 is the machine asking the PTR of **its
  own address** for **its own name**, over TCP to the DHCP-given server,
  and only when DHCP option 12 gave none. It never finds a portal, and a
  network with no names boots exactly as before.
- **A machine's own forge is its DHCP reservation's, never a guess** (#271,
  stormcentral#1452). Option 17 `stormboot://a.b.c.d` on any leased NIC is
  the engine and NVMe/TCP portal for the whole boot; absent, the medium's
  `portal =` (forge, the default). It is not discovery: it is the record
  stormcentral writes for `forge=`, read from the lease the boot already has.
  Only our scheme counts (an `iscsi:` root path is iPXE's), only an IPv4
  address (a name is refused, not looked up), and option 66 is never read:
  microdns sends it pool-wide as the PXE TFTP server. A choice that is made
  and fails (unreadable, two NICs disagreeing, its engine silent, its NVMe
  port shut) stops the boot with its reason: **never** a claim from the
  medium's forge instead. Every NIC with link gets 3 s to lease before the
  choice, so a reservation on the second NIC to lease is not missed. A
  pinned medium (`claim = no`) reads none of it. **A portal that is this
  machine's own leased address is not a dead forge** (#289, forge1): its
  engine starts with its own OS, so nothing is asked, the local disk boots with
  no hold, and that passes a trial. Waiting for an attach there failed serial
  18 on forge1's stick, and would have failed every release.
- **A machine is its DNS name, and the name is the first label**
  (#23, stormblock#199: hosts are `server3`, `stormblock1`). It comes from
  the lease of **the interface that reached the engine**, not any NIC's, because
  a management port and a storage port may hold different reservations.
  DHCP and PTR can disagree (g10's `192.168.10.31`: reservation `gb10b`,
  PTR `gb10.g10.lo`); DHCP wins, as the owner ordered. A 404 on the name
  moves on to the MAC. The name claim carries `{mac, serial}` so the engine
  can tie a new name to a host it knows (stormblock#204).
- **A machine nothing has named claims `boothost/default` by its MAC — and
  only from an engine with stormblock#200** (#15, universal boot). There
  the engine keys the claim on the MAC and gives each machine its own
  clone (`mac-<hex>`). On an engine from v17 to 19.3.0 the same claim is
  tag `default`: one boot clone name for every machine, each claim
  releasing the clone the last one is running on. So `universal.rs` gates
  it on the public `/api/v1/health` version being **strictly after 19.3.0**,
  and an unreadable version is "no". Don't loosen that gate to make a test
  pass. Not the SMBIOS serial either: serials are not unique (seven
  MicroCloud nodes share one), and a serial claim pins them all to one host.
- **The MAC is the lowest usable one of every NIC, not `handles.first()`.**
  SNP handles appear in driver-bind order, which `ensure_available`'s
  on-demand binding can change between boots. Same lesson as the multi-NIC
  fact below, in the identity instead of the socket.
- **A boot path must never need the network in order to boot without it.**
  Every failure in discovery or attach falls through to the local disk. One
  provisioning outage must not become a fleet outage.
- **smoltcp asks ARP for one address a second per interface** (#168).
  `NeighborCache::limit_rate` is global, and a socket whose neighbour is
  missing is silenced for a second. So a first contact with a new on-link
  host within a second of another (the DNS server after the engine, the NTP
  server after that) waited a whole second, 1 s each on every machine.
  `Nic::prime` sends our own ARP requests for the router, the lease's DNS
  and NTP servers, and each connection's next hop. smoltcp fills its cache
  from any reply aimed at us. Don't take it out to "let smoltcp do ARP".
- **A Dell 14G refuses the hybrid ISO off a stick and over HTTP boot** (#185,
  R6415, BIOS 1.12.2, 2026-11-04): `Boot Failed`, nothing of ours on the
  console; a hand-built GPT + FAT32 stick with the same binary started at
  once. So `boot/<golden>-usb.img`. The ISO stays hybrid with a FAT12 ESP for
  Aptio 4 (#55), and the `-disk` goldens stay FAT16 for the blades: a change to
  any of them answers to a firmware nobody here can emulate. **stormcentral's
  media build keeps only `boot/<comp>.iso` and `media/`:** a new file in the
  tree does not reach a drive golden unless stormcentral takes it.
- **Link-down early in UEFI is not evidence of anything.** A 25G RS link needs
  seconds to come up after a reset, and `snp.media_present` sampled once at
  that moment reads a perfectly healthy card as dark. This is the same fact as
  the `ensure_available` retry above, and forgetting it in a second place cost
  the R230 its 25G ports on 2026-09-07: the FEC self-heal believed a single
  all-down sample, wrote NV config to the card and warm-reset. **Never let a
  one-shot link read authorise a write.** If a decision depends on link state,
  wait for it the way `ensure_available` waits for the stack.
- **The 25G links dropping is usually the switch, not this binary.** dsw1
  latches an SFP28 port every time the peer powers off: light present, no PCS
  lock, immune to `shutdown`/`no shutdown` and to every host-side reset. Only a
  FEC *transition* clears it — both ports came up on the final stage of the
  walk, on CL108-RS, the value they had held for twelve hours. It is automated
  in the **`dswfecfix`** repo, running on the switch under cron; do not
  re-implement the recovery here, and do not read a dark 25G link on this
  fabric as evidence about stormbootx until that log has been checked.
- **stormbootx sets no FEC, and knows nothing about a card but which driver
  binds it** (#202; the owner, 2026-11-14: "Stormbootx calls the driver, the
  driver resposible for the nic getting up - speed and fec"; "the port poking
  is a driver problem"; "how can you poke the card when someone elses code is
  controlling it!"). The driver is chosen by PCI ID, vendor:device and never
  the subsystem, as Linux matches (OEM relabels keep the chip's device id;
  `docs/pci-ids.md`); each stormnic driver reads its media and speed and
  applies the IEEE standard FEC itself, and reports driver, speed, FEC and
  link per port. Nothing is handed down. The FEC pin (#186, #203), `mlxfec`'s
  NV and register writes, `fec =` sticks and the `fec` commands are gone,
  and must not come back: a register poke under someone else's driver is a
  loss of control, and a boot-time NV write is invisible, per-machine and
  survives reinstall.

- **The self-update believes the signature and nothing else** (#83). The
  manifest is fetched over plain HTTP from a name DHCP's DNS resolves, so
  everything about where it came from is forgeable; the Ed25519 check against
  the compiled-in `RELEASE_KEYS` comes before the manifest is parsed, and
  each file's size and SHA-256 before it is written. Never add a path that
  writes the medium on a hash alone, and never compile a test key into a
  golden: `STORMBOOTX_UPDATE_TEST_KEY` is for `tests/update-ovmf.sh` only.
- **A serial never goes down on a medium, and a failed one is never retried
  there.** A stick that falls back after a trial would otherwise take the same
  release again on its next boot and loop. The fix for a bad release is a
  new serial. **Nor does the version** (#96): a serial newer than the
  medium's can still carry an older release than the running binary (a
  stick written from today's build, an old promotion), and the serial alone
  once rewrote a v0.15.0 stick to v0.14.0. A deliberate rollback says
  `downgrade true`.
- **The launcher is never rewritten, and a record write is what boots a
  release** (#229, finding 1e8c7deb4259; the master's call on #229,
  2026-11-20). FAT cannot rename over a file, so the old swap of
  `BOOTX64.EFI` had a moment with no bootloader on the medium. Now
  `BOOTX64.EFI` is stormbootx-launch, stormbootx is a payload, and the
  boot record is two files written alternately: a torn write is an
  invalid record and the other still names what booted. Keep exactly the
  running payload and the new one; never point a record at a payload
  before it is written and read back; never let an update touch the
  launcher. A medium with no launcher takes it by the old swap, once.
- **The trial is counted at start, before anything that could hang.** A new
  set that hangs in the NIC driver or the network never reaches the code that
  would notice; counting first means the third power cycle puts the old set
  back. The swap renames the bootloader last, and the state is written
  before the swap, so an interrupted swap is put back by the same count.

## Asking the machine before booting it

On a Dell with iDRAC, the hardware questions can be answered without a boot,
which is worth remembering after a day spent inferring them from console output
that turned out to come from three different stale sticks.

```bash
# Every component the Lifecycle Controller knows about.
curl -sk -u root:<pw> -X POST -H 'Content-Type: application/json' \
  https://<idrac>/redfish/v1/Managers/iDRAC.Embedded.1/Actions/Oem/EID_674_Manager.ExportSystemConfiguration \
  -d '{"ExportFormat":"XML","ShareParameters":{"Target":"ALL"}}'
# -> 202 + Location: a task; poll it, then: grep -oE 'FQDD="[^"]+"'
```

**Check `CollectSystemInventoryOnRestart` in that export before trusting it.**
Disabled means the inventory is stale and proves nothing.

That is how C2NR0Q2's real problem was found on 2026-09-04: the export listed
`NIC.Embedded.1-1-1`, `NIC.Embedded.2-1-1` and nothing else — no `NIC.Slot.*`,
no `RAID.Slot.*` — with CSIOR *enabled*, `Slot1`/`Slot2` enabled and
`BootMode=Uefi`. Both add-in cards were absent from the bus, which on an R230
means the riser they share. Every network symptom above it — no DHCP answer, no
jumbo interface, `NO_MAPPING` on both NICs — was the machine honestly reporting
that the port with the cable in it did not exist.

iDRAC8's Redfish (firmware 2.50) is v1.0.2 and has **no** `PCIeDevices`,
`Storage`, or manager `Attributes` endpoints. `EthernetInterfaces`,
`Storage/Controllers`, `Logs/Sel` and the SCP export are what it does have.

## Work plan

The work plan is docs/work-plan.md (not loaded by default: grep -n "^### " docs/work-plan.md, then read only your section).

## Status

v0.54.0 (#299: stormnic-mlx5 6d762b4: packets up to 9000 bytes on a ConnectX, and ConnectX-7 to 10 and BlueField 1 to 4 taken too; not run on a card). v0.53.2 (#294: the hold's screen counts down and names only addresses where the API listens; `hold_left_s`; four API sockets a NIC, so silent clients cannot make it refuse). v0.53.1 (#289: a machine that is its own forge boots its local disk without asking anybody or holding, and passes a self-update's trial there; serial 18 failed on forge1's stick for it). v0.53.0 (#293: `stormbootx-lite` takes a second kernel set, `\storm\next`, tried once by `\storm\select` with the old one as the fallback; gzip and zstd initramfs; the suite PASSED in three jobs, StormKernel through it pending). v0.52.1 (#292: stormnic-mlx5 4c770f9, its ExitBootServices bounded to about 1 s per command). v0.52.0 (#291: a local disk that already has the offered image boots instead of being installed again, by the digest in `\storm\installed`). v0.51.0 (#289: booted from an ISO or a RAM disk, stormbootx applies the signed update to the machine's other stormbootx sticks). v0.50.2 (#286: a lease whose router is 0.0.0.0 counts as having none; it panicked server1 and server7; #289: the media name forge1, 192.168.31.203). v0.50.1 (#219: at ExitBootServices, on any firmware, the handoff row is poked into the framebuffer as done and a line goes to the SPCR's UART by port I/O). v0.50.0 (#191: of several local disks with a bootloader, the stormcos install boots, every candidate named; #179: stormbootx-stick moves the stick's backup GPT to its end; #250: stormnic-mlx5 343c359; #178, #182, #160, #225; #165's option-26 boots). v0.49.0 (#272: `stormbootx-lite`, StormCOS Lite's EFI-stub handoff of a pinned kernel, initramfs and cmdline; full suite PASS on 7bcf426 with a Linux EFI-stub kernel under OVMF; StormKernel's run pending). v0.48.0 (#271: a DHCP reservation's option 17 `stormboot://a.b.c.d` names a machine's own forge; the medium's is the default; a made choice that fails claims nothing; #275). v0.47.2 (#263: the EFI Shell fallback uses `goto done` after the first medium instead of a shell variable; the signed-update suite updates a real v0.35.0 stick and boots it through both OVMF shells with the stale guard: full suite PASS on ef46651; X9 proof pending). v0.47.1 was not promoted: the old Shell rejected `exit /b` in the two-media test.

v0.47.0 (#172: the arm64 media carry stormnic-realtek v0.2.0, ec56f90, built for aarch64; build-nic-drivers.sh builds it for x86_64 too, out of the x86 media). v0.46.5 (#265: a claim that moves on to a name the intent was not read under reads its intent first; `local` there claims nothing). v0.46.4 (#263: `startup.nsh` writes its guard as a stored `no` too; #217: ICMP echo answered). v0.46.3 (#228, #227, #208: stormnic-virtio v0.2.2, stormnic-e1000e 976f0d5, stormnic-mlx4 v0.3.1, each a P0 driver fix). v0.46.2 (#263: `startup.nsh` says what it found on each fsN and resets its guard to `no`; stormbootx says why it returns, and waits 30 s before returning to an EFI Shell). v0.46.1 (#263: `startup.nsh` deletes its guard first; an AMI shell kept it across a reset). v0.46.0 (#262: the `fresh` intent wipes the drives the install takes, never its own media, before the installer). v0.45.5 (#236: a bootloader that is not stormuefi, on an image with no pallet, gets the firmware's console). v0.45.4 (#235: the console's `pci` opens root bridges GET_PROTOCOL; #234: `--pin` writes `claim = no`). v0.45.3 (#233: the self-update's chunked HTTP framing cannot be made to panic by a chunk size). v0.45.2 (#232: every NVMe/TCP PDU header checked before its body; a malformed target is an error, never a panic). v0.45.1 (#231: a NIC that fails to start is given back to the firmware at once; the API's status never takes the stack again). v0.45.0 (#229: the medium's bootloader is stormbootx-launch, never rewritten; a boot record write activates a payload, so no power loss leaves a medium without a bootloader; #241, #230). v0.44.0 (#220: the boot panel drawn with stormblock-screen-spec in the boot screen's look, its first frame left up at the handoff; #201: the nic-drivers golden retired). v0.43.0 (#219: the handoff's guard). v0.42.0 (#213: each start's console in `\stormboot\last.log`, a failed trial's in `trial.log`, both in the claim; #202: our drivers only, no FEC in stormbootx, the fw medium retired). v0.41.0 (#198: a stormdist release medium installs offline, `install_source =`; the rustnic media carry stormnic-igb 80c9ea5, #69, and stormnic-mlx4 f3d3bc2, #195). v0.40.0 (#70: the rustnic media carry stormnic-e1000e d0bc5ec; `prefer_media_drivers = e1000e`). v0.39.2 (#192: the rustnic media carry stormnic-ixgbe 4b4813d, jumbo frames). v0.39.1 (#189: a clean `local` with a disk that boots does not wait at `press c`). v0.39.0 (#186: `fec_pin = rs` on every golden, the FEC pin at boot; removed by #202). v0.38.1 (#186: the ConnectX scan starts at each root bridge's first bus). v0.38.0 (#185: `boot/<golden>-usb.img`, the GPT + FAT32 stick a Dell 14G boots). v0.37.0 (#131: `prefer_media_drivers = mlx5`, the `stormbootx-mlx5test` medium). v0.36.0 (#183: the engine's boot port, falling back to `api_port`; `StormBootEngine`). v0.35.1 (#180: `startup.nsh` starts one medium only; the last screen line names the build). v0.35.0 (#172: UEFI HTTP boot of the ISO, the arm64 USB stick and stick updater). v0.34.0 (#167: `maint` claims and boots the maintenance image, stormblock#497). v0.33.1 (#167: the intent's host is a name; laptop-ovmf boots the real command record). v0.33.0 (#167 phase 1: stormbootx's own API on port 9180 taking Ed25519-signed commands; the hold on a failed boot; goldens `hold = 120`). v0.32.0 (#167's inventory v2, #168's ARP priming and timing line, #99's parked cap9 in 50 ms). v0.29.0 (#151: stormbootx-stick; released, frozen until 2026-10-17, then the master promotes it). v0.28.2 was #130 (reproducible media); v0.28.0 was #144 (the boot panel); v0.27.0 was #148 (the self-update resolves its host); v0.26.0 was #145 (the fall-through starts the local disk itself); v0.25.0 was #128: #4, #10, #17, #25, #36, #42, #53, #67 and #138. **First complete NVMe/TCP attach on real hardware: 2026-09-05**
(and the same day, the full chain: chain-load into stormuefi and a running
stormcos kernel), on a
Dell PowerEdge R230 (service tag C2NR0Q2) booting the agent over iDRAC virtual
media, attaching a 32 GiB clone from forge over a 25 GbE Mellanox port:

```
service tag : C2NR0Q2
tcp4        : available
claim       : boothost/C2NR0Q2 at 192.168.31.202:9090
    interface 0 answered (MTU 1500, link up)
  claimed a clone of this machine's image
  portal    : 192.168.31.202:4420  nsid 7
  namespace : 8388608 blocks x 4096 bytes  (32 GiB)
  transfer  : 128 KiB per command  (controller MDTS 5; path MTU 1500)
blockio     : published on handle 0x8301ae98
RESULT: remote image is a local disk. Firmware can boot it.
```

Every fix in v0.3.0 confirmed on metal in that one boot: the 4096-byte LBA read
from FLBAS (not assumed 512), the MDTS-derived 128 KiB transfer (not the
inverted 8 KiB), multi-NIC selection taking the live 25G port over a
`handles.first()` guess, and the service-tag claim end to end.

### The bring-up, and what each wall was

Three days, and every failure was real hardware or infrastructure, not the
binary — but each one first looked like a stormbootx bug. One of the fixes
was itself wrong: item 4's `fec off` on the switch got the link up that day
and broke the fabric later (see the `#7` correction). The rest held.

1. `EFI_TCP4 is not present` — the UEFI network stack was disabled in setup.
   Enabling it fixed the onboard ports; the console `tcp4` line and #5's
   ConnectController-with-wait were what made it legible.
2. `NO_MAPPING` after 20 s — assumed missing DHCP, was really `handles.first()`
   landing on a NIC with no cable. Fixed by trying every interface, fastest by
   MTU first.
3. Only 2 of 4 NICs present — `GlobalSlotDriverDisable = Enabled` in BIOS
   disabled every slot's option ROM, so both add-in cards were invisible to
   firmware. Found via the iDRAC SCP export, not a boot.
4. All 4 NICs present but 25G ports `link down` — a FEC mismatch, and the
   conclusion drawn here was **wrong and is the breaking change**. The A/B at
   the time (`fec off` linked, `cl108` stayed dark) was read as "the Mellanox
   wants no FEC", and `fec off` was set on all 48 SFP28 ports of dsw1. That
   is what later left ports line-protocol-down for days with light present and
   produced other faults on the links that did come up: no FEC on 25GBASE-SR is
   out of spec, and the ConnectX-4 Lx device-default negotiates cl108-rs.
   Corrected 2026-09-06 (#7): the switch ports run `fec CL108-RS` — the
   standalone uppercase interface command; lowercase and `no fec off` are
   rejected — and the card is left alone. **Never set `fec off` on the 25G
   ports again.** See the `#7` entry in the work plan.
5. Link up but no lease — a red herring; the g16 DHCP server was on the L2 and
   answered directly once a port carried traffic.

### Known follow-ups

- The Mellanox presents MTU 1500 to firmware (its own UEFI driver's SNP,
  which nothing can raise), so the path is not jumbo end-to-end even though
  the switch ports are 9216. Since #165 stormbootx takes DHCP option 26 up
  to what the SNP carries; 9000 on the Dell needs a driver of ours under it. Transfer size is unaffected
  (MDTS drives it), but raising the card's UEFI MTU would let a 9000 path show.
- Three `boothost-C2NR0Q2` clones accumulated from repeated claims during
  bring-up; harmless, but the claim mints a fresh clone each call.
