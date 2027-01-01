# Work plan

### Done

- [x] #6 — size the NVMe transfer from the controller's MDTS. Was derived
      from the path MTU, which inverted: a 9000 path got 8 KiB and a 1500 path
      64 KiB. Against the stormblock target (MDTS 5, MPSMIN 0) it is now
      128 KiB a command.
- [x] #5 — bind layered network drivers before declaring TCP4 absent; land
      `tcp4probe` as a permanent per-server-model diagnostic
- [x] #1 — discover the portal over DNS SRV/TXT. **Removed 2026-09-03**, code
      and all (`src/dns.rs`, `scripts/publish-portal-dns.sh`,
      `tests/dns-wire/`). It answered *where*, and where turned out to be a
      fixed appliance address; *which image* is the question worth asking and
      the service tag answers it. Recoverable from history if a network ever
      needs one image booting everywhere with no per-network config.
- [x] #3 (the load-bearing half) — every failure path falls through to the
      local disk instead of stopping
- [x] #4 (the selection half) — a machine claims its own image with
      `POST /api/v1/synonyms/boothost/<tag>/claim`. Verified against forge with
      the real `boothost/C2NR0Q2` synonym. The *registration* half — reporting
      memory, MACs, CPU, class, storage and storage controllers back — is still
      open on #4, blocked on the payload the appliance accepts.
- [x] SHA-256 in-tree (`src/sha256.rs`) — the part of #2 that waited on
      nothing. Verified on dev: 7 tests over the FIPS vectors, the padding
      boundary and every streaming split. Unreferenced until #2 wires it up,
      and LTO drops it, so it costs the image 0 bytes today.

### Done (recent)

- [x] **#7 — the 25G FEC fix was switch-side, and mlxfec reads it
      (2026-09-06).** The flaky SR links (1/1/5 + 1/1/7 line-protocol-down for
      days, port 5 dead) were a FEC *mismatch*: the Dell S5148F fabric was
      pinned to `fec off`, while the ConnectX-4 Lx device-default already
      **negotiates** cl108-rs. Setting the switch to RS matched both ends and
      every link came up stable — including the dead port — with no
      shut/no-shut. The card needed no change; the fix was rolled to all 48
      SFP28 ports. The gotcha that cost the day: on OS10 10.4.3.6 the keyword is
      a **standalone, uppercase** interface command — `fec CL108-RS` (also
      `CL74-FC`, `CL91-RS`, `off`). Lowercase, `no fec off`, and putting it
      under `speed` are all rejected as "Illegal parameter". `fec ?` lists them
      but only renders over an interactive TTY (`ssh -tt`, stdin held open).

      `mlxfec` (built along the way) is a working UEFI ConnectX FEC read/write:
      it finds the card over `PciRootBridgeIo` config space (GetProtocol, never
      exclusive — exclusive tears down PciBusDxe and the NIC drivers), clears
      the cap9 semaphore the Mellanox UEFI driver parks for its whole lifetime
      (held value 0x3/0x7), runs an ICMD MNVDA access-register, and decodes the
      NV FEC override. `apply(None)` prints each port's current/next-boot FEC at
      boot as a diagnostic. Every wall (GetProtocol vs exclusive; the parked
      cap9 lock; the OperationTlv dword-1 bit layout) is in the git history.

      **Self-heal (0.3.4) — switched off in 0.3.6, 2026-09-07.** It fired when
      every recognised ConnectX 25G port read link-down, pinned the NV FEC
      override to RS and warm-reset once. Its first live firing is the only one
      it got: the R230's two 25G ports (dsw1 `1/1/5` and `1/1/7`) dropped
      together at 16:22 UTC and never came back, after **16 h 51 m of
      continuous link** on a fabric already correctly on `fec CL108-RS`. dsw1
      was not involved — up 4 days, no login since the previous evening, FEC
      `CL108-RS` configured *and* operational on all 48, uplinks forwarding
      throughout; the card stayed powered with one port lasing at −2.1 dBm
      without PCS lock and the other dark, which is a card-configuration state.
      **The defect is the trigger, not the write:** `matched_all_down` samples
      `snp.media_present` once with no settle wait, so a healthy card probed
      early enough in UEFI reads all-down — the same trap `ensure_available`
      documents and already retries around, because a 25G RS link needs seconds
      after a reset and *time was the answer*. The write self-limits (skipped
      once FEC is already RS), which is why this cost one bad write and not a
      boot loop. And there was nothing to fix: the CX4 Lx device-default
      *negotiates* cl108-rs, so a correct fabric matches it with no card-side
      change. Reviving it needs a settle wait before it believes "all down" and
      a reason to prefer pinning over the device default. PAOS (live port
      status) is *not* ICMD-reachable on CX4 Lx (only the MNVDA-family NV
      registers are), which is why the trigger read link from SNP via the
      device-path match rather than from the card — and why a wait, not a
      better source, is the fix.

**Issue numbering:** the FEC work above and its commits say `#7`, but GitHub
#7 is *boot identity* (placeholder serials, ODM boards). No issue was ever
filed for the FEC work. #7's substance is largely done — Type 2/3 fallthrough,
placeholder rejection, and `tag =` (#9, closed) — and it is still open.

- [x] #8 — closed as mis-framed: the tag already reaches the appliance as the
      host NQN on every connect; per-host discovery is stormblock's.
- [x] #9 — `tag = <id>` in `stormboot.conf` overrides SMBIOS.
- [x] #12 — docs re-audited against the code (2026-09-27, f41d587, sc-build
      passing). README build → sc-build, stamp format, sockets, a *Ports,
      health and shipping* section (no listener; ships as media, no golden),
      stormblock v17 token rule; sbregistry/DNS leftovers in module docs; the
      unwired MAC identity floor stated (#7). Cross-refs checked against
      stormblock, stormipmi and stormuefi source.

### Release freeze (the master, 2026-10-14)

**No new versions or goldens until Saturday 2026-10-17.** Everything pauses
Thursday and Friday. On Saturday, once the hardware is cleared, the master
promotes v0.29.0, with server1 as the first canary. server1's and server2's
sticks already run the v0.27 binary (swapped from the running node by a pod),
so they can take that promotion directly. Code can still be committed and
pushed, but there is no `chore(release)`, tag or `component build` before
then.

### Open, no external blocker
- [x] **#299 — pin stormnic-mlx5 6d762b4: jumbo frames and nine more IDs (P2; stormnic-mlx5#7, #9; for #165).** v0.54.0. `MLX5_TAKE_OVER` grows from 7 to 16 IDs in the same commit (`same_ids`). The issue asks whether we would rather not take the nine untried cards: we take them, by the owner's rule of 2026-11-14 (#202, our drivers only), and `take_over` gives a NIC back that the driver does not bind. stormbootx needs no change for 9000: `net.rs` sizes its frames from the SNP and `dnsname::link_mtu` caps option 26 there (host-tested). QEMU has no ConnectX, so the suite shows that it builds, loads and declines. v0.53.1's canary (#289) stays as it is. Closed 2026-12-29: all three suite jobs PASS on 167713b (2446, 673 and 972 s); the media's stormnic-mlx5.efi has sha256 105999f7…, the driver's own `repro-check`. Tag `v0.54.0`; `stormbootx-rustnic` and `-disk` requested. Not proven: any ConnectX card; `mtu 9000 (DHCP option 26)` on C2NR0Q2 or forge1 is #165's.
- [x] **#294 — the hold's screen named an API that refused (forge1, 0.46.1, 2026-12-29).** v0.53.2. From forge1's log: it held from 13:48:16Z to 13:50:16Z, was in its local boot by 13:50:22Z, and its own OS logs from 13:54:12Z; the issue was written at 13:54:00Z. `STOPPED after 155 s` is the time the stop came, so the picture is of those two minutes, and the likely reading is that the port was tried after them, on forge1's Linux (not proven: nothing recorded when it was tried). Two defects in the code either way: the screen gave no end to the hold, and two silent clients took both of a NIC's API sockets, after which it refuses. `command::hold_text` (host-tested), `net::api_addresses`, `hold_left_s`, four sockets; boot `apihold`. Closed 2026-12-29: all three suite jobs PASS on 75b8d49; `apihold` 76 of 76 requests answered on two NICs, `hold_left_s` 29 to 2, the screen looked at. Tag `v0.53.2`; `stormbootx-rustnic` and `-disk` requested. Not proven: on metal.
- [x] **#293 — stormbootx-lite: a second kernel set, tried once, the old one as the fallback (P0; stormcos-lite#87).** v0.53.0 (f9e025e). The owner's form in the issue's third comment: two places, `storm/` and `storm/next/`, and `storm/select` (`schema = 1`, `good`, optional `try`). `litehandoff.rs` parses it and gives the order (core, host-tested); `lite.rs` blanks the `try` line in place (same size, one sector), flushes and reads it back before it starts that set, starts `good` when it cannot, and goes to the other set when one does not start; ` lite.set=…` at the end of the kernel's command line; gzip and zstd initramfs in both. Found by the `readonly` boot: after a failed write EDK2's FAT driver fails every later open of the volume, so the good set could not be read; `remount` disconnects and reconnects it. An unusable select file starts `storm/`, then `storm/next` if that does not start; with no select file only `storm/` is looked at. Suite: jobs 2 and 3 PASS on f9e025e and 7999205; job 1's tests PASS on e426c2f (f9e025e changes only `lite.rs` and docs), its first run lost to #297. Not proven: StormKernel through it, a hang on real hardware, AArch64 booted.
- [x] **#292 — pin stormnic-mlx5 4c770f9 (P1; stormnic-mlx5#15, stormkernel#1167).** v0.52.1. ExitBootServices in the driver: 1 s a command (was 60 s), no `DISABLE_HCA` after an acknowledged panic teardown, TSC-timed, Bus Master off by a config write. The same IDs. `repro.sh` moved to the suite's second job. QEMU has no ConnectX, so the suite shows only that it builds, loads and declines. Closed 2026-12-29: shipped in v0.53.1 (no `v0.52.1` tag, no image of its own). The whole suite passed with the pin; the media built from dc2c85e carry stormnic-mlx5.efi sha256 7376b398…, the driver's own `repro-check`; goldens `golden-stormbootx-rustnic-682c13b2c363b06e` and `-disk-2dcd0447b0f4def9`. Not proven: a ConnectX card; the C2NR0Q2 boot is stormnic-mlx5#15's and comes with #289's canary.
- [x] **#291 — a disk that already has the offered image boots, instead of installing again (P1; C2NR0Q2, stormcos-lite#75, 2026-12-26).** v0.52.0. The note on the issue says stormbootx already checks this for StormCOS. It does not: #191 only chooses between local disks, and a StormCOS node boots its disk because the engine turns its intent to `local` after the install. stormcentral's image boots set `auto`, so the installer was started again. `src/installed.rs` (core, host-tested) parses `\storm\installs` (offered image) and `\storm\installed` (disk), the files stormcos-lite's `issue-77` branch writes (f7489ef); `blockio::same_install` compares by digest between the attach and the publish; an install that was asked for is never compared. A Lite disk now counts as an install in #191's pick. Boots: net-ovmf `sameimage`, `newimage`, `halfinstall`, `reinstall`. Contract: `docs/installed-marker.md`. Closed 2026-12-26: both suite jobs PASS on 958e9a6 (7e165283bc, 3282 s, of the hour's 3600; 9f86085252, 563 s); tag `v0.52.0`. Not proven: Lite's real ISO and disk (its `issue-77` branch is not merged), and the Dell.
- [ ] **#289 — every host's stick on the current stormbootx (P0, the owner, 2026-12-24).** The old forge (192.168.31.202) is archived; DHCP names forge1 (option 17) and router 192.168.16.1 on every blade.
      - A stick needs no forge to update itself: `selfupdate::check` runs straight after `net::up`, before the engine is asked, and fetches from stormcentral.g8.lo. It needs a NIC driver, a lease with DNS and a route. The new version then follows option 17 to forge1; C2NR0Q2 did that on v0.50.1 on 2026-12-24 23:34Z (claimed and attached at 192.168.31.203).
      - Can take a promotion on the next boot: server1 (0.35.0; it updated itself from 0.29.0 on 2026-11-04) and server7 (0.35.0; it read serial 16's manifest on 2026-12-02). Both read serial 17's manifest on 2026-12-24 and declined it only as `for its 1 canaries only` (runs 7cc45881e7 and 68f74ea438, reported by the stormcos-lite session): only the widening is missing. server1 runs 0.50.1 since 2026-12-24: serial 18, widened to every stick at 20:45 CT, passed its trial there from forge1 (stormcos-lite's run b4f1ff977d, as that session reports it). server1 was to be the next canary (the master, 2026-12-24), the owner widens after it. The promote gate refuses: it wants a passed release install, and 14.30 fails on pve for its own reasons although v0.50.1 attached from forge1 there on 2026-12-23. The rule is filed: https://github.com/glennswest/stormcentral/issues/2488.
      - Cannot: server2 and server4 (0.24.0). Before v0.27.0 the update read the lease before any NIC held one (#148): server2's console says `no DNS server to look up stormcentral.g8.lo`. server3 (0.12.0 on 2026-10-09) has no self-update. server8 (0.43.0) has no drivers, so no network. v0.51.0 is their way (`selfupdate::update_sticks`; the whole suite passed 2026-12-24, 20261225-003448-bc76cc26 up to the hour limit and 20261225-014109-91e18df7 for the rest; not yet on a real X9): boot its rustnic ISO from the BMC's virtual CD, once, and it applies the signed release to the stick; then boot the stick, without the CD, for its trial. The stick must be a canary of (or the release open to) that machine. X9 virtual media in stormipmi has run against mock BMCs only. A stormcos node on the machine (`stormbootx-stick`) also does it.
      - Unknown: server5 and server6 (no console was ever captured). forge1's is 0.46.1 (serial 16); its node's own stormbootx-stick updates it, never a reboot.
      - 2026-12-29: the owner approved a canary first, C2NR0Q2 alone, then the rest. State read that day: serial 18 (v0.50.1) is open to every stick; C2NR0Q2 and server1 run it; server7 is on 0.35.0 and can take a promotion on its next boot; the others as below. forge1's stick (B6B0PY2) is on 0.46.1, serial 16: serial 18 FAILED its trial there (starts 12-25 15:33Z and 12-26 15:45Z), because option 17 names forge1's own address and its engine is not up before its OS, so it can never attach. v0.53.1 fixes that (`main.rs` `own_forge`, `dnsname::is_own_address`; boots `own-forge`, `own-forge-nodisk`, `own-nodisk`), and `restick` now also writes real v0.12.0, v0.24.0 and v0.43.0 sticks. The whole suite passed on dc2c85e (its second job, repro to update-ovmf, on 647b59f, one timing mark earlier); tag `v0.53.1`; `stormbootx-rustnic` and `-disk` requested (builds 5c8593c60269, 36c0c2467437). Both built: `golden-stormbootx-rustnic-682c13b2c363b06e`, `golden-stormbootx-rustnic-disk-2dcd0447b0f4def9`. Waiting on the owner: the canary promotion needs `--owner-override` (no pve install passes, stormcentral#2488), and this session's token may neither promote nor start a test install. The table of sticks and what each needs is on the issue (2026-12-29). Its dead hold is also what stopped forge1 on 2026-12-29 (#294).
      - **2027-01-01, the owner (replaces the 2026-12-29 canary plan): v0.53.1 is not promoted.** The owner burns a new stick for C2NR0Q2 from the v0.54.0 drive image, `golden-stormbootx-rustnic-disk-dcedac4334bcb5d2`; widening stays as it is; the Dell's boot follows the stick. The image, `/vol/utilities/stormbootx-media/stormbootx-rustnic-disk-v0.54.0.img`, was checked that day: its SHA-256 is the golden's, GPT clean, `version = 0.54.0`, `commit = 167713b`, `portal = 192.168.31.203`. The new stick will not go down to serial 18 (v0.50.1, older; seen under OVMF on 2026-12-30). It has no earlier version to roll back to and stormnic-mlx5 6d762b4 has not run on a card, so the old stick is kept. Parked with `wait-hardware` on C2NR0Q2. Seen in syslog: C2NR0Q2 (12-30) and server1 (12-31) on 0.50.1, serial 18; forge1 on 0.46.1, serial 16 (01-01), which needs a serial after 18. Left after the Dell: a release newer than v0.50.1 for the others, which needs a promotion (owner).
      - v0.50.2's media name forge1 as `portal =`. Promotion and power are the master's (this session's token got 403 for both), and the blades' records do not list `stormbootx` in `projects`, which `testhost boot` needs.

- [ ] **#286 — a DHCP lease whose router is 0.0.0.0 panics the boot (P0; server1 and server7, 2026-12-24).** v0.50.2, 8a8258b. smoltcp 0.14 asserts that a next hop is unicast (`neighbor.rs:150`), so any unicast packet off the subnet from that NIC, an answer to an incoming one included, stopped the machine. `dnsname::usable_router` (host-tested) makes such a router none, in the route, `next_hop` and the ARP requests; the lease line says it. `net.rs` `reaches`/`nic_to`: a connection or datagram uses a NIC whose lease has a way there, and one without is not waited on (`no route to …`). Boots: ping-ovmf `norouter` (one NIC, server7), net-ovmf `norouter` (two, server1); `dhcp-peer.py --router --far-ping`. The reproduction on the unfixed code is wip/286-repro. Not this repo's: mkube writes gateway 0.0.0.0 into every secondary NIC's microdns reservation (`pkg/provider/baremetalhost.go:690`) and recreates them each sync, so a correction in microdns lasts minutes, and the 0.35.0 sticks cannot fetch the fix until that is corrected at its source. The hold is lifted (the master, 2026-12-24): v0.50.2 ships with #289. Its first full suite (8a8258b) passed net-ovmf, `norouter` included, and stopped at a failed download of the test shell from github.com; the reproduction on the unfixed code panicked at `neighbor.rs:150` as the blades did.
- [x] **#251 — stranded fixes (stormcentral#1662's tracker).** Every live component built at 373656c's code (2026-12-02, after its full sc-build): `golden-stormbootx-rustnic-85ebfae8621617c1`, `golden-stormbootx-rustnic-disk-47f8a5b58b490f88` (373656c); `golden-stormbootx-stick-12be6881c460`, `golden-stormbootx-arm64-f0b2cadfc06754ee`, `golden-stormbootx-arm64-disk-0273fc22d0043aa4`, `golden-stormbootx-mlx5test-1315d817d2276fa1` (accb565, docs only after 373656c). The tracker's `stormbootx` row cannot clear from here: that component is the fw medium #202 retired, whose recipe refuses (#214); stormcentral#1880 retires it. Never request it (#278).
- [x] **v0.50.0 batch (2026-12-02): #191, #179, #250, #225, #178, #182, #160, #165's test, #177/#246/#156 docs.** The three named items had no source left: #165 (option 26 done since 5367332; the X9 proof is the owner's hardware), #172 (the O6N metal boot; draft PR #270 needs an arm1 login), #180 (the X9 sticks need the promotion, as #278). So: #191: `find_local` lists every local disk with a bootloader and takes the one with a stormcos pallet (`esp::pick_local`, host-tested), else the first; two stormcos disks still go by handle order, said. #179: `src/gptfix.rs` (core, host-tested on `sfdisk` images) and stormbootx-stick's `gpt_to_end` before the mount (`--disk` with `--esp` for tests): the backup entries and header at the stick's end first, then the primary, then the PMBR. #178: an empty drive (size 0, ENOMEDIUM) is `no medium; not a stick`. #182: a RAM disk's bus is `ramdisk`. #160: the arm64 goldens in `REPRO_MEDIA`. #250: stormnic-mlx5 343c359. #225: screen-spec at stormblock e6a6400 (licence only). #165: ping-ovmf offers option 26 (9000 capped, 1400 applied). Tests: shell-ovmf `STALE_DISK=1`, stick.sh `gpt*` and `sdf`, net-ovmf httpboot/httpimg `: ramdisk `. Builds: b3b1372 failed at the compile (espprobe: `pick_local` unused, #279; 3e9e7d0), 3e9e7d0 at shell-ovmf `STALE_DISK` (OVMF connects boot-order disks first; #280; 25d2e26 gives the stale disk bootindex 2), 25d2e26 at stick.sh `gpt` (pipefail: `grep -q` SIGPIPE'd `sfdisk --verify`; 373656c). **Full suite PASS on 373656c (v0.50.1 with #219, 3202 s):** `-> disk 2 … stormcos pallets` over the stale `disk 1`; `gpt : sdz: moved the backup GPT header from LBA 135167 to 409599`, `sfdisk --verify` `No errors detected`, `gptagain` nothing to do; `sdf: no medium; not a stick`; `: ramdisk ` on httpboot and httpimg; ping-ovmf `mtu 1500 (DHCP offers 9000; the SNP of ` and `mtu 1400 (DHCP option 26)`; the arm64 goldens the same bytes from two builds; `mlx5@343c359 test`. v0.50.0 is not tagged (its own full suite never passed); tag `v0.50.1` on 373656c; goldens `golden-stormbootx-rustnic-85ebfae8621617c1`, `golden-stormbootx-rustnic-disk-47f8a5b58b490f88` (0.50.1, 373656c). The master's pve install, then the C2NR0Q2 canary (#278).
- [ ] **#278 — C2NR0Q2 still claims a clone after its install: its stick runs v0.46.1 (serial 16), and #265's fix (v0.46.5) was never promoted (P1).** No code is at fault: 70072ff is in every tag since v0.46.5. Two things kept it off the stick. First, nothing after serial 16 was promoted. Second, no `stormbootx-rustnic` golden had been built since v0.46.4 (e470838d, 690c11b): every image request since v0.47.2 named the `stormbootx` component, the retired fw medium, whose recipe refuses (#214, stormcentral#1880). CLAUDE.md said to request that component; it now names `stormbootx-rustnic`/`-disk`. 2026-12-02: goldens built at cc2df3d (v0.49.0, includes 70072ff): `golden-stormbootx-rustnic-0a23d44e162a71bd` (build c18317a945d4) and `golden-stormbootx-rustnic-disk-97ac9009fbd14c72` (57630e4cb92c). cc2df3d's code is 7bcf426's, whose full suite passed (`intentsplit` among the boots). Left, the master's (a session runs no `testhost install`): a pve VM install showing `stormbootx 0.49.0 (cc2df3d)`, then `stormcentral stormbootx promote golden-stormbootx-rustnic-0a23d44e162a71bd --booted <pve VM> --canary 50:9a:4c:8c:ff:03` (C2NR0Q2; add serial 16's other canary 4c:d9:8f:40:54:03 if wanted). Then C2NR0Q2's next install must fall through at `intent : local` after its warm reset. No promotion to every medium before #263's X9 boot: v0.47.2's shell fix is unproven there.
- [x] **#272 — StormCOS Lite's pinned EFI-stub handoff (stormcos-lite#6's loader).** v0.49.0. A fifth binary, `stormbootx-lite` (`src/lite.rs`), and its core-only contract (`src/litehandoff.rs`, host-tested): `\storm\handoff` (`schema = 1`, `kernel`/`initramfs`/`cmdline = <sha256> <bytes>`) pins the three files; kernel PE32+ EFI app for this machine, initramfs newc, cmdline one ASCII line leaving `rdinit=/init` and `init=/sbin/init` in force; LoadImage from the checked bytes, LoadOptions UCS-2, LoadFile2 on the Linux initrd media path, StartImage; refusals return `LOAD_ERROR` after 10 s. The contract for Lite's assembler is `docs/lite-handoff.md` (x86-64 `BOOTX64.EFI`, AArch64 `BOOTAA64.EFI`, built through `cargo-repro.sh`, `tests/repro.sh stormbootx-lite`). `tests/lite-ovmf.sh`: the build VM's Linux kernel through it, `/init` (`tests/lite-init.rs`, static musl) PID 1 with `/proc/cmdline` the pinned line; tampered, no rdinit, no handoff refused; arm64 PE-checked only. StormKernel itself and a Lite candidate stay unproven (Lite's exact-image run). Lite's assembler must write `storm/handoff` and pin this artifact: stormcos-lite#8. Full suite PASS on 7bcf426 (2026-12-02, 2966 s): `[good]` Linux 7.3.6-100.fc43 EFI stub started from the pinned bytes, `/init` PID 1, `/proc/cmdline` the pinned line exactly; `[tampered]`, `[nordinit]`, `[nohandoff]` refused with no kernel; arm64 PE machine 0xaa64, PE32+, subsystem 10; `repro: PASS` for stormbootx-lite.efi. The first build (76bf45e, and its rerun #277) failed only on `/init`'s line interleaved with a printk; 7bcf426 writes each line once, after a 1 s wait. Tagged v0.49.0.
- [x] **#271 — the shared ISO selects a per-machine forge portal (gap; stormcentral#1452's boot half).** v0.48.0. A DHCP reservation's option 17 `stormboot://a.b.c.d` on any leased NIC is the engine and NVMe/TCP portal; absent, the medium's (forge, the default). Not option 66: microdns sends 66 only with a PXE boot file, as the TFTP next_server, pool-wide. Asked the owner which field (option 17 / private option / 66 / SMBIOS) with option 17 recommended; the owner-queue controller refused it as session work (a gap), so option 17 as recommended. Every NIC with link gets 3 s to lease first; a made choice that fails (unreadable, conflicting, engine silent, NVMe port shut) stops with `no network boot:` and claims nothing anywhere. `dnsname.rs` parses and chooses (host-tested), `main.rs` `choose_portal`/`check_chosen_portal`, `net.rs` `lease_replies`/`settle_leases`, DHCP asks for 17. net-ovmf `portal-forge1`, `portal-default` (same ISO bytes), `portal-iscsi`, `portal-dead`, `portal-name`: a second NIC leased by `tests/dhcp-peer.py` (ping-ovmf's peer, moved), forge1 at 10.0.2.50 via `guestfwd … cmd:` `tests/tcp-relay.py`. stormcentral's half (write/clear the reservation's `root_path` for `forge=`) filed as stormcentral#1999. Closed 2026-12-02: the first full build (25321fb) stopped at the same-ISO check, which failed because net-ovmf's `append_conf` stamped the clock into the ESP; fixed in 5225465 (a fixed time). Full sc-build PASS on 5225465 (exit 0, 2917 s): `[portal] one ISO (0f72fba6…) booted into forge1 and into forge`, and all five portal boots. Tag `v0.48.0`; image requested.
- [x] **#275 — `build-boot-agent.sh --pin`: a backquoted `claim = no` in the stormboot.conf heredoc runs as a command (P3).** Seen in #273's log (`line 264: claim: command not found`); the `local` beside it ran too. Values unaffected; the comment lost its words on every pinned medium. Fix: plain quotes, and a note over the heredocs. New `tests/pin-conf.sh` (in the build command after the unit tests): a static check that no `<<CONF` body holds a backquote or `$(` (it flags the old lines 269–270), then a `--pin` stick with no bash error, its stormboot.conf checked line by line, the image's copy the tree's. Closed 2026-12-02: full sc-build PASS on 91b6698 (exit 0, 2843 s); `pin-conf: PASS` with all 15 stormboot.conf heredocs clean.
- [x] **#265 — C2NR0Q2 after its install: the intent read under `stormblock1` (`auto`), the clone claimed under `C2NR0Q2` (`local`) (P1).** SOL `C2NR0Q2-20261127-144617.log`, stormbootx 0.46.1, stormblock 24.2.2: forge holds two hosts for the machine, `stormblock1` (the reverse-DNS name the installed node gave itself; `auto`, no image) and `C2NR0Q2` (`local`). The intent loop stops at the first non-404, so `stormblock1`'s `auto` was the boot's. The name claim and the default claim 404'd, and `by_tag` claimed `boothost/C2NR0Q2` without asking its intent. Fix (the issue's ask 1, v0.46.5): `says_local` reads the intent under a name the claim reaches that the intent loop never asked (the MAC before the default claim, the tag before the tag claim) and stops with `Stop::Local` on `local`. It applies only to an `auto` that no command or install overrode. Asks 2 (tag first) and 3 (the engine answers `local` on a claim) are not taken: the name-first order is the owner's (#23), and 3 is stormblock's. The engine's other half is that the reverse-DNS host exists at all (stormblock#204). Test: net-ovmf `intentsplit`. Closed 2026-11-27: the full sc-build passed on 70072ff (build VM sc-build-93dd417ccd, 2875 s, `intentsplit` and every other boot); tag `v0.46.5`. 70072ff is a7ebf57 with its `Co-Authored-By` trailer removed and force-pushed, by the owner's order. Left, the master's: the goldens and the promotion, then C2NR0Q2 booting its laid disk.

- [x] **#217 — answer ICMP echo (P2).** cdfe83d: smoltcp's `auto-icmp-echo-reply`. `tests/ping-ovmf.sh` boots stormbootx on QEMU's UDP socket netdev; a Python peer leases it 10.9.0.10, RSTs its claim and pings it during `hold = forever`. 5 of 5 answered (sc-build on cdfe83d). The same build with the feature removed answers 0 of 5 and the test fails, so the test can fail. Closed 2026-11-27: the full suite with `ping-ovmf` passed on 690c11b (v0.46.4, 2795 s).

- [x] **#228, #227, #208 — three P0 driver pins (v0.46.3, ffecb10).** stormnic-virtio v0.2.2 (d719f47: bus mastering kept off on a NIC that would not reset, at Stop, a failed Start and ExitBootServices), stormnic-e1000e 976f0d5 (no MAC reset under undrained DMA; bus mastering off after a failed quiesce), stormnic-mlx4 v0.3.1 (f801f0c: no port child freed while its device path is installed). The media line names them; net-ovmf expects `stormnic-virtio 0.2.2:`. Pinned what each driver's session asked for; later fixes on their main (virtio #9/#10, e1000e 6ecba6d #10) are not asked for yet. Closed 2026-11-27: full sc-build PASS on ffecb10 (3113 s); tag `v0.46.3`; goldens at 25becb0: `golden-stormbootx-rustnic-ae161396bc065995`, `golden-stormbootx-rustnic-disk-ff0b08d97bd17adf`, `golden-stormbootx-mlx5test-080e564585c9a87c`. Promotion with #263's, after the X9 boot. mlx4 not run here (no ConnectX-3 in QEMU).

- [x] **#261 — a kernel that is not Linux (StormKernel), and the initramfs from a second golden (P2). Closed 2026-11-27 by the owner: "Why would we change stormbootx for stormkernel, no. stormkernel must boot as a linux kernel."** No change in stormbootx, stormuefi or stormblock: stormkernel boots as a stormcos-layout image (stormuefi + a pallet with `kernel`/`initramfs`/`cmdline`), which already works for any PE/COFF EFI-stub kernel (README, *Where it sits in the boot*). Option A (the master's pick, before the override) was never committed; no stormblock or stormcentral issue was filed.

- [ ] **#263 — server8 (X9) drops to the EFI shell from a stick made of the served files (P1).** Not the files: the manifest's lines are the golden's whole `media/` tree. The timeline, from `server8-20261126-191200.log` and its `.times` (install server8-1795720288): boot 1 started stormbootx 0.43.0 through `startup.nsh`, which set its guard. stormcentral pressed the power button at 19:12:13. Boot 1 still claimed at 19:12:15, attached and chain-loaded stormuefi (`SELECTED kernel1 v67`), then the machine went off. That boot never returned to the shell. Boot 2 (AMI `EFI Shell version 2.31`) mapped fs0 and went straight to `back at the shell`: the guard `stormbootx_started` had survived the power-off. stormcentral's half (a power action cutting a boot already under way, and counting its claim) is stormcentral#1834. Fix 69364fb (v0.46.1): `set -d stormbootx_started` before the loop; `STALE_GUARD=1 shell-ovmf` plants the guard NV for both shells. The stick needs only its root `startup.nsh` (sha256 `b5d0c9aa…`). The v0.46.0 stick images for the owner are carried off a build of 5a8b93a (#262 comment; the `-disk.img` is byte for byte forge's). 3171ef3's full sc-build passed (20261126-194756-3171ef34); tag `v0.46.1`; goldens at 0359d16: `golden-stormbootx-rustnic-405a69b006426ce7`, `golden-stormbootx-rustnic-disk-af70e44fdf7d0b0f`. Left, the master's (a session may not run `testhost install`): a pve install showing `stormbootx 0.46.1 (0359d16)`, then promote rustnic serial 16 as a canary (v0.46.1 rather than v0.46.0: the promotion carries `startup.nsh`); and server8 booting the fixed script through its shell after a reset, which closes this.
      **P0 since 2026-11-27 00:30Z:** the owner's v0.46.1 `-usb.img` stick also stops at `Shell>`, with no `starting stormbootx`. Every boot that worked on server8 came from a firmware boot option (the v0.35.0 hybrid ISO); every failure went through the AMI EFI Shell 2.31. Aptio 4 gives no boot option to a GPT + FAT32 stick, so an X9 stick should be the ISO (#55). v0.46.2 (24d38a4, e0c49c7, 7d47de1): `startup.nsh` prints the guard as found, resets it to `no`, and prints what each mapped fsN carries; stormbootx prints why it returns, and waits 30 s before returning to an EFI Shell (found through the launcher's parent handle). Quick shell set PASS on 7d47de1; full suite 20261127-010617-7d47de19. v0.35.0's ISO (`30f13448…`, = serial 4's golden) and disk image carried to `tmp/dl-0350/`. The master's rollback by promotion cannot reach v0.43+ sticks: stormcentral writes no `downgrade true` (#96), said on #263. Full suite PASS on 7d47de1 (20261127-010617-7d47de19, 3198 s); tag `v0.46.2`; goldens at b67d52f: `golden-stormbootx-rustnic-d165b0a08168dce2`, `golden-stormbootx-rustnic-disk-7015a7867d4157a7`; ISO, `-usb.img`, disk image and `startup.nsh` in `tmp/dl-0462/` (on #263). A session cannot power server8 (refused; lease released). Left, the master's or owner's: server8 booted on the v0.46.2 `-usb.img` (the capture names the failing step) and on the ISO (a firmware boot option), then the pve install and promotion.
      v0.46.4 (690c11b, tag `v0.46.4`): `startup.nsh` also writes the guard as a stored `no` (`set stormbootx_started no`), in case AMI's Shell 2.31 takes neither `set -d` nor a volatile set over a stored variable. Eight shell-ovmf boots PASS (new: `STALE_GUARD=1 SECOND_CD=1`, one start); full suite PASS (2795 s). Goldens `golden-stormbootx-rustnic-e470838d225d9093`, `golden-stormbootx-rustnic-disk-3c1d8eb7c965d88f`; images in `tmp/dl-0464/` (on #263). Left: the owner's 6 am server8 boot on the v0.46.4 `-usb.img`, then the ISO, then promote e470838d.
      The master asked (23:57Z) whether a v0.46.0 stick can self-update on the X9. Answered on #263 (2026-11-27): no. The update runs inside stormbootx, and a stored guard stops the old script from ever starting stormbootx, so that stick needs one flash, its `startup.nsh` replaced, or `set -d` at `Shell>`. Where the shell never stored the guard (the Dells), `apply()` writes the new `startup.nsh` before its warm reset, so the update finishes. No X9 promotion before server8's capture shows `the guard is now "no"` and then `starting stormbootx`.
      **2026-12-01, the owner's new direction:** fix the shell path now, deliver it by signed self-update from sticks as old as v0.35.0, and use one build and one OVMF round before an X9 `wait-hardware` boot. The code removes the shell environment guard entirely: `goto done` after the first returning agent preserves #180 without state that AMI can keep across power cycles. `tests/shell-ovmf.sh` exercises both shells with a stale non-volatile guard and two media; `tests/update-ovmf.sh` builds the real v0.35.0 binary with a generated test key, signs a newer release, checks that `startup.nsh` is replaced, and boots the updated stick through both shells. A stick already at `Shell>` still needs one direct `fsN:\EFI\BOOT\BOOTX64.EFI` launch to execute its signed update; no re-flash. First `sc-build --wait` at 86c0839 failed in the old EDK Shell two-media test: it printed `exit: Invalid argument - '/b'` and started the second agent. Changed to the Shell level 1 `goto done`; pending the one follow-up build, the X9 boot, then promotion. 2026-12-02: two test-harness faults in the full build, fixed without touching what ships: 2292a33 fetches the v0.35.0 tag by URL (sc-build's checkout has no `origin`), ef46651 lays the v0.35.0 stick down with v0.35.0's own `build-boot-agent.sh` (ours refuses a binary without Cargo.toml's version). Full suite PASS on ef46651 (2864 s): `[legacy-0350]` v0.35.0 -> v0.47.2-test, `startup.nsh` and `BOOTX64.EFI` replaced, serial 4 passed its trial; then with the stale NV `stormbootx_started=yes` both the old shell and Shell 2.x printed `starting stormbootx from` and `stormbootx 0.47.2`. Tag `v0.47.2` on ef46651; image requested. Left: the X9 boot (`wait-hardware` server8), then the master's promotion.

- [x] **#262 — the fresh install's wipe (P0; the owner, 2026-11-26: "can you build your wipe into stormbootx? (And make sure it does not wipe itself)", stormcentral#1823).** d39350c + 82065cf, v0.46.0. The intent `fresh`, or `wipe: fresh` in install-config.yaml on an install, wipes every fixed drive the install takes after the claim and before the installer (`src/wipe.rs` decides, `hardware::wipe_fresh` writes and reads back). Never: the boot medium, removable or USB, a drive with `\stormboot` or a stormdist medium, one `storage: drives:` leaves out, a read-only one. Refused when no drive is the boot medium. `StormBootWipe` hands the lines to the installer. Done 2026-11-26: the full sc-build passed on 82065cf (20261126-180732-82065cfa, 2609 s; net-ovmf `fresh`/`freshno`/`freshic`). Goldens at 5a8b93a: `registry/stormbootx-rustnic:8ff295103543c230`, `registry/stormbootx-rustnic-disk:0197be2529e18e3c`. The engine refuses `fresh` until stormblock#754; until then `wipe: fresh` in install-config.yaml is the way in. Not yet seen on metal.

- [x] **#237 — review finding 9ddc02f6bbad in `crates/stormbootx-stick/src/main.rs` (P1). Done 2026-11-21:** e08c60c + 5abe76f + 686f8e9; the full sc-build passed on ede07b3 (#239's, a descendant: 2644 s), with stick.sh `idfail`/`idread`/`idro`/`idcut` and update-boots `idfail` (686f8e9's own run had been lost to stormcentral#1638).
      `carry_identity` (stick and `selfupdate.rs`) logged a failed write of
      `local.conf` and went on to the trial and the swap, so the new
      `stormboot.conf` dropped the machine's `name =`/`tag =`; a read error
      of `local.conf` read as an empty file. Fix: `carry_identity` is a
      `Result`; a read or write failure aborts the update before the trial
      ("nothing changed", the `.new` files and payload removed). The new
      `local.conf` is `local.conf.new`, written and read back, then the
      old is `.prev`, `.new` takes its place, `.prev` goes; while only
      `.new` is there (a cut between the renames) every reader takes it
      (`config.rs`, both updaters). Tests: stick.sh `idfail` (a
      `local.conf.new` that cannot be written: the update stops, the old
      conf and its name stay, no trial) and `idread` (an unreadable
      `local.conf`: the same), `idcut` (only `local.conf.new` there: read
      and kept); update-boots `idfail` on the UEFI side.

- [x] **#259 — secret scan, `generic-api-key` at `CLAUDE.md:642` (P1). Done 2026-11-23:** a false positive. In the Status line's v0.33.0 entry the rule took "API" as its keyword, the comma after "port 9180" as an assignment, and "Ed25519-signed" (3.52 bits, over the rule's 3.5) as the value. Reworded to "port 9180 taking Ed25519-signed commands" rather than allowlisted; no `.gitleaks.toml`. The rule's regex and entropy, run over CLAUDE.md, CHANGELOG.md and this file, match nothing. Full sc-build passed on 87b54b0 (2634 s).
- [x] **#242 — review finding 6406ecfd9ee8 in `src/handoffguard.rs` (major). Done 2026-11-21:** 7c98c72 + e9c57f9; full sc-build passed on e9c57f9 (2985 s), and no boot in it printed the attached-read line. Reproduced on wip/242-repro (e8e064f: the old `arm` read `local.conf`, `local.conf.prev` and `stormboot.conf` with the image attached).
      `handoffguard::arm` runs with the image attached and read
      `handoff_watchdog =` there (`config::conf_text`: `local.conf` and
      `stormboot.conf` off the medium), in the window #46 keeps the medium
      shut. Fix: `handoffguard::prepare` reads it at start, after
      `api::init`, and `arm` takes the stored value (300 s if never read).
      `config::read_bytes` says `… read from the boot medium with an image
      attached (#46)` whenever `lastlog` is sealed, so any other such read
      shows. Test: net-ovmf `watchdog`: `watchdog 15 s` armed, and the read
      line must not appear (on the old `arm` it does). An ejected CD at
      `attaching` was tried first and proved nothing: OVMF's FAT still
      answered the old code's read with the 15 s.

- [x] **#238 — review findings 72491726eb32, c231b2695f8c, d5f305f99f7a, 4f8442f65a87 in `src/api.rs` (major). Done 2026-11-21:** a2ff54d; full sc-build passed on a2ff54d (2839 s). Reproduced on wip/238-repro (4b9f09e: the four new boots on the old api.rs all fail).
      (1) A signed `hold` taken in a hold with `hold_retry =` set only made
      the hold forever: the retry still restarted the boot. Now `Next::Hold`
      in the hold turns the retry off, as `Stop::Hold` at a fixed point
      always had. (2, 4) `set_floor` only warned when `StormBootCommandId`
      was not written, and `accept` queued and answered 202 anyway; an
      unreadable or malformed floor read as 0. Now the floor is written and
      read back before the command is queued, or it is refused (503, never
      run); only an absent variable is 0 (`command::floor_text`, host
      test), any other read is no floor, and no command is taken that boot.
      (3) The hold counted 100 ms a pass and not the time in record reads
      (30 s each on an engine gone quiet), commands or flushes. Now every
      deadline is on `net::now_ms` (the TSC), and each record read is
      bounded, connect to the reply's end (`TcpSocket::until`), by
      `RECORD_SECS` (5) and what is left of the hold and its retry; done
      reports by `DONE_SECS` (10). Tests: api-boots `apiretry`,
      `apistall` (the stub's `command.hang`), `apifloor` (`bootvar.py
      --var`: the variable as NV|BS, so the firmware refuses the write)
      and `apifloorbad`.

- [x] **#239 — review finding 7e4c6aff3459 in `src/registry.rs` (major). Done 2026-11-21:** ede07b3; full sc-build passed on ede07b3 (2644 s; the first run of the job lost net-ovmf's `intent` boot to a QEMU exit in PEI, before stormbootx started, and the rerun passed). Reproduced on wip/239-repro (740b374: nics 0-2 spent the 15 s, `no boot port … asking api_port`, nic 3 reached api_port).
      The boot-port probe (#183) had a fixed 15 s for the connect, and
      `connect_within` gives each leased NIC 5 s while another is left: with
      four leased NICs and only the fourth on the engine's wire, the first
      three spent the budget, the fourth was never asked, and `find_engine`
      fell back to `api_port` (TLS once stormblock#524 lands: no claim, no
      boot). Fix: `TcpSocket::connect_each` (net.rs), used for the boot port
      only: past `secs` the connect still gives every leased NIC that has had
      no try its 5 s, and a try in flight finishes; the reply's bound
      (`reply_secs`) is set apart from the connect's. Every other caller of
      `connect_within` is unchanged. Test: net-ovmf `bootport-fourth`
      (`BOOT_DEADNICS=3`: three slirp NICs ahead on the bus whose router is
      10.0.2.4, so 10.0.2.2's ARP is never answered and the SYN never
      leaves; `nic 3 … reached` the boot port, never `api_port`).

- [x] **#236 — review finding 89b3587e2182 in `src/ui.rs` (P1). Done 2026-11-21:** dea48a6 + 56b93d6 + dcc5106; full sc-build passed on dcc5106 (2534 s). Reproduced on wip/236-repro (a no-pallet image booted under the frame). v0.45.5.
      Every attached image's bootloader ran under the panel's ConOut hook:
      a menu or prompt not shown, its keys and F2 dead. Fix: the panel stays
      only for a stormcos image (a pallet in its GPT, `esp::has_pallets`):
      its bootloader is stormuefi, lines only, no keys (#220 unchanged).
      Any other: `ui::handoff(.., false)` suspends the panel before
      StartImage on both paths (before the guard's arm, so no panel row is
      painted over it), `handed_back` resumes it. Tests: esp host test;
      `gpt4k.py --pallet` for the stub's image; net-ovmf `plainimg` and
      `plainimg-bridge` (no pallet: the console line, the attach, the
      payload, no frame under it).

- [x] **#235 — review finding c3c3cbf2d83b in `src/shell.rs` (P1). Done 2026-11-21:** d963973; full sc-build passed on 067207d (2507 s, `pcicmd`). Reproduced on wip/235-repro (after `pci` the firmware stopped the drivers under the bus and the console never answered again). v0.45.4.
      The console's `pci` opened each PCI root bridge `EXCLUSIVE`, which may
      disconnect PciBusDxe and every driver under it (the NICs the stack
      holds SNP pointers to, the local disk), and where refused it skipped
      the bridge silently. Fix: a `GET_PROTOCOL` open (`blockio::open_get`),
      as 1a9e601 did for the old FEC pin; a bridge that will not open is
      named. Test: net-ovmf's `pcicmd` boot types into the console
      (`BOOT_TYPE`, `screen.py type`): `pci` must list the virtio NIC, then
      `connect` to the stub engine over the live stack must open, then
      `boot` falls through to the local disk, which starts. Reproduced on
      the old code first (expect-fail).

- [x] **#234 — review finding ad40f4d4558e in `scripts/build-boot-agent.sh` (P1). Done 2026-11-21:** 7b70f88 + d674e9c; full sc-build passed on d674e9c (2511 s, `pinned` boot). Reproduced on wip/234-repro (the old pinned medium asked the engine, was told `local`, attached nothing). No image: no golden pins (no medium's bytes changed).
      `--pin`/`--portal` wrote portal, port, nqn and nsid but not
      `claim = no`, and `config::resolve` defaults the claim on: a pinned
      stick still read the engine's intent and claimed, so an engine's answer
      replaced the pinned namespace, and an intent of `local` skipped it.
      Fix: the pinned conf says `claim = no`. Test: net-ovmf's `pinned` boot
      (`BOOT_PIN=1`), with the stub engine up, answering the claim and
      saying `local` for this MAC: `claim : disabled by the config file`,
      the pinned namespace attached and the payload started, and the stub
      never asked for health, intent or a claim.

- [x] **#233 — review finding 85c49e1e33d3 in `src/manifest.rs` (P1, security). Done 2026-11-21:** 9323036; full sc-build passed on it (2509 s). Reproduced on wip/233-repro (panicked at `manifest.rs:635`). v0.45.3.
      `dechunk` added a hex chunk size to `rd` unchecked: `ffffffffffffffed`
      wraps `rd + size + 2` to 1 on 64-bit, the guard passes and the slice
      panics, before the manifest's signature is checked (a boot stopped by
      an unauthenticated response). Fix: the chunk's end and its CRLF's end
      by `checked_add`, both ranges by `get`, a chunk longer than what is
      left refused. Test: host vectors in `src/manifest.rs` (the finding's
      body, `usize::MAX`, a size past the input, a missing CRLF), each
      `None`; on the old code they panic (reproduction, expect-fail).

- [x] **#232 — review finding b96775eacdee in `crates/nvme-tcp-initiator` (P1, security). Done 2026-11-21:** 3c20e1d + 63faa6a; full sc-build passed on 3c20e1d (2587 s), crate tests + clippy on 63faa6a. Reproduced on wip/232-repro (a 12-byte R2T panicked at `le32`). v0.45.2.
      `recv_pdu` checked only plen, hlen >= 8, then allocated `plen - 8`
      (up to 4 GiB) and indexed fixed fields: a CapsuleResp with plen = hlen
      = 8 panicked at `rest[..16]`, short R2T/C2HData in `le16`/`le32`.
      Fix: `check_header` (pure) before anything past the common header is
      read: hlen exactly 24 for CapsuleResp, R2T, C2HData and the
      termination PDUs (digests are declined), plen 24 for CapsuleResp and
      R2T, C2HData's PDO within hlen..=plen and its payload at most
      `TRANSFER_CEILING` (512 KiB, the largest command this client issues),
      a termination at most 152; any other type refused before its body is
      read. ICResp's hlen/plen must be 128. Checked arithmetic for DATAO +
      DATAL and R2T offsets. Tests: host tests with the fake controller
      sending each malformed PDU (an error, no panic, no allocation).

- [x] **#231 — review findings in `src/net.rs` (P1, stormcentral#1558). Done 2026-11-21:** 04e0ad9 + 0336c44 + f9b80bd; full sc-build passed on f9b80bd (2665 s; `nicfail`: given back, PXE on it booted the payload; api status `"addresses":["10.0.2.15"]`). Reproduced on wip/231-repro (expect-fail: `UEFI PXEv4 … Not Found`). v0.45.1.
      1. 47063dda87c6: a NIC whose init fails after the exclusive SNP open
         keeps it (never closed, never reconnected), so the firmware's
         PXE/HTTP on it is gone exactly when the fall-through needs it. Fix:
         `SnpOpen`, a guard made at the open, closing and reconnecting on
         drop; `Nic` holds it, `release` gives back through it. Test:
         `tests/nicfail-ovmf.sh` builds stormbootx with
         `STORMBOOTX_NET_TEST_FAIL=0` (a test build only: nic 0 fails after
         Start/Initialize) and net-ovmf's `nicfail` boot (`NICFAIL=1`)
         requires the give-back line and the firmware's PXE booting the
         payload on that NIC; reproduced first on the old code (expect-fail).
      2. 26ccc36ac667: `Nic::serve` → `api::answer` → `status_json` →
         `net::addresses` → a second `&mut Net` while the NIC is borrowed.
         Fix: the addresses are snapshotted before a NIC is polled and handed
         to `api::answer`; `net()` refuses while a NIC is being polled, so no
         callback can take the stack again. api-boots' status must still
         carry `"addresses":["10.0.2.15"]`.

- [x] **#241 — review finding dbebc4b303b0 in `src/localinstall.rs` (P1, security). Done 2026-11-20:** b817d54, full sc-build passed on 9993f28 (dist-ovmf `fixed-otherkey`, `fixed-off`, `two` PASS); the old code failed `fixed-otherkey` (started the refused stick's ESP as the local disk).
      A rejected, `off` or second stormdist medium on a stick that says it is
      fixed stayed eligible for `find_local`. Fix: `find` marks every
      recognised medium `not_local` before the check, scans all disks, runs
      under `off`; `NOT_LOCAL` a set; `local_disks` honours it. Test:
      dist-ovmf `fixed-otherkey`, `fixed-off`, `two`; reproduction on the old
      code (`wip/241-repro`, `ONLY=fixed-otherkey`, expect-fail).

- [x] **#230 — review finding 376240a9715a in `src/espfs.rs` (P1). Done 2026-11-20:** 557ac8f, full sc-build passed (espprobe: `held open, it stays … (ACCESS_DENIED)`, then `withdrawn`). A
      failed `UninstallProtocolInterface` of the ESP's filesystem was
      ignored, so the image could be unloaded under it. `espfs::withdraw` is
      `Result`, keeps the records that stay, `blockio::withdraw` returns the
      error (main resets). espprobe holds it open `EXCLUSIVE` and requires
      the refusal (`tests/esp-ovmf.sh`).
- [x] **#229 — review findings in `src/selfupdate.rs` (P1, stormcentral#1558). Done 2026-11-20:** all three fixed; the full sc-build passed on 9993f28 (2685 s: bootrec host suite, update-ovmf's migration, trial, `held`/`revert`, `cut` and the four `launch-*` boots, stick.sh). v0.45.0.
      f0736064aeff and a689832bcbe2 fixed in f81ae24 (sc-build passed).
      **1e8c7deb4259 (no bootable path between the two bootloader renames):
      the master's call on #229 (2026-11-20, not an owner ruling): a stable
      launcher that is never renamed, keeping last-known-good + new, older
      pruned.** Design, in order of the commits:
      1. `src/bootrec.rs` (core-only, host-tested, `rustc --test`): the boot
         record `\stormboot\boot.a` / `boot.b` — `stormbootx-boot 1`, `seq`,
         `payload <path>`, `sha256`, `check` (SHA-256 of the lines above).
         Two slots, each write goes to the invalid or lower-`seq` one with
         `seq + 1`: a torn write is an invalid record, and the other stays.
         `order`: valid records newest first, then `stormboot/stormbootx.efi`.
      2. `src/launch.rs`, bin `stormbootx-launch`: the medium's
         `BOOTX64.EFI`/`BOOTAA64.EFI`. Reads the records with the firmware's
         SFS, loads each candidate payload (its SHA-256 checked) from a
         buffer under its file path, starts the first that loads, returns
         its status. Quiet unless it skips one. Updates nothing.
      3. Layout: `build-boot-agent.sh` lays the launcher at the removable
         path and stormbootx at `\stormboot\stormbootx.efi` (`--launcher`,
         else a sibling `stormbootx-launch.efi`, else built); `--probe` as
         before. Goldens build and carry it; layout tests check it.
      4. `selfupdate.rs`: the running payload is its LoadedImage file path.
         With a launcher, the manifest's `stormboot/stormbootx.efi` is
         compared with the running payload and a new one is written as
         `stormboot/payload/<serial>.efi` (other payloads but the running
         one pruned first), the journal records it (`@path`, `good =`), and
         the activation is a record write; the launcher is never touched.
         Revert: a record for `good`, then the failed payload deleted. A
         start whose running payload is not the one on trial (activation
         never happened, or the launcher fell back) puts it back. A medium
         with no launcher (stormbootx is `BOOTX64.EFI`) takes the release
         by the old swap, once: that is the migration.
      5. `stormbootx-stick`: the same activation.
      6. Tests: bootrec host test; launcher boots (torn newest record, bad
         payload hash, no records) in `update-boots.sh`; the update boots
         on the new layout; stick.sh. Docs, CHANGELOG, v0.45.0.
- [x] **#201 — retire nic-drivers as a boot helper (P2). Done 2026-11-15:** 972defd; sc-build of it passed (the refusal, the rustnic golden, usb-layout, media-ovmf virtio). Registry removal sent to the master; leftovers stormcentral#1426, stormipmi#110, stormd#74. No image: no medium's bytes changed.
      No medium takes it as an input (#52), it holds no iPXE (#91), and the
      owner left it out of the release (stormcos#881: carry the small media,
      fetch baremetalservices, nic-drivers neither). Plan:
      1. `deploy/build-golden.sh nic-drivers` refuses, naming #201;
         `scripts/build-nic-drivers.sh` stays (the rustnic media build it).
      2. README golden table, presentation, CLAUDE.md, CHANGELOG.
      3. `stormcentral note` to the master: `component rm nic-drivers`.
      4. File the leftovers: stormcentral (tier.rs list, the `--drivers`
         input path), stormipmi (bootfetch's left-out row), stormd
         (example.toml).
      5. sc-build: the refusal and the rustnic golden built.

- [ ] **#219 — forge1 freezes at the kernel handoff with stormnic-mlx5
      bound; serial dark from driver binding (P1, the master,
      2026-11-14).** Two screens frozen on `EFI stub: Loaded initrd`, for
      ~2 h each until a hard cut; the serial log ends at `binding the
      platform's own drivers first`. Plan:
      1. Serial past driver binding: `ui::begin` keeps the serial consoles'
         ConOut pointers from before any `ConnectController`; a connect that
         rebuilds a terminal leaves them stale (dark, or a freed instance).
         Re-read the consoles after every `connect_all`, after the take-over
         and at the handoff, and say when they changed.
      2. A breadcrumb at ExitBootServices (`src/handoffguard.rs`): an
         allocation-free, one-shot `BEFORE_EXIT_BOOT_SERVICES` notify writes
         `handoff : ExitBootServices called …` to the serial consoles and the
         panel's handoff line; an `EXIT_BOOT_SERVICES` notify at
         TPL_CALLBACK (after the drivers' TPL_NOTIFY ones) paints a green line
         along the screen's bottom edge: every handler returned. A frozen
         screen then says which side of the drivers' quiesce it stopped on.
      3. A watchdog: the UEFI watchdog armed at the handoff (`handoff_watchdog
         =`, default 300 s, `off`), off again if the bootloader returns. It
         covers a hang before ExitBootServices; after it only a BMC watchdog
         can, which needs the OS to take it over: a question for the owner.
      4. net-ovmf: tcp4probe told by an SMBIOS OEM string to call
         ExitBootServices (`ebs`: both breadcrumbs' serial line, then its own
         line past EBS on COM1) or to hang (`watchdog`: the reset ends QEMU).
      5. The mlx5 driver's ExitBootServices quiesce filed on stormnic-mlx5.

      **Done from here (2026-11-14):** e3dd051 (code, tests, docs), v0.43.0
      (5521587). The full sc-build passed on e3dd051 (1822 s). net-ovmf
      `ebs`: the line came before ExitBootServices, tcp4probe got past it,
      and the bottom 8 rows were green (10240 of 10240 pixels at 1280x800).
      `watchdog`: `handoff_watchdog = 15` reset the VM 23 s into the boot.
      Image requested (build d1175bc61aad). stormnic-mlx5#15 filed. Still
      open: the console rescan is unproven on forge1, because OVMF never
      rebuilds a terminal. A hang after ExitBootServices needs a BMC
      watchdog the OS takes over, which is a question for the owner on
      #219.
      **2026-12-02 (v0.50.1, 6be5e34):** C2NR0Q2's 2026-11-26 capture
      (`/var/lib/stormcentral/console/C2NR0Q2-20261126-173556-before-hard-off.png`,
      v0.43.0) has the green line along the bottom: every ExitBootServices
      handler had returned and the kernel had the machine. The row above
      still read `[ .. ] handoff  EFI stub: Loaded initrd …` over a stopped
      clock, because the R230's firmware does not signal the UEFI 2.8
      `BEFORE_EXIT_BOOT_SERVICES` group, so the guard's row never showed.
      That frame is what was read as a freeze on 11-26 (server8 ran v0.35.0,
      no guard; both boots were #265's clone claim). Now `at_ebs` writes the
      handoff row as done into each screen's linear framebuffer
      (`ui::raw_done`, `Mark::poke`: memory writes only), on any firmware.
      net-ovmf `ebs` expects the arm line's `the handoff row done on 1
      screen(s)` and prints the frame as a PNG. The serial past driver
      binding is proven on metal: C2NR0Q2's console of install
      C2NR0Q2-1796216787 (2026-12-02, v0.46.1, rustnic with mlx5) runs from
      `binding the platform's own drivers first` through the claim,
      `RESULT: image attached`, the guard's arm line and stormuefi into the
      kernel's command line. It has no `ExitBootServices called` line (the
      R230 does not signal the 2.8 group), so the serial said nothing about
      the handoff either: v0.50.1 also writes `handoff : every
      ExitBootServices handler returned; the kernel has the machine` to the
      UART by port I/O at `EXIT_BOOT_SERVICES` (`src/spcr.rs`: the SPCR's
      I/O port, else a serial device's `Acpi(PNP0501, UID)`). Left: a metal
      capture with the done row and that serial line.

      **2026-11-15, the master:** no freeze. A RAM-only maint boot of serial
      15 on C2NR0Q2 showed the same screen (`Loaded initrd`, bar at 188 MiB,
      clock stopped) while the kernel came up and leased both ConnectX ports
      2.5 min later: the screen is the panel's last frame (nothing redraws
      it after StartImage), and the maint image sends no syslog. Decision:
      neither a BMC watchdog (A) nor a stormcentral power-cycle (B). The
      hard-cut accounting is filed on stormcentral. What stays is item 1 on
      metal: waiting on the master's hardware boot of forge1 with a captured
      serial console, which must carry the lines past `binding the platform's
      own drivers first` (claim, `RESULT`, `handoff : ExitBootServices
      called …`).

      **2026-11-25, the master:** the hardware queue item is cancelled
      (owner: "There should be no hardware issues"; hardware time is the
      owner's to schedule). Nothing is left to build or test from here:
      every part OVMF can show passed on e3dd051. The issue stays open
      until the owner names the machine (forge1, rustnic medium, serial 15
      or later) and the day; the master re-proposes it then. Checked again
      2026-11-24: no code change pending.

- [x] **#213 — a failed self-update trial explains itself (P1, the master,
      2026-11-14).** C2NR0Q2's serial 8 trial left no line anywhere: no
      lease (no syslog), no console capture, and the claim said only
      `failed:8`. Plan:
      1. `src/lastlog.rs`: every start writes its console (netlog's
         history, `logwire::excerpt` to 64 KiB) to `\stormboot\last.log`
         at fixed points before the attach: after `at_start`, after each
         media driver starts, after the drivers, after `net::up`, at every
         `netlog::flush`, before a revert's chain-load. Never after the
         attach (#46) until `withdraw`; never on a read-only medium or a
         RAM disk. The previous start's file is read first.
      2. The revert keeps the failed trial's last start as
         `\stormboot\trial.log`.
      3. The claim's `agent` carries `trial_log` (on `failed:<n>`, 6 KiB),
         `last_log` (3 KiB) and `log` (this start so far, 4 KiB), escaped
         and cut to fit stormblock's 16 KiB `agent`; a too-large agent
         drops the logs, never `update`.
      4. `GET /api/v1/log/last` and `/api/v1/log/trial`.
      5. update-boots: last.log/trial.log on the disk, `trial_log` in the
         revert's claim, the agent kept (≤ 16 KiB). logwire host tests.
      6. stormcentral's half (keep it with the family's status, print it in
         `stormbootx status`) filed on stormcentral.

      **Done (2026-11-14):** 290aac2 (code, tests), 442a5fe (docs), v0.42.0
      (7f93147). The full sc-build passed on 290aac2 (1786 s): update-boots
      found the failed trial's second start in `last.log`, then `trial.log`,
      and the revert's claim carried `"update":"failed:8",…,"trial_log"`;
      every claim's agent was kept (≤ 4.2 KiB). Image requested (build
      1666a73af1da). stormcentral's half: stormcentral#1405. Not yet seen:
      a real stick's trial on metal (C2NR0Q2's restored serial 4 predates
      this, so it reports no log until its stick carries v0.42.0).

- [ ] **#203 — the FEC API, the wanted mode as a setting, and a boot that
      resets until the card runs it (P0, the master for the owner,
      2026-11-13).** Owner: "a 25G port's FEC is fixed by the standard, not
      by timing"; "nothing is to be hard-coded"; and (2026-11-13, to this
      session) "the boot will foobar if you dont reboot! the fec needs to be
      right other no point in booting". Plan:
      1. The pin compares what the card **runs** (`current`), not only NV
         next-boot. current ≠ wanted: write NV if next differs, record,
         warm reset. Still wrong after it: one cold reset (recorded stage).
         Still wrong after that: no boot; `Stop::Failed` once the network
         and API are up, then the hold, so `fec` commands can fix it. Never
         a loop: the `StormBootFecPin` record carries the stage. No link
         state reaches any of it (`connectx::pin_action`).
      2. Wanted mode: `fec_pin = rs|fc|none|off` (25G ports; other speeds their standard; no `auto`, no `default`), per port
         `fec_pin.<MAC> = …`, and a speed → FEC table `fec_table.<speed> =`
         with IEEE defaults (10G none; 25G rs; 50G/100G rs; 50G-PAM4,
         200G/400G rs-544, which a CX-4 has no NV value for). Per port beats
         the table. No per-machine or per-card values in code.
      3. `GET /api/v1/fec` (open, like `/inventory`): scan, ports with bdf,
         mac, speed, nv_current, nv_next_boot, link (settled), wanted {value,
         from}, the record. Signed `fec <BDF|MAC|all> <value>`, `fec-reset`,
         `fec-set <value> [MAC]` (writes `local.conf`).
      4. Tests: fecpin-ovmf (a card that stays wrong: warm, cold, hold),
         api-boots (`/fec`, `fec all rs`), command.rs host tests.
      Done: forge1's console shows both ports RS and :80 UP with .203.
      State (2026-11-13): 1, 2, 3 (`GET /api/v1/fec`, `fec`, `fec-reset`)
      and 4 (fecpin-ovmf's warm/cold/hold boots and its `api` boot,
      command.rs's `the_fec_verbs`) are in; the targeted sc-build passes.
      `fec-set` (writing `local.conf`) is not: `fec` + `fec-reset` cover
      the done line, and the media's `fec_pin` stays the owner's setting.
      Next: the full sc-build, the image, the forge1 boot (wait-hardware).
      Decision (master, 2026-11-13: 25G → RS by capability), then the
      owner: "no auto - 25gig = rs" and "set the fec standard per card nic
      optic speed standard. Double auto is a problem". So no `auto` mode:
      `fec_pin = rs` (every golden) is the 25G ports' FEC, other speeds
      their standard's, never the card's negotiated `default`; table and
      per-port key as overrides.
- [x] **#207, #209, #210, #211 — pin e1000e bd67192, igb 6990341, virtio
      2dcafd3, ixgbe 02fcc5d (the port contract line).** sc-build 25abfde
      passed (all six drivers with same_ids, the rustnic golden and stick,
      virtio/e1000e/igb boots showing each new line, net-ovmf whole,
      REPRO_MEDIA). Golden golden-stormbootx-rustnic-3a9c7bf19e9aba2d. #207,
      #209, #210 closed (no stormcentral item); #211 shipped (proof: the
      media label); #194 superseded by #211. ixgbe's line waits for an X9
      blade.
- [x] **#208 — pin stormnic-mlx4 v0.3.0 (398a1a4; the issue's full hash
      398a1a4bd8b5… is a typo, v0.3.0 is 398a1a4f10ad…): the per-port
      contract line.** sc-build 652a2ac and 25abfde passed; shipped in
      golden-stormbootx-rustnic-3a9c7bf19e9aba2d (proof: the media label).
      QEMU has no ConnectX-3: the line itself is seen on an X9 blade.
- [x] **#202 — forge1's FEC pin read 0 ports (P0, the master for the
      owner, 2026-11-13: "fix the fec on port 80 tonight, in stormbootx!").**
      forge1 (R6415, B6B0PY2) logged `fec pin : rs …: 0 port(s) read` with no
      port line and no error. Cause: its ConnectX-4 Lx has never had a FEC
      TLV written, and MNVDA answers "resource not available" (status 8) for
      a TLV not stored in NV. mlxfec took that as "no such port" and broke
      out of the loop silently. The R230's card read only because the
      2026-09-07 self-heal had written it. Fix: `nv_get` re-reads with the NV
      header's `default_` bit (bit 23, as mlxconfig does). `set_port` starts
      from the default. A first port missing even as a default is an error
      line, never 0 ports. Next: sc-build, then v0.41.1, the goldens, and
      `wait-hardware` forge1 for the line `port 1: current …, next boot …
      (never written: the firmware's default)`, then `written rs` and one
      warm reset. 25G gets RS from the standard, never from link timing:
      `pin_action` still takes no link.
      **2026-11-14, 380ffae on forge1 (02:34Z):** the default read answers
      "resource not available" too: this card (15b3:1015) has no FEC NV
      TLVs at all, and the pin said `left as is`. The master for the owner:
      a 25G port is pinned RS at boot whatever the card stores; with no NV
      route, set PPLM `fec_override_admin` through the access register,
      read it back, say RS per port or fail loudly. Built (212d8ec), then
      **stopped by the owner the same night** ("the port poking is a driver
      problem, not a stormbootx problem"; "stormbootx cannot be reliable
      without a proper driver") and reverted unshipped (b326daa). Then
      (owner, the same night): no FEC configuration at all; "Stormbootx
      calls the driver, the driver resposible for the nic getting up -
      speed and fec". **Done:** the rustnic media carry stormnic-mlx5 with
      `prefer_media_drivers = virtio,mlx5` (fdaa0c4); the FEC step, pin,
      `fec =`, the `fec` commands and `/api/v1/fec`, mlxfec, fecpin,
      connectx and fecpin-ovmf are removed, and `StormnicFec` with them
      (nothing is handed down). The driver's half is stormnic-mlx5#8: the
      standard FEC for its media/speed at bind, one line per port (driver,
      speed, FEC, link). Next: the full sc-build, the golden request, the
      master's canary to C2NR0Q2, then forge1; #202 waits on
      stormnic-mlx5#8 for the FEC itself.
      **Then (owner): "we only use our drivers going forward"** (fc4101d):
      every stormnic driver on the medium takes the NICs it matches by
      vendor:device, no `prefer_media_drivers` (ignored, named); ixgbe, mlx4,
      igb are families too; `build-nic-drivers.sh` checks each family's ids
      against its pin. PCI-ID research for OEM relabels in `docs/pci-ids.md`
      (vendor:device, never the subsystem, as Linux); the gaps against
      Linux filed: stormnic-mlx5#9, stormnic-mlx4#32, stormnic-ixgbe#38,
      stormnic-igb#6, stormnic-e1000e#6.
      **Then (owner): the fw medium goes too, kept behind a flag**
      (`STORMBOOTX_FW_MEDIA=1`), and "No need to test till we have the
      driver fixed": no sc-build or image until stormnic-mlx5#8 lands; then
      bump `STORMNIC_MLX5_REF`, run the full suite, request the rustnic image.
      **Closed 2026-11-14, verified on metal.** Serial 12 (`mlx5@32ddb3f`):
      every ConnectX-4 Lx port with link ran `fec rs (standard for
      25GBASE-SR, running rs)`, set by stormnic-mlx5 at bind. Serial 14
      (`mlx5@9d86045`) leased, claimed and attached on C2NR0Q2 and forge1.
      forge1 02:26Z start (rustnic `mlx5@9d86045`), after the owner moved
      the cable to a working switch port: 84:00.0 (:80) `25GBASE-SR 25g …
      fec rs (…, running rs), link up`, 84:00.1 the same, nic 6 leased
      192.168.31.203. That was the pass the master named. :80 had been dark
      because of the switch port, not the FEC.
- [ ] **#218 — pin stormnic-mlx5 d11b572 (P1; stormnic-mlx5#13: link-down
      diagnosis lines under a port with no link).** Contains 9d86045; same
      IDs. Full sc-build of bdd4375 passed (1796 s; media label
      `mlx5@d11b572`, mlx5test boot); image requested (build 1e4d1f4e353b). Metal proof (forge1's 84:00.0 shows
      `port 1: PDDR troubleshooting:` and `port 1: PTYS:`) is the master's boot.
- [x] **#216 — pin stormnic-mlx5 9d86045 (P0; stormnic-mlx5#12: Receive
      drains the CQ, the DHCP lease over the mlx5 SNP).** Contains 32ddb3f;
      only `src/snp.rs` changed, same IDs. Full sc-build of 38469be passed
      (7 IDs, `mlx5@9d86045 test`, repro); image build 962fc0358b7d.
      Verified on metal by the master (2026-11-14/15): serial 14 on C2NR0Q2
      and forge1 leased over stormnic-mlx5, claimed, attached and passed its
      trial (17 s to attach); serial 15 (v0.43.0, d11b572, which contains
      it) the same on C2NR0Q2. Closed. Since superseded by #218's pin.
- [x] **#215 — pin stormnic-mlx5 32ddb3f (`fec_mode_active` bitmask
      decode; raw PPLM on FEC FAILED).** Same 7 IDs as `MLX5_TAKE_OVER`.
      Full sc-build of 4c6be65 passed (label `mlx5@32ddb3f`, mlx5test boot,
      repro); image build 1aae16f8c11e requested; shipped with proof
      `console: mlx5@32ddb3f`.
- [x] **#212 — pin stormnic-mlx5 09b0615 (stormnic-mlx5#8: the standard
      FEC at bind, PPLM, one line per port).** The same device IDs as 66de545.
      Full sc-build of 114d109 passed (`found: mlx5@09b0615 test`, repro);
      image build b0adfd41e197 requested; shipped with proof `console:
      mlx5@09b0615`. The master boots pvetest1, C2NR0Q2, forge1.
- [x] **#198 — install a release from a local stormdist ISO or stick,
      offline, with the medium's read rate (P0, the master, 2026-11-10).
      Released v0.41.0 (eeac3a2), closed 2026-11-10.** Decided (the master for the owner, 2026-11-10): option
      1, stormbootx finds the medium, checks it, prints its read rate and
      chain-loads the release's own boot; the release's initramfs lays the
      disk (stormblock#442). No layout writer here (#166). Plan:
      1. `src/distmedia.rs` (core-only, host-tested): ISO 9660 primary
         volume and directory records (stormdist/mkfs.iso.rs names:
         `RELEASE.TOML;1`, `BOOT.SIG;1`, `BOOT/ESP.IMG;1`), `BOOT.toml`
         (`release_sha256`, `esp_sha256`, `bios_sha256`, `mbr_sha256`), the
         read-rate line. `DIST_KEYS`: stormcentral's release key
         (`/api/v1/release/keys`, 43d06026…afd8; not the boothelper key).
      2. `src/localinstall.rs`: every present whole BlockIO (CD at 2048, a
         stick at 512) with `CD001` at byte 32768; `BOOT.sig` and
         `RELEASE.sig` against `DIST_KEYS`, `RELEASE.toml`'s digest against
         `release_sha256`; `boot/esp.img` read whole, timed (MiB/s, the
         bus), hashed against `esp_sha256`; then `BOOTX64.EFI` loaded from
         the firmware's FAT on that medium's ESP partition handle (as the
         firmware would boot it).
      3. When: `install_source = local` (stormboot.conf) before the
         network; otherwise forge first, and the medium only when the
         network boot gave no image **and** nothing local boots (an
         installed node with a stick left in boots its disk).
         `timing :` marks for find, verify, read, start.
      4. Test: `scripts/build-stormdist.sh` builds stormdist at a pinned
         commit; `tests/dist-ovmf.sh` makes a signed bootable full ISO with
         `stormdist make` (an ESP whose BOOTX64.EFI is tcp4probe) and boots
         stormbootx (built with `STORMBOOTX_DIST_TEST_KEY`) with it as a CD
         and as a USB stick: `local`, no network, forge first, a tampered
         ESP and another key refused.
      **State (2026-11-10): 1–4 done** (29f2478..2995d2e). sc-build of
      813f3ff (the targeted command): distmedia 9 host tests; `stormdist
      make` (v0.5.0) wrote a 72 MB release ISO; dist-ovmf's six boots PASS:
      `cd-local` read the ESP at 1.9 GB/s and started tcp4probe, which listed
      `RELEASE.MRK` on its DeviceHandle (the medium's ESP); `usb-forge` (no
      NIC) `64 MiB in 0.43 s, 147 MiB/s (usb: a USB 3.x rate)`, then the
      same start; `installed` booted the local disk; `tampered` refused on
      `esp_sha256`; `otherkey` refused on `BOOT.sig`; `off` looked at
      nothing. Full suite on 2995d2e: no warnings (1939 s). The tag
      `--locked`: dist-ovmf, the rustnic and fw goldens booted as
      `stormbootx 0.41.0`. Goldens requested at cae61d3 (stormbootx,
      -rustnic, -rustnic-disk, -stick, nic-drivers). The deck's first fit
      check found 11 of 14 slides overflowing, older than this: #200 (P3).
      **Not run:** a real release ISO (12.74's,
      stormcentral#876), metal, a BMC virtual CD, a USB 2.0 port, the
      release's initramfs installing (stormblock#442).

- [ ] **#197 — RAID controllers to IT/HBA before boot (P0, the master for
      the owner, 2026-11-08). Waiting on the owner.** Found: Dell's UEFI HII
      is the setup menu, which refuses the switch; a firmware switch means our
      own MegaRAID Fusion driver. "Set good" is mfiutil's
      `MFI_DCMD_PD_STATE_SET` 0x02030100; the personality DCMD is in no open
      source (Linux has only the capability bits); QEMU `megasas-gen2`
      (1000:005d) can't test either write. Asked on #197: (1) report-only
      here, with stormdrive#132's perccli doing the switch (recommended),
      (2) our own driver switches it, (3) 1 now, 2 later. No code yet.

- [x] **#195 — the rustnic media pin stormnic-mlx4 f3d3bc2 (v0.2.8; the issue
      asked v0.2.7 e961b52, its comment v0.2.8) (P2). Released v0.41.0,
      closed 2026-11-10.** Pinned in cb9417c. sc-build of cb9417c (1803 s)
      and of 2995d2e (1939 s): no warnings, the full suite;
      `STORMNIC-SOURCE.txt` mlx4 f3d3bc2 `locked`, 106,496 bytes, subsystem
      11; the rustnic stick `mlx4@f3d3bc2`; `REPRO_MEDIA` the same bytes.
      The tag `--locked`: the rustnic golden `stormbootx 0.41.0 …
      mlx4@f3d3bc2`. Goldens requested (cae61d3). **Left for the master:**
      an X9 on the rustnic golden: one `stormnic-mlx4 0.2.8: … port N: MAC
      …, link up 10G XFI, SNP installed` line per port, no earlier `link up`.

- [x] **#192 — the rustnic media pin stormnic-ixgbe 4b4813d (jumbo frames,
      stormnic-ixgbe#33, for #165) (P0). Released v0.39.2 (49395f0).** Pin
      bumped from 728b328 in `build-nic-drivers.sh` (e00ee3c); stormbootx's
      side of #165 was already done (5367332: option 26, and `net.rs` sizes
      its receive buffer from the SNP's `MaxPacketSize`).
      **State (2026-11-07):** sc-build of e00ee3c (1683 s): no warnings, the
      full suite; the rustnic tree's `STORMNIC-SOURCE.txt` names 4b4813d, its
      stick under OVMF `media : rustnic ixgbe@4b4813d …`; `REPRO_MEDIA` the
      same bytes from both builds. The tag `--locked`: the rustnic golden,
      usb/iso-layout, `stormbootx 0.39.2` under OVMF. Goldens requested
      (stormbootx, -rustnic, -rustnic-disk, -stick, nic-drivers).
      **Not run:** an 82599 at 9000 (OVMF has no Intel NIC). That is #165's
      close, `wait-hardware` on an X9 blade.

- [ ] **#99 — a parked cap9 lock cost the full wait per port (P2). Code in
      v0.32.0 (02d57cc); the metal check is the master's.** No console shows it
      yet (2026-11-06): C2NR0Q2's newest is v0.24.0 (`cap9 parked at 0x3`, `0x7`,
      and `0x462`, `0x466` on a warm boot, all unchanged values the rule takes),
      and forge1's `nic fec 143 ms` on v0.37.0 is `no ConnectX on the bus`
      (#186), so it never touched the lock. The rule is now `connectx::parked`,
      host-tested. `wait-hardware` C2NR0Q2; pass is `nic fec` near 0.5 s against
      ~4.3 s, `parked … for 0.0 s` per function. Closes on that boot.

- [x] **#189 — a clean `local` intent waited 5 s at `press c`, every reboot of
      every machine (P2, stormcos#804 fix 11). Released v0.39.1.** `Stop::Local`
      (the intent or a command asked for the local disk, nothing failed) with a
      local disk that can boot (`blockio::local_bootloader`) does not wait: a `c`
      already pressed during the boot opens the console (`shell::pressed`). Every
      failure, and a `local` with nothing local to boot, keeps the 5 s. `timing :`
      gives the fall-through's clock its own `clock`.
      **State (2026-11-06):** sc-build of 9217160 (1878 s): no warnings, the full
      suite; net-ovmf `localdisk` `fall-through 53 ms`, its bootloader started;
      `localdisk-key` a `c` sent during the boot opened the console;
      `localdisk-fail` 6.80 s (the 5 s and the failed claims, 1.8 s), `intent`
      (no disk that boots) kept `press c`. Negative control, the wait forced back
      (branch deleted): `fall-through 5.04 s`, failed as expected.
      **Not run:** metal: the next reboot's `timing :` line on an X9 (5.36 s
      before, so 360 ms beside the wait; `clock` now apart) and a Dell.

- [ ] **#186 — `no ConnectX on the bus` on the R6415's ConnectX-4 Lx (P1, the
      master, 2026-11-04). Finder released v0.38.1; the pin in progress.**
      Cause (forge1's console): the card is at `84:00.x` under a root bridge
      whose buses start at 0x80 (EPYC: 00, 40, 80, c0), and `mlxfec` started each
      bridge's walk at bus 0, which EDK2 refuses outside a bridge's range. Not
      the id list: 1015 is known. Each walk now starts at the bridge's first bus
      from `Configuration()` (our own parser in `connectx.rs`: uefi 0.39's panics
      on a tag it doesn't know), the shell's `pci` too, and `root bridge buses
      XX-YY: N function(s)` per bridge on the console.
      **State (2026-11-04):** sc-build of 84d19cf (1417 s, the second run; the
      first died on the build VM's DNS, `Could not resolve host: github.com`): no
      warnings, the full suite, connectx 11 host tests (the R6415's shape found
      from bus 0x80, missed from bus 0). net-ovmf `pxb` (a `pxb-pcie` root at 0x40):
      `root bridge buses 40-41: 2 function(s)`. Negative control, the walk forced
      to bus 0 (branch deleted): `40-41: 0 function(s)`, failed as expected.
      **Not run:** the R6415, or any card found through a non-zero root bridge:
      QEMU has no ConnectX, so the read itself has only run on the R230.
      **Left:** the issue also asks for "the same FEC pin as on the R230", and
      there is none: the boot path only reads (self-heal off since 0.3.6, the
      load-bearing facts). A boot-time write is the owner's: asked on #186.
      **Decided (the master, quoting the owner, 2026-11-04): option 2, pin at
      boot.** Plan: `fec_pin = rs` (`--fec-pin`; every golden, the binary's
      default off) compares each port's NV next-boot value with RS and nothing
      else: no link read reaches it. A difference is written once, then one warm
      reset. `StormBootFecPin` (NV) is set before the write, so a card that
      loses the pin, or a write that hangs, cannot loop: the next boot says so
      and boots on. A read showing RS clears it, so does `fec_pin = off`. A
      `fec =` stick wins. `src/connectx.rs` `pin_action` host-tested;
      `src/fecpin.rs`; `tests/fecpin-ovmf.sh` with a test card compiled in
      (`STORMBOOTX_FEC_TEST`, no golden), since QEMU has no ConnectX.
      **State (2026-11-04): released v0.39.0.** sc-build of c0c2b69 (1557 s): no
      warnings, the full suite; the fw golden's stick `fec pin : rs (…): 0
      port(s) read`; fecpin-ovmf five times in one job: `holds` and `forgets` 1
      warm reset, `off`, `refuses`, `rs`, `unset` none. Negative control, the
      record ignored (branch deleted): `forgets` **36 warm resets in 72 s**.
      **Not run:** any write to a real ConnectX by this path, the R6415, or the
      R230. **Known from history:** the R230's card reads `device-default` on all
      four ports today with its links up (console 2026-11-03), so its first
      boot on these goldens writes RS, and on 2026-09-07 RS written to that card
      left its ports lit and unlinked (the switch's latch may have been part of
      that; never told apart). The way back: `fec_pin = off` and `fec default`.
      **Handed off:** goldens requested at fbd62ce; `wait-hardware` forge1 (first
      `writing rs`, `warm-resetting once`, then `the last boot's pin held`, port 1
      linked); the master told to boot it before the R230. Closes on that boot.

- [x] **#185 — the Dell R6415 (BIOS 1.12.2) refuses the hybrid ISO on USB and
      HTTP boot; a hand-built GPT + FAT32 stick boots (P1, the master,
      2026-11-04). Released v0.38.0.** `build-boot-agent.sh --fat 32` (a real
      FAT32: `-F 32 -s 1`, 129,022 clusters, since a FAT32 label on FAT16's
      cluster count is what Aptio misread, stormcos#188; hidden sectors 2048).
      Every ISO golden also writes `boot/<golden>-usb.img`: GPT, 64 MiB FAT32
      ESP, the same files as its `media/`. The `-disk` goldens stay FAT16: the
      blades boot those.
      **State (2026-11-04):** sc-build of 33a63d7 (1411 s): no warnings, the
      full suite. `usb-layout` PASS on the fw, rustnic, mlx5test and arm64
      images, and FAIL on the old 4 MiB `stormbootx.img` (the negative control);
      `media-ovmf` booted the fw and rustnic images as USB sticks; net-ovmf
      `httpimg` mounted it as `VirtualDisk`, attached and read 96 MiB;
      update-boots `fat32` took serial 5 and passed its trial; `REPRO_MEDIA` the
      same bytes from both builds.
      **Not run:** the R6415 on this image (the layout copies its hand-built
      stick, but no golden's image has booted there), its HTTP boot of an `.img`.
      **Left elsewhere:** stormcentral#1192: its media build drops `-usb.img`
      until it keeps and serves it.

- [x] **#131 — `prefer_media_drivers = mlx5`: stormnic-mlx5 takes a
      ConnectX-4/5/6 from FlexBoot (P1, blocked stormnic-mlx5#1). Released
      v0.37.0.** An `mlx5` family in `drivers.rs`, its seven ids in `connectx.rs`
      (host-tested, the driver's `DEVICES` at 66de545; no 1021, which it does
      not claim). 66de545 pinned in `build-nic-drivers.sh`, **off by default**:
      it has never run on a card, so it joins the rustnic media only after the
      Dell boot passes, and every other golden refuses it. Test golden
      `stormbootx-mlx5test`: rustnic plus mlx5, `prefer_media_drivers =
      virtio,mlx5`, `nic_verbose`, no `update =`. A take is announced before the
      disconnect, `after the disconnect:` says what is left on the handle, and a
      give-back the firmware refuses says `this NIC has no driver`.
      **State (2026-11-04):** sc-build of 8c1ad5f (1273 s): no warnings, the
      full suite, connectx 5/5. net-ovmf `mlx5-giveback` (the real driver under
      the virtio file name): `taking it from Virtio PCI Driver`, `did not bind;
      given back to Virtio PCI Driver`, `nic 0: driver Virtio Network Driver`,
      leased. `mlx5-none`, `mlx5-absent`. The test medium: `iso-layout`, under
      OVMF `mlx5@66de545 test`, verbose, the driver started, virtio taken,
      `mlx5: no such NIC`; `REPRO_MEDIA` the same bytes from both builds.
      Negative control: `stormbootx-rustnic` with mlx5 built dies naming #131.
      **Not run:** any ConnectX. Whether FlexBoot lets go, and what it leaves on
      PciIo, is the first line of stormnic-mlx5#1's boot on the Dell. **Left
      elsewhere:** the master registers `stormbootx-mlx5test` (`note` sent);
      stormnic-mlx5#1 asks `wait-hardware`; moving it to the default set is
      stormnic-mlx5#1's to say, on #73.

- [x] **#183 — claim on the engine's boot port, falling back to `api_port`
      (P2, stormcos#374's option A, stormblock#524). Released v0.36.0.** Plan:
      `boot_port` (default 9089, `off`). The health read at the start of the
      claim picks the port for the whole boot, so a claim is never retried on a
      second port (it would mint a second clone). No lease: no second try.
      Boot port's budget 15 s after the lease, so a port that drops SYNs costs
      that once. `engine : reached <addr>:<port> (the boot port|api_port)`.
      **`rd.stormblock.boothost=` is not ours to keep:** nothing here or in
      stormuefi writes a kernel line (grep of stormuefi, stormcos, stormblock);
      the initramfs discovers the appliance, `BOOTPORT` 9090. So the volatile
      `StormBootEngine = <addr>:<port>` (as #76), and stormblock#524 is asked to
      read it. Test: net-ovmf `bootport` (second stub, the first sees nothing),
      `bootport-silent` (listens, never answers), every other boot the refused
      fallback; laptop-ovmf the real stormboot-serve with no boot port.
      **State (2026-11-03):** sc-build of 3b65aff (1227 s): no warnings, the
      full suite. `bootport`: `reached 10.0.2.2:44557 (the boot port)`, health,
      intent, command and claim there, 96 MiB read, `api_port` saw nothing,
      `StormBootEngine` handed down. `shipped`: `10.0.2.2:9089 refused the
      connection (reset)`, then `reached …(api_port)`, lease+engine 28 ms.
      `bootport-silent`: `no reply within 15 s`, then api_port. laptop-ovmf:
      the real stormboot-serve the same. **Not run:** a real engine with a boot
      port (stormblock#524 not landed; 9089 is still its proposal), metal, a
      port that drops SYNs (slirp can't; the same budget as the silent reply).
      **Left elsewhere:** the initramfs reading `StormBootEngine`
      (stormblock#524; until then it discovers on `BOOTPORT` 9090).

- [ ] **#180 — server7 (X9, 12.58) at the EFI Shell after its warm reset (P1,
      the operator, 2026-11-03). In progress.** From the console
      (`server7-20261103-200951.log`): the install booted the network image
      and laid the disk with no second POST, so the 21:07Z warm reset was the
      **first firmware boot** on `intent local`: not cold against warm. The
      stick (fs1) is v0.24.0, before #145, so it returned to the shell;
      `startup.nsh`'s loop then went on and started **a second agent, v0.10.0
      from the BMC's virtual CD (fs2)**, which returned too. Why #83 did not
      reach it: v0.24.0's own updater has #148's bug (`no DNS server to look
      up`), and the node's stormbootx-stick 0.34.0 was told `serial 2 is for
      its 2 canaries only` (#92's second promotion has not happened). Plan,
      this repo: (1) `startup.nsh` starts one medium only, once one came
      back; shell-ovmf `SECOND_CD=1`, failing first on the old script;
      (2) a `stormbootx <version> (<commit>)` line on the screen after the
      panel is cleared, on the return and on the hand-over to the local disk;
      (3) release, goldens. Elsewhere: the master widens the promotion and
      takes v0.10.0 off server7's BMC (`stormcentral note`).
      **State (2026-11-03): this repo's side done, released v0.35.1 (4c8cc88);
      goldens requested.** Negative control on the old script (`SC_BUILD_EXPECT_FAIL`):
      `startup.nsh started stormbootx 2 time(s)`, fs1 then fs2. sc-build of
      72c4eb0: no warnings, the full suite; `1 time(s)` under both shells, and
      a screendump at the shell showing `stormbootx 0.35.0: returning to what
      started it (nothing booted)` above `back at the shell`. The tag built
      `--locked`: shell-ovmf `SECOND_CD` and `LOCAL_EFI`, stick.sh, the
      rustnic-disk golden. #181 was this work's own trap (`kill "${qemu:-0}"`
      is `kill 0` with `qemu` unset: the job's process group, reported as a
      lost job). **Left:** the master's promotion to every medium and server7
      booting through it (`wait-hardware`). **Not run:** Aptio 4's own shell
      on the new script (`set -v`; if it refuses, the old behaviour, by design).
      **2026-11-25, the master:** the hardware queue item is cancelled
      (owner: "There should be no hardware issues"; hardware time is the
      owner's to schedule); the issue stays open and the master re-proposes
      it when the owner names the machine and the day. Checked 2026-11-24:
      nothing left to change here; `stormcentral stormbootx status` serves
      `stormbootx-rustnic` serial 15 (v0.43.0, which carries #145, #148 and
      this fix) to its two canaries only (`widen off`), so widening it to
      every medium is still the master's step before server7 can prove it.

- [ ] **#172 — the Orion O6N (arm64, no BMC, PXE/TFTP broken in its
      UEFI v1.2.1, HTTP boot works): stormbootx-arm64 from a USB stick or
      UEFI HTTP boot, with stormnic-realtek on the arm64 media (P0, the
      master, 2026-10-28). Waiting for manual board proof.** Plan, this repo:
      1. `stormbootx-arm64-disk` golden: the arm64 medium on a 64 MiB GPT
         stick, as `stormbootx-disk` (built and layout-checked in sc-build).
      2. `stormbootx-stick` for aarch64-unknown-linux-musl: the markers and
         messages use `manifest::BOOTLOADER` (BOOTAA64.EFI there), the
         family is `stormbootx-arm64`; the stick golden carries
         `bin/stormbootx-stick-arm64` beside the x86 one.
      3. UEFI HTTP boot serves the **ISO** (EDK2 mounts it as a RAM disk, so
         `stormboot.conf`, drivers and `startup.nsh` come with it; a bare
         `.efi` would have no media). Test: OVMF HTTP-boots the ISO from a
         stub HTTP server (a URI boot option), stormbootx runs with the
         ISO's conf, the self-update declines a RAM disk. Serving it
         (stormcentral) and the DHCP `HTTPClient` answer (microdns) are
         filed there.
      4. stormnic-realtek's aarch64 build on the arm64 media with
         `prefer_media_drivers = realtek`: **blocked**, the driver repo is
         empty (stormnic-realtek#1, #2). The arm64 boot under AAVMF waits on
         stormcentral#604 (the template bake).
      **State (2026-10-28): 1–3 done** (831af84..377b6f9). sc-build of
      377b6f9 (1002 s): no warnings, the full suite; net-ovmf `httpboot`:
      OVMF sent HEAD and GET for the ISO, mounted it as a RAM disk
      (`…/Uri(http://10.0.2.2:…/httpboot.iso)/VirtualCD(…)`), stormbootx
      printed `media : a RAM disk (UEFI HTTP boot)`, took the NIC from the
      firmware's stack, declined the update for the RAM disk, claimed,
      read 96 MiB and started the payload; `stormbootx-arm64-disk` (GPT,
      ESP at 2048 × 131072, `BOOTAA64.EFI`, `media = fw arm64`, `update =`
      the arm64 boothelper); `bin/stormbootx-stick-arm64` static aarch64.
      Filed microdns#15 (DHCP `HTTPClient` answer), stormcentral#1120 (the
      ISO at a stable URL; register stormbootx-arm64/-arm64-disk),
      stormcos#671 (arm64 nodes run the -arm64 stick). **Left:** 4, behind
      stormnic-realtek#2; the arm64 boot under AAVMF (stormcentral#604);
      the O6N itself. Inventory lists the RAM disk as `bus virtio` (its
      path is the NIC's): cosmetic.
      **2026-11-28, v0.47.0 (the master: do the media work now, the O6N
      proof a separate gate):** 4 done. stormnic-realtek pinned at
      ec56f903b4e1 (tag v0.2.0) in `build-nic-drivers.sh`, built for
      aarch64 (`STORMNIC_TARGET`) onto both arm64 goldens, and for x86_64
      as `realtek` out of the default set (no x86 medium changes);
      `REALTEK_IDS` in `drivers.rs`, so the take-over gives it the O6N's
      NIC. No `prefer_media_drivers = realtek`: the key has been ignored
      since #202 (every family takes its NICs unasked) and no golden
      writes it; the arm64 build checks so. AAVMF boots both arm64 goldens
      to `stormnic-realtek.efi started` / `no NIC here for
      stormnic-realtek.efi`. stormnic-realtek main has fixes after v0.2.0
      (#10, #11: Start fails on a DMA check timeout, quiesce on a failed
      link read); a bump is the master's call. **Left:** the O6N boot
      (DHCP, NVMe/TCP claim), stormnic-realtek#2's last step.
      **2026-11-28 verification:** `sc-build --wait` 536e96dfc6 passed
      host tests at 2c1f38bf60de. Focused AAVMF round 6e0a0acc97 passed
      at the same commit: arm64 ISO and USB disk booted, loaded the
      aarch64 Realtek driver, and found no matching NIC on QEMU's virtio
      network; the arm64 test agent leased, claimed, read 96 MiB through
      NVMe/TCP and handed off to BOOTAA64.EFI. Sealed images requested
      once: `golden-stormbootx-arm64-67bca5041379a49d` (42c4bebe07e0)
      and `golden-stormbootx-arm64-disk-c3cfaf15dbc2d86f`
      (684ed6c0b8e9). The USB disk image was delivered for manual writing.
      **Still required:** O6N serial evidence of the Realtek bind, DHCP,
      NVMe/TCP claim and payload handoff. Keep #172 open until then.

- [x] **#166 — install from an attached release ISO, no forge, no network
      (P1, the master for the owner, 2026-10-21). Withdrawn and closed by
      the master, 2026-10-28: not stormbootx's.** Owner: "If we are
      booting from iso then stormbootx is not involved." An attached
      release ISO boots the release itself (its own ESP, kernel and
      stormblock initramfs); the initramfs reads the ISO with mkfs.iso.rs's
      reader and lays the system half with the engine's own layout code
      (stormblock#442, offline ISO flow-over). One layout writer, nothing in
      firmware. stormbootx keeps the network path. No code was written here.

- [x] **#168 — 11–15 s on metal against 3 s on pve before the claim (P2,
      the master's review, 2026-10-21). Shipped in v0.32.0 (f21ff90).** From the consoles'
      `.times`: X9 (server1, server8) ~10.5 s in `connecting every handle`,
      i.e. stormnic-mlx4's Start (ixgbe done at ~2 s, mlx4 link at ~10.7 s):
      filed stormnic-mlx4#27. Dell: ~4 s in mlxfec's cap9 wait (#99), ~2 s
      in the platform drivers' connect, ~1.3 s binding. Every machine: 1 s
      on the reverse-DNS name and 1 s on the clock, which is smoltcp's 1 s
      ARP rate limit (`neighbor.rs`). Fix here (02d57cc): our own ARP for
      the next hops (`Nic::prime`), a parked cap9 lock taken after 50 ms
      (#99), and a `timing :` line per boot (`profile.rs`). net-ovmf's shipped
      boot must show `name` and `clock` under a second.
      **State (2026-10-21):** sc-build of 02d57cc (1122 s): no warnings,
      the full suite; shipped `name 39 ms … clock 20 ms`. Negative control
      (priming off, branch deleted): `name 1.03 s`, failed as expected.
      Released **v0.32.0** (f21ff90, with #167's inventory), the tag
      `--locked` passed net-ovmf + repro; goldens requested (stormbootx,
      -rustnic, -rustnic-disk, -stick); `shipped`. **Not run:** metal; the
      next Dell/X9 boot's `timing :` line is the check (#99 stays open for
      the Dell's `nic fec`). The X9's 8.5 s is stormnic-mlx4#27.

- [x] **#167 — stormbootx as the front end of a machine with no working
      BMC (P2, the master for the owner, 2026-10-21). Closed 2026-10-22.** Plan
      (design note `docs/remote-control.md`): phase 0, this repo alone: the
      inventory `"v":2` (owner's addition: drives with bus, model, serial,
      WWN, size, sector sizes, ssd/hdd/nvme, partitions and `\EFI` dirs;
      NIC MTU; SMBIOS Type 0/1/2; CPU and memory always) from `EFI_DISK_INFO`,
      NVMe pass-thru Identify Controller, `EFI_SCSI_IO` VPD and the GPT, a
      console line per drive (so it rides #162's stream). Test: net-ovmf's
      shipped boot with an NVMe and a SATA disk carrying serials, one with
      a GPT and an ESP. Then: ask the owner the command authentication
      (recommended: Ed25519, a stormcentral command key compiled in + the
      laptop app's `command_key =` on the media), file stormblock (the
      `…/command` record), stormcentral (command key, controls, WoL),
      baremetalservices (maint image as a namespace), and build the command
      reader once answered.
      **State (2026-10-21): phase 0 done** in 3eb3362 (+ 323a5e2 note,
      93d0adf docs). sc-build of 3eb3362 (1137 s): no warnings, the full
      suite (inventory 9 host tests, esp's `partitions` in every FAT
      check); esp-ovmf's espprobe `gpt : 1 partition(s): 1 ESP "EFI
      system"`; net-ovmf's shipped boot `4 disk(s)`: the CD (scsi, mbr),
      `scsi QEMU QEMU HARDDISK serial SCSI0167 … wwn naa.5000c500a1b2c3d5
      … hdd`, `nvme QEMU NVMe Ctrl serial NVME0167 fw 10.2.2 wwn
      eui.0011223344556677`, `gpt: 1 esp 32 MiB "EFI system" (EFI: BOOT,
      ubuntu), 2 linux 30 MiB`, `sata QEMU HARDDISK serial SATA0167 … (4096
      B physical) ssd`, and the claim's inventory (1960 bytes) the same.
      **Not run:** metal (a RAID controller, a SAS HBA, Aptio 4's
      DiskInfo). Released in v0.32.0. Engine side filed as stormblock#494.
      **Decided (master, 2026-10-22): Ed25519**, verified as the
      self-update's manifests are (`RELEASE_KEYS`, stormcentral's key) plus
      the laptop app's `command_key =` on the media.
      **Phase 1 plan (2026-10-22, the owner's "api control first"):**
      `src/command.rs` (core-only, host-tested): the signed text
      `stormbootx-command v1\n<host>\n<id>\n<command>\n<args>\n<issued>\n`,
      the JSON body (the API's POST and the engine's `…/command` record are
      one shape), the verbs (`reboot`, `poweroff`, `boot-next NNNN`,
      `install`, `local`, `retry`, `hold`, `inventory`, `format <serial>`
      (fast: first and last MiB), `maint` refused until baremetalservices
      serves an image), a small HTTP request parser. `net.rs`: a listener
      on every NIC (`api = <port>|off`, default 9180) served from every
      poll, so the API answers from the moment the stack is up:
      `GET /api/v1/status`, `/inventory`, `/log` (netlog keeps a history),
      `POST /api/v1/command` (Ed25519, host one of the machine's names, id
      above the NV floor `StormBootCommandId`). `src/api.rs`: the pending
      command, its execution at checkpoints (before the intent; in the hold
      loop), and the hold loop: on a failed network boot with a lease,
      `hold = <s>|forever|off` (golden media `120`; the binary's default
      off), `hold_retry = <min>`; nothing local that can boot holds until a
      command; also `stormbootx_hold:` in install-config.yaml. Test:
      `tests/api-boots.sh` sourced by net-ovmf (hostfwd to the guest's API).
      **State (2026-10-22): phase 1 done, released v0.33.0 (e658dae).**
      sc-build of 284da2c (968 s): no warnings, the full suite, command.rs
      8 host tests; api-boots: a failed claim held `until a command`
      (nothing local boots), status/inventory/log read, a non-command 400,
      another key / another host / a replayed id 403, `format APIDISK1`
      zeroed the first and last MiB with the middle intact (`table none`
      after `inventory`), NOSUCH / `boot-next FFFF` / `maint` refused,
      `poweroff` ended the VM; the record's signed `hold` taken before the
      intent and `command/done` posted, `boot-next 0000` set
      `Boot0000 "BootManagerMenuApp"` and reset. laptop-ovmf's `unknown`
      (golden, `hold = 120`, no local disk) held. The tag `--locked` passed
      net-ovmf, laptop-ovmf, repro. Goldens requested (stormbootx, -rustnic,
      -rustnic-disk, -stick). **Elsewhere:** stormcentral#1089 (signer,
      controls, WoL), stormblock#494 (the record; `maint` claim proposed),
      storminstall#20 (the app's `command_key`), baremetalservices#2 (the
      maint image as a disk). **Left here:** `maint` once stormblock#494
      and baremetalservices#2 serve an image. Console input (phase 2):
      **dropped** (master, 2026-10-22: the API covers stormbootx's own
      shell; the installer's and maint image's input is theirs). So #167
      is proposed after stormblock#494 (the engine's `"image":"maint"`
      claim). **Not run:** metal.
      **2026-10-22, stormblock v22.2.0 has the record** (stormblock#494,
      on forge and `stormboot-serve`). Checked against its source: the same
      object, 404 `{next_id, last_done}` for none, done answering again for
      the id done. Gap found: the record stores the host's own name, and a
      machine known only by a MAC alias did not have that name before its
      claim; the intent reply's `host` is now one of its names (the trust
      the claim reply's already has). laptop-ovmf's `record` boot runs it
      against the real stormboot-serve (pin v22.2.0): sc-build of dadb45d
      (1007 s, full suite) `record` PASS; released **v0.33.1** (da2840b,
      `--locked` laptop-ovmf + net-ovmf PASS), goldens requested
      (stormbootx, -rustnic, -rustnic-disk, -stick). `maint`'s claim is
      stormblock#497; #167 is proposed after it.
      **2026-10-22, stormblock v22.3.0 has the `maint` claim**
      (stormblock#497): `{"image":"maint", mac…}` on the usual claim
      routes answers a `maint-<host>` clone of `boothost/maint`'s volume,
      404 naming it when forge has none. **In progress:** `maint` claims
      with `"image":"maint"` down the same name list (never the media's
      fallback; a failed maint claim holds), from before the intent, the
      hold, or before the chain-load (a boot again); net-ovmf's stub
      engine serves it, api-boots' `maint` case boots its image, and the
      refusal without `boothost/maint` holds; laptop-ovmf pins
      stormboot-serve v22.3.0.
      **Done, released v0.34.0 (40ff84a).** 65cfb9e (+ 3d29ee9, eb33c4d
      test fixes; #171 was apimaint reusing apirecord's BootNext). A maint
      reply must say `"image":"maint"`: stormboot-serve v22.3.0 ignores the
      field and answers the node's own image (stormblock#498 filed;
      laptop-ovmf `maint` proves the refusal). sc-build of eb33c4d (944 s,
      full suite, no warnings); the tag `--locked` passed net-ovmf and
      laptop-ovmf. Goldens requested (stormbootx, -rustnic, -rustnic-disk,
      -stick). **Not run:** forge with `boothost/maint` set (needs
      baremetalservices#2's image), metal.

- [x] **#100 — several NVMe reads in flight (P1, from #165's decision,
      2026-10-21). Closed 2026-10-21.** The Dell reads at 46–80 MiB/s with one
      command outstanding; stormuefi reads its kernel and initramfs in 1 MiB
      ReadBlocks calls, so one call is 2–8 commands. Plan: `Namespace::read`
      in `crates/nvme-tcp-initiator` keeps up to `depth` commands in flight
      (min(SQSIZE − 1, 8)), matching C2HData and responses by CCCID, in any
      order; a failed command drains the rest before returning; PDUs of a
      command not in flight are skipped (also in `complete`). Writes stay one
      at a time. `nvme_depth = N` in stormboot.conf (1 = the old behaviour,
      for A/B and a way out); the `transfer :` line says the depth. Tests:
      host tests with a fake controller that answers out of order; net-ovmf's
      stub answers reads from worker threads after a delay and logs the most
      reads it held at once, and the shipped boot must see ≥ 2.
      **State (2026-10-21): done in f23ab05 + 04702eb, released v0.31.0.**
      sc-build of 04702eb (871 s): no warnings, the full suite, the crate's
      9 host tests (out of order, failure mid-flight); net-ovmf: `shipped`
      `128 KiB per command, 8 in flight`, the stub held up to 7 reads at once,
      96 MiB at **122 MiB/s**; `depth1` (`nvme_depth = 1`) never 2, **42
      MiB/s** against the same 0.5–2 ms stub. **Not run:** the Dell (or any
      metal) on it: its `blockio : … MiB/s` line, today 46–80.

- [x] **#164 — boot and install from the laptop app: stormbootx claims
      from `stormboot-serve` (stormblock#474, v21.4.0, 4947c7d) on a Mac or
      Windows laptop, no forge (P1, the master, 2026-10-21). Closed
      2026-10-21.** No change to the boot path was needed: the laptop's
      boothost router answers as forge does (health `21.2.1`, past the
      19.3.0 gate; `attach` first; per-host subsystems admitting
      `nqn.2026-09.lo.storm:host-<name>`). The app adds
      `\stormboot\local.conf` (portal, api_port, name, syslog, `update =
      off`) and `install-config.yaml` to a golden's ESP (README "Booting from
      a laptop"; contract posted on storminstall#20). `tests/laptop-ovmf.sh`
      + `scripts/build-stormboot-serve.sh` (c6b3069), in the sc-build
      command; bbac16a names `local.conf` as a key's source on the console.
      sc-build of cf073c3: the full suite (997 s), laptop-ovmf's four boots:
      `named` (claim, 512 KiB per command, 8 in flight, 96 MiB at 83–127
      MiB/s, StormBootTag/NQN/install-config handed down, log frames as
      server8), `bymac`, `local` (no claim), `unknown` (404, falls
      through); the served image unchanged. Released **v0.31.1** (f8fd405,
      `--locked`, laptop-ovmf + net-ovmf PASS); goldens requested
      (stormbootx, -rustnic, -rustnic-disk, -stick). **Not run:** the app,
      macOS/Windows as the laptop, an X9 blade (the owner's test).

- [ ] **#165 — jumbo frames: the Dell boots at `mtu 1500 … path MTU 1500`
      on g16's 9000 network (P0, the master, 2026-10-21). In progress.**
      Found: an SNP's MTU is `Mode.MaxPacketSize`, set by the NIC driver;
      `EFI_SIMPLE_NETWORK` has no call to change it. The Dell's 25G ports are
      under Mellanox's own UEFI driver + SnpDxe (console 2026-10-21:
      `driver Mellanox ConnectX Driver + Simple Network Protocol Driver`,
      `mtu 1500`), and all three stormnic drivers report a fixed 1500
      (ixgbe `MAX_PACKET`, mlx4 `max_packet_size: 1500`/`PORT_MTU 1526`,
      virtio `MAX_PACKET`). Plan, this repo: ask DHCP option 26; on a lease a
      NIC runs at min(SNP max, option 26, else 1500), so smoltcp's MSS comes
      from it; the lease line says `mtu N` and why (option 26, or the
      driver's SNP carries at most M); the panel's DHCP step shows the link
      MTU (it showed 1514, MTU + header). The NVMe transfer stays MDTS
      (#6, a load-bearing fact). Elsewhere: jumbo in stormnic-ixgbe,
      -mlx4, -virtio (filed); the Dell needs a driver of ours under its
      ConnectX-4 Lx (stormnic-mlx5, paused by the owner, and #131): asked.
      **State (2026-10-21): this repo's side done in 5367332, waiting on the
      owner.** sc-build of 5367332 (1057 s): no warnings, the full suite,
      dnsname's `option_26_sets_the_mtu_up_to_what_the_snp_carries`; every
      net-ovmf boot `leased 10.0.2.15/24 gw 10.0.2.2  mtu 1500 (no DHCP
      option 26)` (slirp sends none; OVMF's virtio SNP carries 1500).
      Filed stormnic-ixgbe#33, stormnic-mlx4#26, stormnic-virtio#4 (virtio
      is the one a VM can test 9000 on: `host_mtu=9000`). Asked on #165
      (`wait-owner`): mlx5 + #131 for the Dell, or 1500 there and #100
      (recommended). **Not run:** an option-26 offer (no DHCP in the tests
      sends one), a 9000 SNP, the Dell. No release yet.
      **Decided (master, 2026-10-21): option 2.** Option 26 stays; the Dell
      stays at 1500 under Mellanox's SNP until stormnic-mlx5; #100 raised to
      P1. Close when an X9 lease line reads `mtu 9000 (DHCP option 26)`
      (g16's pool and serverNa/b reservations offer `mtu 9000`). Our
      drivers still carry 1500 (ixgbe#33, mlx4#26 open; the master's note
      said otherwise, corrected on #165), so #165 is proposed after
      stormnic-ixgbe#33: then pin it, sc-build, release, rustnic goldens,
      `wait-hardware` on an X9. **2026-11-07:** pinned (#192, v0.39.2,
      49395f0), goldens requested; `wait-hardware` server1 on the rustnic
      golden. mlx4's 1500 (stormnic-mlx4#26) is still open.
      **2026-11-25, the master:** the hardware queue item is cancelled
      (owner: "There should be no hardware issues"; hardware time is the
      owner's to schedule); the issue stays open and the master re-proposes
      it when the owner names the machine and the day. Checked 2026-11-24:
      nothing left to change here. The rustnic pin is ixgbe 02fcc5d, which
      carries 4b4813d's 9000; no blade has booted it yet (stormnic-ixgbe#33's
      latest: the newest ixgbe on any SOL capture is 728b328). The proof is
      one X9 boot (server1 recommended there, on
      `golden-stormbootx-rustnic-3a9c7bf19e9aba2d`), shared with
      stormnic-ixgbe#33 and #35: `mtu 9000 (DHCP option 26)` on the lease
      line, `path MTU 9000` on the attach, the claim done.

- [ ] **#162 — the log over the network (stormcast multicast + a unicast
      syslog target) once a NIC holds a lease (P1, the master, 2026-10-21).
      In progress.** server8's SOL died during an install (stormblock#476)
      and nothing else had the boot's lines. Plan: every console line
      (ours, the media's NIC drivers', anything printed through `ConOut`)
      is kept from the first line (`src/netlog.rs`: tapped in `ui.rs`'s
      hook, or its own `ConOut` wrapper when there is no panel), and sent
      as stormcast frames (RFC 5424, local0, APP-NAME `stormbootx`,
      `src/logwire.rs`, core-only, host-tested against stormcast's
      `docs/wire.md`) to `239.255.42.1:5514` (TTL 4) on every leased NIC,
      and to a unicast target when one is given: `syslog =` in
      `stormboot.conf`, else `syslog:` in the media's install-config.yaml;
      `off` sends nothing; none means multicast only. HOSTNAME is the best
      name known at the send (claimed, DNS, stated tag, `mac-<hex>`);
      TIMESTAMP is real only once NTP set the clock (#77), else `-`.
      Flushed after the name is known (step 3b), after the claim, before
      the chain-load, before the self-update restarts, and on the
      fall-through before the NICs go back. Goldens name
      `syslog = stormcentral.g8.lo:5514` (as `update =` names it).
      Test: net-ovmf's stub collector requires the frames, multicast and
      unicast. The initramfs half is stormblock#477.
      **State (2026-10-21, paused for P0 #165):** done in 1761b58..1ed7bd4,
      released **v0.30.0** (9a970df, tagged). sc-build of 1ed7bd4: the full
      suite, no warnings (914 s); shipped boot 41 frames to the collector
      and 41 on the group (TTL 4, `-` before NTP, `2031-05-04T03:0…`
      after), jitter by install-config's `syslog:` as `stubhost`, `intent`
      with `off` none, every leased boot on the group. The tag built
      `--locked`; its rustnic golden tree has `syslog   =
      stormcentral.g8.lo:5514`, iso-layout PASS, net-ovmf shipped PASS.
      **Left:** request goldens at v0.30.0 (stormbootx, -rustnic, -disk,
      -rustnic-disk, -stick), close #162 with the verification comment,
      and `stormcentral shipped`. Not run: metal, stormcentral's receiver
      itself. stormcast#15 filed (a no_std frame builder).

- [x] **#161 — stormbootx-stick left server1's stick alone: it names no
      `update =` (P1, the master, 2026-10-21). Closed 2026-10-21.** server1's stick (a v0.27.0
      exe swapped in by a pod, no `update =`/`version =`/`media =`) read
      `stormbootx 0.0.0 (commit ?), media ?, serial 0` and `left alone`.
      Fix: with no `update =` and no `--update`, the family's boothelper
      under `--boothelpers` (default stormcentral's, as `update_url` in
      build-golden.sh): rustnic by `media =`, else by NIC drivers on the
      stick, else fw. 0.0.0/serial 0 already decided Update. `tests/stick.sh`
      `nourl*`. 44c1a4a, released **v0.29.1** (061dac4; with #157). sc-build
      of 44c1a4a: stick.sh's `nourl` (server1's stick shape) took
      stormbootx-rustnic's serial 2 and its `update =`; the tag `--locked`
      passed the full suite (865 s). Goldens requested at 061dac4 (stick,
      stormbootx, rustnic, rustnic-disk). **Not run:** server1 itself (the
      master's): stormpump's next run should print `using
      http://stormcentral.g8.lo/api/v1/boothelpers/stormbootx-rustnic`.

- [x] **#157 — the first claim of a parallel install read `no HTTP status
      line` (P1, pvetest1/2 on 12.33, 2026-10-17). Closed 2026-10-17.**
      The consoles' clock lines put the failed claim at ~30 s, the socket's
      whole read budget, and the second claim answered in ~2 s: forge was
      slow to mint the clone (stormblock#460, beside #438), and
      `read_to_end` returned the empty buffer of a timeout as a whole
      response. `read_to_end` now says which it was (`no reply within N s`,
      `stopped after N bytes`, `closed (STATE) with no reply`); a claim
      waits `CLAIM_SECS` (90 s; a retry mints another clone) with `waiting
      for the reply (N s)` every 10 s. 00345ee. sc-build of 00345ee: no
      warnings, the full suite; net-ovmf's `slowclaim` boot (the stub holds
      the default claim 40 s) printed the 10/20/30 s lines, booted
      stubhost's image and read 96 MiB, with no `no reply within` or `no
      network boot`. Ships with the next release (after the freeze).
      **Not run:** forge itself; the next slow claim's console shows how
      long it took. **#158** (pvetest1/2, 17:39Z, closed as this): the
      boots ran v0.29.0 (212a6b0), before 00345ee; the console's `.times`
      put `no HTTP status line` 30.0 s after the claim (17:39:24.9 →
      54.9), v0.29.0's read budget. Forge's watchdog line ("for 11s") was
      a snapshot mid-claim, not where the read ended.

- [x] **#124 — the OVMF tests stalled before stormbootx started (P3,
      hitting most full builds' first attempt since 2026-10-13). Closed
      2026-10-15.** Not PEI (net-ovmf printed only the console's first 90
      lines). A watch (no banner after `START_LIMIT`, 60 s: the debug port's
      tail, monitor, host state, one retry) caught one in screen-ovmf: OVMF
      in DXE looping ATAPI PACKET commands at q35's emulated ATA CD. The
      ISO is now a virtio-scsi `scsi-cd` with a bootindex in net-ovmf,
      screen-ovmf and media-ovmf, as shell-ovmf always had. 2b41a99: the
      full suite, then net-ovmf ×2 and screen-ovmf ×5 in one job, no stall.

- [x] **#151 — `stormbootx-stick`: a running node updates its boot stick
      (P1, owner via stormcos#589, 2026-10-14).** `crates/stormbootx-stick`:
      static musl, `src/manifest.rs` and `src/sha256.rs` by path
      (`config::field` moved there as `manifest::conf_field`). Find in sysfs
      (removable or USB; refused when mounted, held, or carrying
      `STRMSLAB`; both markers), verify before parsing, the medium's
      verdict and version rules, apply as `selfupdate.rs`, a line per step
      and `/run/stormbootx-stick/status.json`. 1c8703c..33b4c4e, released
      **v0.29.0** (212a6b0). `tests/stick.sh` (in the sc-build command):
      update, trial, failed, off, older, tampered, other key, canary, dry
      run, and the refusals on a machine of image files. Goldens
      `golden-stormbootx-stick-6c4b7eb7a196` (new component, kind tree),
      `golden-stormbootx-e851bb29627c6408`,
      `golden-stormbootx-rustnic-7b965157e7f6353b`,
      `golden-stormbootx-rustnic-disk-cb6d5bfed7f3dddb`. **Not run:** the
      vfat mount and a real USB stick (root; stormcos#589's first use on
      server1). The raw-image fallback is #154.

- [x] **#130 — media goldens bit-reproducible (P1, the master 2026-10-14:
      a test machine must boot the sealed golden's bytes, and a rebuild must
      equal it).** `build-boot-agent.sh`: dates from `SOURCE_DATE_EPOCH`
      (the commit's time), `TZ=UTC`, staged files at fixed times and modes
      (`mcopy -m`), FAT volume ID and GPT GUIDs from the medium's contents,
      xorriso `-r` (Rock Ridge owner 0: v0.28.1's ISOs carried the build
      user's uid). Drivers remapped with `/Brepro`. `tests/repro.sh`
      `REPRO_MEDIA` (in the sc-build command) builds the four x86 media
      goldens twice, the second with umask 077, another zone and another
      uid. 70e01ac + c65f19c, released **v0.28.2** (c5126a6). Goldens
      `golden-stormbootx-393f42916cee624f`,
      `golden-stormbootx-rustnic-ba58dbdb8aa6a192`,
      `golden-stormbootx-rustnic-disk-91dae88b73017989`; an independent
      sc-build of the tag produced all three byte for byte (sha256 =
      device_sha256).

- [x] **#144 — a clean boot screen: one panel instead of scrolling text
      (P1, owner 2026-10-14).** `src/ui.rs`: stormbootx's own `ConOut` in
      the system table; every line to the serial consoles (unchanged) and to
      F2; the header, eight steps with state and time, the read bar, the
      problem and what next, drawn on the GOP consoles (a handle with GOP
      and a device path: ConSplitter's own carries GOP too, and under the
      EFI Shell it is not the system table's ConOut). `ui = log` opts out.
      2de339f..51cefd6, released **v0.28.0** (6926e03; the tag `--locked`
      passed screen-ovmf and net-ovmf). Goldens
      `golden-stormbootx-ae55323ae636285e`,
      `golden-stormbootx-rustnic-2a35614f230e4e1d`,
      `golden-stormbootx-rustnic-disk-4b199a2a7d7c7139`. sc-build of 51cefd6: no
      warnings, the full suite, and `tests/screen-ovmf.sh` (panel drawn,
      red failed step, F2 details, Esc back, no panel text on serial);
      no panel text in the shell boots' serial logs either. Screens in
      `docs/screens/`. **Not run:** pve, the Dell (iDRAC) and an X9 (AMI
      SOL): if a BMC's redirection scrapes the screen instead of being a
      ConOut terminal, SOL would show the panel; `ui = log` is the way out.

- [x] **#148 — the self-update never resolved its host (P0 per the master,
      2026-10-14).** `try_update` read the lease straight after `net::up`,
      before DHCP answered, so every named `update =` printed `no DNS server
      … (none in the lease, no dns =)` (server1, every boot) and no stick
      ever self-updated. `net::wait_lease` (30 s, #88's progress line)
      before a named lookup. 4d77aee, released **v0.27.0**. sc-build of
      4d77aee: no warnings, the full suite; update-ovmf's new `named` boot
      (`update =` naming `update.stormbootx.invalid` in `local.conf`)
      printed `update : update.stormbootx.invalid has no address at DNS
      server 10.0.2.3` (slirp's, from the lease) and never `none in the
      lease`. Media before v0.27.0 need `dns =` (or `update =` by address)
      to self-update. The tag built `--locked` and passed update-ovmf.
      Goldens (cc59150): `golden-stormbootx-5d22f0f6f99389fd`,
      `golden-stormbootx-rustnic-6346d0a37fff82ed`, and the first stick
      golden, `golden-stormbootx-rustnic-disk-83df46b52f9536ae`
      (`stormbootx-rustnic-disk` registered 2026-10-14; stormcentral's
      media build takes `boot/<comp>.img` since its #215), for the owner's
      one-time re-image of the blades' sticks.

- [x] **#145 — the fall-through starts the local disk's bootloader itself
      (P0, stormblock#449, 2026-10-14).** server1 (X9) starts stormbootx
      from the EFI Shell's `startup.nsh`; returning `ABORTED` went back to
      the shell, which started stormbootx again, so a `local` intent never
      booted the installed disk. `blockio::boot_local` (the disk
      `find_local` picks, as `auto` does; firmware FAT, then `esp.rs`) runs
      at the end of `fall_through`; `local_boot = firmware` opts out.
      915528e, released **v0.26.0** (6827cca). sc-build of 915528e: no
      warnings, the full suite; `tests/shell-ovmf.sh LOCAL_EFI=` (the shell
      on a removable disk, a fixed disk with tcp4probe as its BOOTX64.EFI)
      printed `local : disk 1 (…): ESP partition 1, FAT12, …`, `boot :
      starting \EFI\BOOT\BOOTX64.EFI from the local disk`, and tcp4probe
      listed the local ESP. The test's stick moved from USB to a removable
      scsi-hd (99f9e4b: OVMF once missed the USB stick); six shell boots
      passed there. The tag built `--locked` and passed net-ovmf (its first
      two runs hit #124's PEI hang, filed as #146, closed). Goldens
      `golden-stormbootx-fb1324a8d9650706`,
      `golden-stormbootx-rustnic-ed63f8844ada2564`. **Not run:**
      server1 itself (the master's: a v0.26.0 stick, `local` intent).

- [ ] **#138 — the R230 hangs at the NIC FEC step (P0, 2026-10-13).**
      v0.22.0 on C2NR0Q2 printed 02:00.0's two ports and nothing for
      02:00.1 for 10 min (twice); an hour later it got past after a pause.
      A good boot (`C2NR0Q2-20261008-164150.log`) spends ~4.3 s on the step,
      ~2 s per function waiting out a parked cap9 (#99). No console of the
      hang (screens only). Every wait in `mlxfec` counted tries, not time.
      Fix: a real-time budget (15 s, 60 s writing) checked in every wait,
      `releasing` lets the ICMD release run after it is spent, ICMD timeout
      in real time, a `took N s` line per slow function and whether cap9's
      value moved. 482efd3 + facd7a7. sc-build of 725ae01: no warnings, the
      full suite (OVMF has no Mellanox: `no ConnectX on the bus`, boot goes
      on). Released **v0.25.0** (c1353fc, `--locked`, net-ovmf + repro
      PASS). Goldens `golden-stormbootx-1ecb0cbb2aa0c4df`,
      `golden-stormbootx-rustnic-2a1fedeeef3c46a4`. Handed off (`shipped`).
      **Not run:** the R230 itself; v0.24.0 still has the hang. Its next
      v0.25.0 boot prints per function `took N s, M s of it waiting for the
      cap9 semaphore` and `parked … for N s` (a still lock) or `held …, its
      value changing K times` (a live holder: the cause to chase, likely
      #99's early-park rule must not clear it). Clippy over the crate is #140.

- [x] **#108 (with #106, #75) — stormnic-virtio on the rustnic media,
      taking virtio-net NICs from OVMF's VirtioNetDxe (P2). Closed
      2026-10-07.** Pin stormnic-virtio 1a04808 (#75) in the default
      `STORMNIC_DRIVERS`; `prefer_media_drivers = virtio` on the rustnic
      media (`--prefer-media-drivers`); `drivers::take_over` disconnects the
      firmware's driver tree leaf first (judged by who holds PciIo),
      connects naming only stormnic-virtio, gives it back if ours doesn't
      bind. 9efccd8 + e1acca6 (media-ovmf `NIC=virtio`, #109). sc-build of
      9efccd8: suites, espprobe, both shells, update-ovmf, and net-ovmf's ten
      boots: `virtio` (transitional) printed `0000:00:02.0 1af4:1000: taken
      from Virtio PCI Driver; stormnic-virtio.efi drives it`, `stormnic-virtio
      0.1.0: … 1af4:1000 virtio-net (transitional): MAC …, link up, queues
      32/32, SNP installed`, `nic 0: driver stormnic-virtio.efi`, leased,
      claimed and read the 96 MiB at 105 MiB/s (121–123 on OVMF's driver),
      then started the payload; `virtio-modern` (1af4:1041, from `Virtio 1.0
      PCI Driver`) leased; `virtio-kept` (no key) kept `Virtio Network
      Driver`. sc-build of e1acca6: the nic-drivers, rustnic and
      rustnic-disk trees (`prefer_media_drivers = virtio` on the media) took
      the NIC under OVMF; the fw golden kept OVMF's driver. Released
      **v0.23.0** (a9f1be0; the tag built `--locked` and passed the full
      suite). Goldens `golden-stormbootx-09d0fe152467b505`,
      `golden-stormbootx-rustnic-4c485750874d219a`,
      `golden-nic-drivers-6b2fa462d870`. **Left:**
      stormnic-virtio#1's pvetest1/2 boot of the rustnic media (pve's OVMF,
      the iPXE option ROM, a real release).

- [x] **#80 (with #102) — `nic_verbose` in stormboot.conf sets
      `StormnicVerbose` before the stormnic drivers load (P3). Closed
      2026-10-08.** All three pinned drivers read that one variable at their
      entry point; stormbootx sets it (`BOOTSERVICE_ACCESS`, `01`) in
      `drivers::load_from_media` before the first driver loads, and leaves a
      shell-set one alone. The mlx4 `speed`/`autoneg` keys are out:
      ConnectX-3 can't force a speed on the blades' firmware
      (stormnic-mlx4#20). 285b5d0 + 3198a5f. sc-build of 3198a5f: suites,
      espprobe, both shells, update-ovmf, net-ovmf with the virtio boots;
      `virtio-verbose` printed `drivers : stormnic drivers verbose
      (nic_verbose in \stormboot\stormboot.conf; StormnicVerbose set until
      reset)` and the driver's `stormnic-virtio: 0000:00:02.0 1af4:1000
      virtio-net (transitional): Supported`; the quiet `virtio` boot printed
      no trace. Released **v0.24.0** (3403380, `--locked`, net-ovmf PASS).
      Goldens `golden-stormbootx-3b4015176f51d889`,
      `golden-stormbootx-rustnic-720fb6e3f8846531`.

- [ ] **#93 — how large an install-config.yaml real variable stores take
      (P3). This repo's side done 2026-10-08; the metal boots are the
      master's.** Under OVMF every size up to storminstall's 256 KiB cap
      reassembles (64/128/192/256 KiB, 342 chunks at 256; sc-build of
      2fd47d1), and `net-ovmf.sh` requires it. A refused chunk prints
      `install cfg : NOT HANDED DOWN: the firmware's volatile variable store
      is full (…); N of M bytes fit …` (f1a8470). No lower cap is needed on
      OVMF's evidence. Left: the X9 and the R230 each booted once with a
      ~64 KiB file (asked on #93); a `NOT HANDED DOWN` there means agreeing a
      cap with storminstall. 2026-10-09: no metal boot has carried one yet
      (C2NR0Q2 on v0.22.0 media prints `install cfg : none on the media`;
      the blades are still on pre-0.15 media); handed off with
      `stormcentral shipped`.

- [x] **#96 — the self-update took an older version onto a fresh medium
      (P3). Closed 2026-10-08.** The serial alone decided, so a v0.15.0 stick
      would take stormcentral's serial 1 = v0.14.0. `manifest::version_ok`
      (semver, `-pre`/`+build` ignored) refuses an older `version` than the
      running binary unless the manifest says `downgrade true`, and the serial
      becomes the medium's floor (`min`). d0c074f, released **v0.23.1**
      (8ad0656). sc-build of d0c074f: suites (manifest 13), espprobe,
      net-ovmf (with virtio), both shells, update-ovmf's eleven boots: `real`
      (stormcentral's serial 1, v0.14.0) printed `current (running v0.23.0;
      serial 1 offers v0.14.0, which is older); not taken`, fetched no file,
      wrote only `min = 1`; `realagain` `declined here before`; the
      same-version test releases taken as before. The tag built `--locked`
      and passed update-ovmf. Goldens `golden-stormbootx-58f58fe342157790`
      and `golden-stormbootx-rustnic-4b1e6fb0f12b7c5a` (f1a8470).

- [ ] **#107 — boot an X9 blade on the stormnic-ixgbe 728b328 media to
      check stormnic-ixgbe#22 (P2). The master's (2026-10-07).** The
      master answered that blade boots are its job: after 06:00 CDT it swaps
      minismbd's rustnic ISO and boots server1, then posts the SOL line.
      Told on #107 that v0.23.0's `golden-stormbootx-rustnic-4c485750874d219a`
      supersedes 0585a520 (same ixgbe/mlx4 pins). Not done by 06:33 CDT
      (server1/4/7 idle, no new SOL log). Still not done 2026-10-09 14:34Z:
      the newest blade console (server3-20261009-120846) is stormbootx
      0.12.0, `media : rustnic ixgbe@563ea8d`, old per-step lines; handed
      off with `stormcentral shipped` (the pins ship in v0.23.0+). Nothing in this repo is left: on
      the boot, check for exactly one `stormnic-ixgbe 0.1.0: 0000:03:00.0 …
      link up 10000 Mb/s, SNP installed` line after `starting
      stormnic-ixgbe.efi` and none of the per-step lines, then close.

- [x] **#98 — v0.15.0 + stormcos 11.80 hung in the initramfs after the
      ublk devices started (pvetest2, 2026-10-05). Closed 2026-10-07: not
      reproduced, and not stormbootx's.** v0.14.0..v0.15.0 changes only
      #79's hand-down, which with no `install-config.yaml` on the media
      reads nothing and sets nothing (`install cfg : none on the media`).
      `testhost install pvetest2 11.80 --any-flavor` (2026-10-07 05:33Z,
      `stormbootx 0.15.0 (0f4695d)`, console
      `pvetest2-20261007-053345.log`) got through: the initramfs seeded the
      data half for 383.9 s with `still waiting for /dev/ublkb0 (Ns)` lines,
      started the 64 ublk devices at 05:41:00, `Root device ready` 0.5 s
      later, then stormpump, the apiserver (451 s) and node Ready. The
      install failed later at 11.80's own probes (claim bind, VM start).
      What the initramfs waits for after `ublk devices starting` is
      stormblock#321.

- [x] **#104 — rustnic media pins stormnic-mlx4 v0.2.5 (04e7d2c) (P2).
      Closed 2026-10-06.** The issue asked for v0.2.4 (32083cd: module
      EEPROM, PTYS and speed-control diagnostics, stormnic-mlx4#17); its
      comment for v0.2.5, which adds the quiet console (stormnic-mlx4#16).
      Pinned in 10e9377. sc-build: no warnings, suites 9/7/9/8/12/8/11/7,
      espprobe, net-ovmf, both shells, update-ovmf; nic-drivers tree
      (`STORMNIC-SOURCE.txt` mlx4 04e7d2c `locked`, 106,496 bytes, subsystem
      11); rustnic ISO `iso-layout` PASS; the ISO and the rustnic-disk image
      under OVMF: `media : rustnic ixgbe@728b328 mlx4@04e7d2c`, both drivers
      started, no binding line from either (quiet, no NIC of theirs).
      Goldens `golden-stormbootx-rustnic-0585a52012dcd66e` and
      `golden-nic-drivers-98976cdcd7eb`. **Left for the master:** an X9
      blade on the rustnic golden: one `stormnic-mlx4 0.2.5: … port N: MAC
      …` line per port; on a port with no link, the `module EEPROM:`,
      `PTYS:` and `speed control:` lines (stormnic-mlx4#17). With link, the
      #17 lines need a verbose boot (#102).

- [x] **#101 — rustnic media pins stormnic-ixgbe 728b328 (P2). Closed
      2026-10-06.** The issue asked for 38d6f0c, and its comments moved the
      ask to ed9b719, b240082, 32c0bfc and last to 728b328, which contains
      each of them: a quiet console with link-down diagnostics
      (stormnic-ixgbe#22, #26), the simulation-only warnings for other chips
      (#17, #23), and the DMA check's receive listen only when verbose (#24).
      Pinned in 260541d. sc-build: no warnings, suites 9/7/9/8/12/8/11/7,
      espprobe, net-ovmf, both shells, update-ovmf; the nic-drivers tree
      (`STORMNIC-SOURCE.txt` ixgbe 728b328 `locked`, 119,808 bytes, subsystem
      11), the rustnic ISO (`iso-layout` PASS) and the rustnic-disk image,
      each booted under OVMF: `media : rustnic ixgbe@728b328 mlx4@0e50017`,
      `stormnic-ixgbe.efi started` with no line of its own (quiet, no Intel
      NIC), and the mlx4 0.2.3 binding. Goldens
      `golden-stormbootx-rustnic-5673f944f5dab62d` and
      `golden-nic-drivers-a5962e89b0f7`; the fw medium is unchanged. **Left
      for the master:** an X9 blade (server3, 82599 at 03:00.0) on the
      rustnic golden: one `stormnic-ixgbe 0.1.0: 0000:03:00.0 …` line after
      `starting stormnic-ixgbe.efi` (MAC, link speed or `link down after N
      ms (LINKS …)`). `StormnicVerbose` from the config is #102.

- [x] **#41 — a golden for the USB disk image (owner on #35; also #97).
      Closed 2026-10-06; registering is stormcentral#190.**
      `deploy/build-golden.sh stormbootx-disk` and `stormbootx-rustnic-disk`
      write only `boot/<golden>.img` (+ `SHA256SUMS`, `BUILD`): a GPT stick,
      one 64 MiB FAT16 ESP at 512-byte sectors (the hand-built X9 stick of
      #97; room for the self-update), the family's medium, and `update =`
      naming the family's boothelper. `tests/media-ovmf.sh` boots an `.img`
      as a USB stick. fc76995, released **v0.22.0** (867c060; its
      rustnic-disk tree built and booted `stormbootx 0.22.0`). ISO goldens at
      the tag: `golden-stormbootx-97167fe091d6588e`,
      `golden-stormbootx-rustnic-2e43403bdaa6d1fb`. sc-build of fc76995
      built both trees (3 files each), `sfdisk -d` showed one ESP at LBA 2048
      of 131072 sectors, the BPB said 512-byte sectors and FAT16, and both
      images booted under OVMF as USB sticks: `media : fw` with no drivers,
      and `media : rustnic ixgbe@563ea8d mlx4@0e50017` with both bindings.
      **Left on stormcentral#190:** its `MEDIA_BUILD` takes only
      `boot/<comp>.iso`, so the two components can't be registered and built
      until it takes `boot/<comp>.img`. Dropping `.img`/`tcp4probe.iso`/`bin/`
      from the ISO goldens is #35.

- [x] **#7 — boot identity: the last piece. Closed 2026-10-06.** Done
      earlier: placeholders refused, Type 1 → 2 → 3 → lowest MAC, shared
      chassis serials rejected, the DNS name primary. Last: the placeholder
      check moved to `universal::serial_usable` (core-only) and refuses
      exactly what stormipmi's `identity::usable` refuses, host-tested with
      its vectors (`placeholders_match_stormipmi`); `Identity::Mac` prints
      `lowest NIC MAC`. 464718a, released **v0.21.1** (2ab269c, `--locked`);
      goldens `golden-stormbootx-682232a186bf621e` and
      `golden-stormbootx-rustnic-2ad82f5191c40cea`. sc-build of 464718a:
      no warnings, suites 9/7/9/8/12/8/11/7, espprobe, five net boots, both
      shells, update-ovmf.

- [x] **#94 — the media names its stormbootx version (P2, storminstall#10).
      Closed 2026-10-06.** `build-boot-agent.sh` appends `version =
      <Cargo.toml version>` and `commit = <the binary's STORMBOOTX_BUILD, or
      unstamped>` to `stormboot.conf` (ESP, ISO9660 tree, golden `media/`),
      for every kind of medium; it dies if the `.efi` laid down does not
      carry that version. stormbootx ignores both keys; a self-update
      replaces the file with the release's. `tests/iso-layout.sh` checks
      them. dd4fe58, released **v0.19.0** (649dd07). sc-build of dd4fe58: no
      warnings, the full suite, a fake `.efi` refused (`does not carry
      version 0.18.0`), both golden trees built in the job, `iso-layout` PASS
      on all four ISOs (goldens `commit = dd4fe58`, the hand-built test ISO
      `unstamped`), and `media/stormboot/stormboot.conf` carrying both
      lines. The tag's golden tree: `version = 0.19.0`, `commit = 649dd07`.
      Goldens `golden-stormbootx-069eee57e7f1255b` and
      `golden-stormbootx-rustnic-61df2f5eed14f7ba`. Media before v0.19.0
      carry no `version =`; storminstall treats that as too old.

- [x] **#88 — a progress line while no NIC has a lease, and a named hung
      SNP call (P2, from #78). Closed 2026-10-06.** `connect_within`
      prints `waiting for a lease (N s): nic 0 link UP, DHCP n out n in, n
      frames in` once a second while no NIC holds a lease (counts kept in
      `SnpDevice`/`TxQueue`; the shell shows them too). `open_nic` names the
      NIC's driver before its first SNP call (`snpwatch::driver_of`: the
      agent that opened the parent `BY_CHILD_CONTROLLER` for a MAC child, or
      PCI I/O / NII `BY_DRIVER` on the handle; 07cdd22's "any `BY_DRIVER`"
      named OVMF's VLAN Configuration Driver, a consumer, fixed in dac1712).
      `src/snpwatch.rs` marks every SNP call; a 1 s periodic timer at
      `TPL_NOTIFY` prints `SNP.<call> (<driver>) has not returned after N s`
      (5 s, then every 30 s); `net::release` closes it. Released **v0.18.0**
      (1dfec6d). sc-build of dac1712: no warnings, suites 9/7/7/8/12/8/11/7,
      espprobe, both shells, update-ovmf, and net-ovmf's four boots: every
      boot `nic 0: driver Virtio Network Driver`, and `nolease` (its only NIC
      on a dead QEMU hub) printed 29 progress lines (`DHCP 1..15 out 0 in, 0
      frames in`) then `engine : version unknown (no address after 30 s …)`.
      blockio still 121–123 MiB/s with every call marked. The tag built
      `--locked` and passed net-ovmf. Goldens
      `golden-stormbootx-5659a6d6ba69d143` and
      `golden-stormbootx-rustnic-fe9974d052fd822f`. **Not run:** the hang
      watch firing (no driver here hangs), and metal.

- [x] **#52 — the firmware-drivers medium (`media : fw`), the third of
      #45's (owner, 2026-09-29). Closed 2026-10-06.** The owner's answer on
      #81 (2026-10-02, "I dont want the ipxe code ... we can keep the code to
      use built in nic firmware") leaves two media: rustnic, and one with no
      `\stormboot\drivers`. As #91 proposed, the `stormbootx` golden
      *became* that medium, so the name every BMC and recipe points at stays.
      `build-golden.sh stormbootx` lays no drivers and `--media fw`, ignores
      `--drivers`, and dies if a driver reaches `media/`; the component's
      `nic-drivers` input was dropped (`component edit stormbootx --set
      inputs=[]`). `run()` prints `drivers : none on the media; the
      firmware's own NIC drivers`. 04a58c4, released **v0.16.0** (e51ed45).
      sc-build of 04a58c4: no warnings, suites 9/7/7/8/12/8/11/7, espprobe,
      net-ovmf, both shells, update-ovmf, and the golden tree built in the
      job (`--drivers /nonexistent` ignored, `BUILD` `drivers = none`, no
      `media/stormboot/drivers`), `iso-layout` PASS and `media-ovmf` found
      `media : fw` and the `drivers : none` line. The tag built `--locked`
      and its golden ISO booted the same. Goldens
      `golden-stormbootx-1fdb5a8eb0710bc1` and
      `golden-stormbootx-rustnic-c2c2774b3fd29c72`. **Left for the master:**
      the X9 blades' BMCs move to `stormbootx-rustnic` before they boot the
      new `stormbootx` (it carries no driver for their NICs). **Not run:**
      the R230 on the fw medium. iPXE leaving `nic-drivers` and
      `build-nic-drivers.sh` is #91.

- [x] **#91 — retire iPXE from every medium and golden (P1, owner on #81,
      2026-10-02). Closed 2026-10-06.** #52 did the media; 39bb98b did the
      rest. `build-nic-drivers.sh` builds only the Rust drivers, as loadable
      `.efi` (no `IPXE_REF`, no iPXE fetch or make, no `IPXE-SOURCE.txt`, no
      `.efi.off`); `STORMNIC_DRIVERS` (default `ixgbe mlx4`) replaces
      `STORMNIC_ON_MEDIA`/`STORMNIC_CARRY`. The `nic-drivers` golden is
      `bin/stormnic-ixgbe.efi`, `bin/stormnic-mlx4.efi`, `STORMNIC-SOURCE.txt`;
      its registry `binaries` were changed to match. Released **v0.17.0**
      (b974528). sc-build of 39bb98b: no warnings, suites 9/7/7/8/12/8/11/7,
      espprobe, net-ovmf, both shells, update-ovmf, and all three golden
      trees in the job: nic-drivers with no iPXE and no `.off`, rustnic's ISO
      `iso-layout` PASS and under OVMF `media : rustnic ixgbe@563ea8d
      mlx4@cf37f8b` and both drivers' bindings, stormbootx with no drivers.
      The tag built `--locked`. Goldens `golden-nic-drivers-3f9b1ee49d47`,
      `golden-stormbootx-08e929b639635401`,
      `golden-stormbootx-rustnic-4207d13a085449f2`. #30 and #78 closed as
      moot, #81 and #27 closed. **Left for the master:** the X9 blades' BMCs
      on `stormbootx-rustnic`.

- [x] **#54 — the fall-through after an attach crashed OVMF (#UD at
      0x47FFFFFCA, pvetest1). Closed 2026-10-06.** An attach that booted
      nothing left `blockio::publish`'s BlockIO and device path installed
      when `main` returned `ABORTED`; the firmware unloaded the image, and
      BDS probed a disk whose functions were freed. `local_disks()` counted
      it too ("2 found" with one disk). `blockio::withdraw()` (disconnect,
      uninstall both, drop the namespace) is `fall_through`'s first step; a
      refused uninstall resets rather than return. `blockio::stale()` names
      a disk an earlier start left behind, at the start of `run()`. 935758e,
      released **v0.15.1** (782a074). `tests/net-ovmf.sh`'s third boot,
      `noesp` (blank namespace from a second NVMe stub, blank local
      virtio-scsi disk, 25 s of BDS after): on the old code (b2182c2) BDS's
      second start of stormbootx printed `1 handle(s) an earlier start
      published are still installed` and `(2 found)`; on the fix both starts
      printed `blockio : withdrawn` and `(1 found)`, no stale disk, no
      exception. Fedora's OVMF never crashed on the old code (the freed pages
      weren't reused), so the stale handle is the test's evidence, not the
      #UD. Full sc-build passing; the tag `--locked`. Goldens
      `golden-stormbootx-232ee4743e6d2f82` and
      `golden-stormbootx-rustnic-4e1013413b71399c`. **Not run:** pvetest1
      itself (the master's: a v0.15.1 ISO over its blank disk should print
      `blockio : withdrawn` and reach BDS's `No bootable option` without
      the exception).

- [x] **#79 — carry install-config.yaml from the media to the node (P1,
      stormcos#82). Closed 2026-10-03.** The slot is storminstall's
      (`docs/config-slot.md`): `\stormboot\install-config.yaml` on the
      media's ESP, at most 256 KiB. The carrier, ours to choose, is the
      owner's offer on #79: volatile EFI variables under #76's GUID, chunked
      because a firmware variable may be capped at 1 KiB.
      `StormBootInstallConfig0..N-1` hold 768 bytes each and
      `StormBootInstallConfig` = `v1:<len>:<N>:<sha256>` is set **last**; a
      refused chunk deletes the ones set, so a header means the whole file.
      Read in `run()` with the other media reads, before the network; the
      console names size and digest, never content (pull secret, API token).
      `src/installconf.rs` (core-only, 7 host tests), `config::read_bytes`,
      `handoff::set_install_config`; tcp4probe reassembles and checks it.
      b5784f9 + f0dba90 (warnings), released **v0.15.0** (c74872e). sc-build
      at the tag with `--locked`: no warnings, suites 9/7/7/8/12/8/11/7,
      espprobe, both shells, update-ovmf, and `tests/net-ovmf.sh`: a 2053-byte
      file written into the built ISO's ESP as storminstall does (MBR 0xEF
      volume, mtools) was handed down as `v1:2053:3:984c…b92b` and tcp4probe,
      started as the attached image's `BOOTX64.EFI`, reassembled 2053 bytes
      from 3 chunks with the digest matching; the boot without one handed
      down nothing. Goldens `golden-stormbootx-5e996dc349a7ec30` and
      `golden-stormbootx-rustnic-3fce00aa442b9783`. **Left elsewhere:**
      stormblock#275 (the initramfs copies it to `/state/config/` on a first
      boot and deletes the variables), stormpump#78 (applies it). **Not run:**
      a real firmware's variable store (X9 Aptio 4, the R230), a file near
      256 KiB, storminstall's own binary writing the ISO.

- [x] **#77 — set the hardware clock from NTP before Linux starts (P1,
      owner 2026-10-01). Closed 2026-10-01.** The X9 blades have no RTC
      battery, and neither BIOS nor BMC sets the clock. After the claim (or
      on the fall-through, before `net::release`) `clock::sync` sends one
      SNTP request over smoltcp UDP: DHCP option 42 of the NIC that reached
      the engine, else `ntp =` (`host[:port]`, `off`), else `pool.ntp.org`
      (one UDP A query to option 6 / `dns =`). Two tries of 1 s. If the RTC
      is out by more than 1 s, `SetTime` writes UTC (the firmware's time zone
      and daylight kept, so EDK2 writes no NV variable). `StormBootClock` =
      `synced:<addr>` / `unsynced`, volatile, #76's GUID; stormblock's initramfs
      reads it and skips its own step after `synced` (stormblock#253).
      `src/sntp.rs` (core-only, 8 host tests), `src/clock.rs`,
      `dnsname::{a_query, a_answer}`, `net::udp_exchange`. Done in c35822f,
      released **v0.12.0** (35ce03b). sc-build: no warnings, suites
      9/7/7/8/12/8, espprobe, both shells, and `tests/net-ovmf.sh` with a stub
      SNTP server. Boot 1 printed `clock : was 2026-10-01 21:22:21, set to
      2031-05-04 03:02:01 UTC from 10.0.2.2:… (step +144740380 s)`, and
      tcp4probe, started as the attached image's `BOOTX64.EFI`, read `rtc :
      2031-05-04 03:02:02` and `StormBootClock = synced:10.0.2.2` (0x6). Boot
      2's LI-3 answer set nothing (`unsynced`, RTC still 2026). The tag passed
      the same `--locked`. Goldens `golden-stormbootx-dcc29fd07763a23f` and
      `golden-stormbootx-rustnic-757a90efc807d0f1`. **Not run:** option 42
      and the `pool.ntp.org` lookup (host tests only; the stub is named by
      address), and metal. Left for the master: a battery-less X9 blade booted
      on it, after a power cut, should print a `clock : was …, set to …` line.

- [x] **#76 — hand the claimed name and host NQN down to Linux (P0,
      stormblock#249). Closed 2026-10-01.** server8 claimed
      `boothost/server8` here, then its initramfs claimed the X9 chassis
      serial and laid server1's image. stormblock 4c02258 reads two volatile
      EFI variables first. `src/handoff.rs` sets `StormBootTag` (reply host,
      else name claimed; with no claim only a stated tag or DNS name) once
      the claim is decided, and `StormBootHostNqn` after the attach.
      Attributes 0x6, never NV; `universal::handoff_value_ok` gates
      `[A-Za-z0-9._:-]`. Done in 1f81c9e, released **v0.11.0** (b68ff90).
      sc-build: no warnings, suites 9/7/7/7/12, espprobe, both shells, and
      `tests/net-ovmf.sh`: boot 1 (claim 404) set only the NQN; boot 2 claimed
      `default` → `stubhost`, and tcp4probe, started as the attached image's
      `BOOTX64.EFI`, read `StormBootTag = stubhost` and `StormBootHostNqn =
      nqn.2026-09.lo.storm:host-stubhost`, both at attributes 0x6. Goldens
      `golden-stormbootx-e315b41c96aa8fd2` and
      `golden-stormbootx-rustnic-2780838739e86be8`. Left for the master:
      server8 on it (`xxd …/efivars/StormBootTag-ab361f54-…` shows `06 00 00
      00 server8`; initramfs `Machine name from the firmware: server8`).

- [x] **#60 — `startup.nsh` on the media, so an EFI Shell fallback boots
      stormbootx unattended (P0, owner 2026-09-30). Closed 2026-09-30.**
      X9 blades with no UEFI CD boot option drop to Aptio 4's built-in EFI
      Shell (EDK shell, EFI 1.10 mode). `media/startup.nsh` (CRLF on the
      media) sits at the root of the ESP, the ISO9660 tree and the `.img`. It
      loops fs0..fs7 for the volume with `\EFI\BOOT\BOOTX64.EFI` **and**
      `\stormboot\stormboot.conf`, because a local ESP (stormuefi on an
      installed disk, a stale Windows) has the first and never the second.
      `tests/shell-ovmf.sh` boots it under OVMF behind a decoy ESP, in the
      sc-build command. Verified in sc-build: the old EDK shell (`Shell_Full.efi`,
      edk2-stable201811, "Current running mode 1.1.2") and OVMF's Shell 2.2
      each skipped the decoy and started stormbootx from fs1 (and from fs0
      with the CD first). Released **v0.10.0** (2889359); both golden ISOs
      at the tag started from the old shell. Goldens
      `golden-stormbootx-916fd02a32c20f2f` and
      `golden-stormbootx-rustnic-2ba951f3cfd6b9eb`. The metal check (a blade
      that falls to the shell) is the master's. **2026-09-30:** v0.10.0 is
      on forge's minismbd share as `stormbootx-v0.10.0.iso`. The master's
      hot-patch (v0.9.0 plus a simpler startup.nsh) already booted server5
      unattended from the shell fallback; server6–8 are going through on the
      hot-patch, and server1 and server2 get v0.10.0. A shell that stops at
      `Shell>` without running the script will be reported on #60.

- [x] **#65 — rustnic media pins stormnic-ixgbe 563ea8d (P0, owner
      2026-10-01). Closed 2026-10-01.** stormnic-ixgbe#21: on server3 the
      82599 reset's EEMNGCTL.CFG_DONE0 wait timed out (`EEMNGCTL
      0x80000196`) and Start failed. 563ea8d logs it and continues. Pinned
      in 329edfd, built `--locked`. sc-build: suites 9/7/6/7/12, espprobe
      and net-ovmf PASS, rustnic and nic-drivers trees built, and the
      rustnic ISO under OVMF (KVM) printed `media : rustnic ixgbe@563ea8d
      mlx4@cf37f8b` and both drivers' bindings. Goldens
      `golden-stormbootx-rustnic-416b7237c78a29a3` (supersedes #64's) and
      `golden-nic-drivers-4bd5817b92cc`. Left for the master: boot server3
      on it; pass is `EEMNGCTL CFG_DONE0 not set after 1 s …; continuing`,
      then link setup, the DMA check and `Start: bound, SNP on a child
      handle`.

- [x] **#64 — rustnic media pins stormnic-mlx4 v0.2.1 (P0, owner
      2026-10-01). Closed 2026-10-01.** stormnic-mlx4#15: Aptio 4's PCI I/O
      numbers BARs, not BAR registers, so the hard-coded UAR `BarIndex` 2
      was refused and every doorbell failed UNSUPPORTED on server3. v0.2.1
      (cf37f8b) finds the BarIndex through `GetBarAttributes`. Pinned in
      3fe420a, built `--locked`. sc-build: suites 9/7/6/7/12, espprobe and
      net-ovmf PASS, rustnic and nic-drivers trees built, and the rustnic ISO
      under OVMF (KVM) printed `media : rustnic ixgbe@8ea722a mlx4@cf37f8b`,
      `stormnic-mlx4 0.2.1: driver binding installed` and the ixgbe binding.
      Goldens `golden-stormbootx-rustnic-bde9ae3a566c4d7d` (supersedes #63's)
      and `golden-nic-drivers-8cb3943d42f9`. Left for the master: boot
      server3 on it; pass is `UAR BAR (register 2): BarIndex 1, …`, `port 1:
      type Ethernet`, no `doorbell write failed`, `port 1 SNP: initialized`.

- [x] **#63 — rustnic media pins stormnic-ixgbe 8ea722a (P0, owner
      2026-10-01). Closed 2026-10-01.** stormnic-ixgbe#19: on server3
      (X9SRD-F, Aptio 4, 8086:1557) Start failed `could not enable memory
      decode and bus mastering: UNSUPPORTED`. 8ea722a tolerates PciIo
      attribute refusals and sets MSE/BME in the command register directly.
      Pinned in c6bc382, built `--locked`. sc-build: suites 9/7/6/7/12,
      espprobe and net-ovmf PASS, the rustnic and nic-drivers
      trees built, and the rustnic ISO under OVMF (KVM) printed `media :
      rustnic ixgbe@8ea722a mlx4@4c2d318` and `stormnic-ixgbe 0.1.0: driver
      binding installed`. Goldens `golden-stormbootx-rustnic-f32f6e50a16edd5e`
      and `golden-nic-drivers-fcb89ab03ecb`. Left for the master: boot
      server3 on the rustnic golden for the `PCI attributes Get …; command
      0x…` line, then bring-up and `Start: bound, SNP on a child handle`.

- [x] **#56 — stormbootx's own TCP/IP: smoltcp on SNP (P0, owner
      2026-09-30). Verified on metal 2026-09-30; the rest was #68 (closed).** server3 (X9, Aptio 4) loaded
      `ipxe-intelx.efi` and then reported `EFI_TCP4 is not present`. The
      EDK2-stack plan was dropped because since edk2-stable202405 its IPv4
      drivers refuse to start without `EFI_RNG` (and TcpDxe without
      `EFI_HASH2`). The owner's decision replaces it: **no firmware TCP4 on
      any machine**. `src/net.rs` runs smoltcp 0.14 directly on each NIC's SNP,
      opened exclusively. `src/entropy.rs` supplies randomness from the
      firmware `EFI_RNG`, then RDSEED/RDRAND/RNDR, then jitter, and never
      fails (owner's addition).
      **Done and verified in sc-build (5f10680, 2026-09-30):** build with no
      warnings (stormbootx.efi 231 KB), host suites 9/7/6/7/12, espprobe PASS,
      and `tests/net-ovmf.sh` PASS on both boots. Under Fedora's OVMF (no
      MNP/IP4/TCP4, plus the IPv4/IPv6 fw_cfg switches off) each boot leased
      10.0.2.15 from slirp, read the stub engine's 120 KB health reply, did the
      PTR over DNS/TCP, made both claims, attached the stub NVMe/TCP target at
      4096-byte blocks and read the 96 MiB `BOOTX64.EFI` through BlockIO
      (118–121 MiB/s), then started it. Boot 1 printed `rng : firmware`, and
      boot 2 (`rng = cpu`, CPU `-rdrand,-rdseed`) printed `rng : jitter`.
      **Released v0.9.0 (0d063b6)**, sc-build at the tag passing the same
      suite. Goldens: `golden-stormbootx-5fef07c934c75c04` (normal, iPXE
      intelx) and `golden-stormbootx-rustnic-9da8489f09aa7e99`. **Handed
      off:** the master puts the normal golden on forge's minismbd share and
      boots server3. It should print `tcp4 : smoltcp over SNP (…)`, `rng :
      rdrand` (or `firmware`) and a lease, then claim.
      Not seen yet: a multi-NIC machine, iPXE's or stormnic's SNP under
      smoltcp, a 25G link, and `release` handing NICs back to firmware.
      **2026-09-30 ~23:11Z, server3 on v0.9.0:** `tcp4 : smoltcp over SNP
      (nic 0 ac:1f:6b:8a:a4:5c)`, `rng : rdrand`, a lease, the claim, the
      attach, stormuefi and stormcos Ready (iPXE `intelx`'s SNP, one NIC).
      The owner says #56 can close; the four checks above are tracked in #68.

- [ ] **#55 — X9 (AMI Aptio 4) hangs at POST A2 reading the ISO's
      esp.img (P1, 2026-09-30). Handed off.** server1's capture: the
      firmware reads the PVD, the boot catalog and the first 12 KB of
      `/esp.img` (FAT16, 1 sector/cluster, pure El Torito, no partition
      table), then nothing. Debian's netinst boots on the same path: isohybrid
      (MBR + GPT) and a FAT12 efi.img at 4 sectors/cluster. Plan: build the
      ESP at `mkfs.fat`'s default geometry (4 MiB → FAT12, 2 KiB clusters,
      the same as Debian's), and the ISO isohybrid like Debian's
      (`-isohybrid-mbr` + `-isohybrid-gpt-basdat`; dev has no syslinux, so
      the MBR template is 432 zero bytes, since this media has no BIOS boot
      code). `tests/iso-layout.sh` checks both in sc-build; then goldens, and
      the master boots one on server1.

      **Done (2026-09-30):** 978563d, released v0.8.2 (7975b25). sc-build:
      host suites 9/7/6/7/12, espprobe PASS, `iso-layout: PASS` on all three
      ISOs (MBR `0xef` + GPT over `/esp.img`, FAT12, 2 KiB clusters), and
      normal, rustnic and tcp4probe ISOs each booted under OVMF (KVM).
      Goldens `golden-stormbootx-8b33e595281b0079` and
      `golden-stormbootx-rustnic-d741218c58e4ec82`. **Not verified:** Aptio
      4 itself. That is the master's boot on server1 (which reads the ESP
      past 12 KB, then DHCP). A hang there again would rule out the ESP
      geometry and the partition table, and leave what the ESP carries.

- [x] **#47 — rustnic media pins stormnic-ixgbe 9476135. Closed
      2026-09-29.** 9476135 is stormnic-ixgbe#13: PHY and link code matched
      to its `docs/spec/phy.md`, and 25 device IDs. Pinned in 463631c and
      built `--locked`. sc-build built the rustnic golden tree and booted its
      ISO under OVMF (KVM): `media : rustnic ixgbe@9476135` and
      `stormnic-ixgbe 0.1.0: driver binding installed (25 Intel 10G device
      IDs)`. Golden `golden-stormbootx-rustnic-f82a05f6013ea469`. The normal
      media carries no stormnic-ixgbe, so it didn't change. The metal SOL
      checks (stormnic-ixgbe `docs/bring-up.md`) are the master's, on
      server1/server2.

- [x] **#51 — rustnic media pins stormnic-ixgbe 0dd4267 (SNP). Closed
      2026-09-29.** stormnic-ixgbe#4: after bring-up and the DMA check,
      Start installs SNP and a MAC device path on a child handle. Pinned in
      36b22f4, built `--locked`. sc-build built all three trees, passed the
      host suites (8/7/6/7/12) and booted both ISOs under OVMF (KVM): `media
      : rustnic ixgbe@0dd4267 mlx4@4c2d318`, `stormnic-ixgbe 0.1.0: driver
      binding installed (25 Intel 10G device IDs)`, the mlx4 0.2.0 binding;
      the normal media unchanged (`ipxe-intelx.efi` only). Goldens
      `golden-stormbootx-rustnic-6d88515819338a0e` and
      `golden-nic-drivers-56ea4782ef2a`. Left for the master: boot server1
      on the rustnic golden; the SOL should show #3's DMA lines, `SNP
      initialized`, and stormbootx's `tcp4 : available` and claim.

- [x] **#50 — rustnic media pins stormnic-mlx4 v0.2.0 (4c2d318, SNP).
      Closed 2026-09-29.** stormnic-mlx4#4: SNP on a child handle per
      Ethernet port with a MAC device path; `Start` keeps the ConnectX-3
      (~1.5 s per NIC + up to 5 s for link, was ~20 s per port); the #3
      broadcast self-test no longer runs; ExitBootServices stops DMA. Pinned
      in 11469bd, built `--locked`. sc-build built all three trees and booted
      both ISOs under OVMF (KVM): `media : rustnic ixgbe@2afd319
      mlx4@4c2d318`, `stormnic-mlx4 0.2.0: driver binding installed`, the
      ixgbe binding; the normal media unchanged (`ipxe-intelx.efi` only).
      Goldens `golden-stormbootx-rustnic-ab4e848a4dcfcaf3` and
      `golden-nic-drivers-10a25ce0a5a3`. Left for the master: boot server1
      on the rustnic golden for `port 1 SNP: initialized` and `tcp4 :
      available` (and one boot at cef8dc5 if stormnic-mlx4#1–#3's SOL checks
      have not run yet).

- [x] **#48 — rustnic media pins stormnic-ixgbe 2afd319. Closed
      2026-09-29.** 2afd319 is stormnic-ixgbe#3: RX/TX descriptor rings
      with DMA, a broadcast check frame in Start, still no SNP. Pinned in
      c2cbb2a, built `--locked`. sc-build built all three trees and booted
      both ISOs under OVMF (KVM): `media : rustnic ixgbe@2afd319
      mlx4@cef8dc5`, both drivers' `driver binding installed`; the normal
      media unchanged (`ipxe-intelx.efi` only). Goldens
      `golden-stormbootx-rustnic-7f260c307c5ee784` and
      `golden-nic-drivers-60d62cc3aee9`. Left for the master: boot server2
      (or server1) on the rustnic golden for the DMA lines (stormnic-ixgbe
      `docs/rings.md`, "Hardware checks").

- [x] **#34 — stormnic-mlx4 on the rustnic media, carried in nic-drivers.
      Closed 2026-09-29.** Pinned at cef8dc5 (stormnic-mlx4#2 firmware
      bring-up, #3 Ethernet data path), built `--locked`, PE subsystem
      checked = 11 for every Rust driver (302dd25). `STORMNIC_ON_MEDIA` is a
      list; the rustnic media uses `ixgbe mlx4`, the nic-drivers golden
      carries both as `.efi.off`, the normal media carries neither (mlx4's
      Start holds each port ~20 s). sc-build of 29348a5 built all three
      trees and booted both ISOs under OVMF (KVM): `media : rustnic
      ixgbe@9476135 mlx4@cef8dc5`, both `driver binding installed`,
      `stormnic-mlx4.efi started`; normal media `media : normal` with
      `ipxe-intelx.efi` only. That run also found #49 (media-ovmf.sh died on
      a console over 20 lines), fixed. Goldens
      `golden-stormbootx-rustnic-b4f33d9566d6127e` and
      `golden-nic-drivers-5b867545c91e`. Left for the master: boot server1
      on the rustnic golden for stormnic-mlx4#1/#2/#3's SOL lines.

- [x] **#46 — v0.5.1 media hangs on the R230 inside stormuefi's initramfs
      read (P0, 2026-09-29). Closed, validated by the master on C2NR0Q2:**
      v0.7.0's fix (`esp =` read at start-up) held, and every C2NR0Q2
      capture 2026-10-03..05 on v0.14.0 reached `STARTING KERNEL` with
      `blockio` at 45–53 MiB/s; that speed is #100. History: C2NR0Q2 on golden 206d57c3
      (b693698) stopped at stormuefi's `initrd … raw bytes (no filesystem)`
      for 16+ min; 74a242a6 (a709f9f) booted the same release. That line is
      printed in stormuefi's `handoff::load` *before* the initramfs is read,
      so the stall is the initramfs read through our `read_blocks` over
      NVMe/TCP, not `ExitBootServices`. Bisect by code: the only src commit
      in a709f9f..b693698 on the boot path is 1dbb761 (#37). On the firmware
      path, its one runtime change is `config::esp_reader()`, read after the
      attach (exclusive opens of LoadedImage and the virtual CD's SFS).
      `nvme.rs`, `tcp4.rs` and `read_blocks` are unchanged. `pump` times out,
      so a lost completion fails rather than hangs: the stall looks like reads
      that crawl. One boot per ISO, so the fabric (dsw1, see dswfecfix) is
      not ruled out. Plan:
      1. read `esp =` with the rest of the config, before the network, so
         the firmware path runs a709f9f's sequence exactly;
      2. `read_blocks` reports: a failed read's error text (was a bare
         `DEVICE_ERROR`), a read that took over 2 s, and progress every
         64 MiB with MiB/s, so the next R230 boot shows where the time goes;
      3. sc-build, golden, and the master boots it on the R230.

      **Done (2026-09-29):** 1–2 in 7ee138d, released as v0.7.0 (b36ece9).
      sc-build passes: build with no warnings, host suites 8/7/6/7/12, and
      `espprobe: PASS` under OVMF; `--locked` builds at the tag. Goldens:
      `golden-stormbootx-58415a7fcaed9ac0` (normal) and
      `golden-stormbootx-rustnic-8999c7a5555d95a5`. **Not verified:** the
      `blockio :` lines need an attached namespace (no TCP4 in Fedora's
      OVMF), and the hang itself needs the R230. **Next:** the master boots
      58415a7f on C2NR0Q2. If it boots, 1 was the cause. If it stalls, the
      `blockio :` lines say whether reads crawl (MiB/s, slow reads), fail
      (the NVMe/TCP error), or stopped; check dsw1's dswfecfix log too.

- [x] **#33 — X9 blades: `BOOTX64.EFI` NOT_FOUND on a 4096-byte
      namespace, and the kernel console on ttyS1. Closed 2026-10-06.**
      The NOT_FOUND was 11.50's FAT32-labelled ESP (FAT16 by cluster count),
      fixed in stormcos#188; server1 booted 11.56 from a 4096-byte namespace
      on v0.7.0 media (2026-09-30), with #37's `esp.rs` bridge behind the
      firmware. Which reader loaded it: the firmware's FAT (#37's close). The console is not
      stormbootx's: stormcos 2628cb2 names `console=ttyS1,115200` before
      `ttyS0` on every node (stormcos#220, shipped with its next release),
      and stormuefi v0.9.0 puts the SPCR port last (stormuefi#23, ships with
      the ESP golden, stormcentral#215). **Not seen:** a blade's SOL
      capture past stormbootx (the capture drops: stormcentral#220/#499).

- [x] **#42 — a read-only filesystem on the bridged ESP (P3). Closed
      2026-10-08.** When the bridge (#37) starts `BOOTX64.EFI` from a
      buffer, no `EFI_SIMPLE_FILE_SYSTEM` served its ESP, so shim
      (`grubx64.efi`) and systemd-boot (loader entries) would find nothing
      on Aptio 4. `src/espfs.rs`: read-only SFS/File over `esp.rs`
      (Write/SetInfo/opens for writing `WRITE_PROTECTED`, Delete warns),
      installed on the ESP's `HD()` partition handle after disconnecting the
      firmware's FAT (or a new handle with that path), and the image is
      loaded under it so it is the `DeviceHandle`; `blockio::withdraw` takes
      it back first. `esp.rs` gained listings, `read_at` with a cluster
      hint, `lookup_in`, attributes/times and the label (host-tested on
      every FAT variant). a57f92f..9d6554e. sc-build of 9d6554e: no
      warnings, full suite; esp-ovmf (espprobe: our filesystem replaced
      OVMF's FAT and was the image's DeviceHandle; tcp4probe listed, read
      with matching sha256, sought, read a loader entry relatively, was
      refused a create; withdrawn) and net-ovmf's new `bridge` boot (`esp =
      stormbootx` on the NVMe-attached image: the same, with the 96 MiB
      BOOTX64.EFI). **Not run:** Aptio 4 itself (whether its FAT comes off
      the partition handle), and a real shim or systemd-boot. The `nolease`
      PEI hang seen on the way is #124. Ships with the next release.

- [x] **#53 — stormbootx.efi is not reproducible across build
      directories (P3). Closed 2026-10-08.** Two goldens from one
      commit, two digests. Suspected: the checkout's, target dir's and
      CARGO_HOME's paths in panic locations. `tests/repro.sh` builds from two
      paths with two CARGO_HOMEs and compares (`REPRO_RAW=1`: plain cargo, to
      show the leak); `scripts/cargo-repro.sh` is cargo with
      `--remap-path-prefix` for the three. Found in sc-build: the
      `TimeDateStamp` was the link's wall-clock time, a PDB's CodeView GUID
      was hashed from object paths (`build.rs`: `/Brepro`, `/DEBUG:NONE`),
      and the `uefi` crate's CARGO_HOME path sat in a panic string (the
      wrapper). Goldens and build-boot-agent.sh build through the wrapper;
      repro.sh is in the sc-build command. sc-build of 123528a: no
      warnings, the full suite, `repro: PASS` (stormbootx.efi 335,360 bytes,
      `538f157d…` from both paths), and the `stormbootx` and
      `stormbootx-rustnic` goldens built in the job carried that same
      digest; the fw golden ISO booted under OVMF. tcp4probe also matched
      (b6770a6..). Ships with the next release; goldens before it differ.

- [x] **#36 — the golden media name no fallback namespace (P3). Closed
      2026-10-08.** Every golden carried `build-boot-agent.sh`'s
      default nsid 2, a 32 MB namespace with no ESP on forge, so every
      unnamed boot attached it for nothing. `fallback = none`
      (`--no-fallback`) falls straight through instead; every golden writes
      it and `build-golden.sh` refuses a tree naming `nqn`/`nsid`. With no
      attach coming, a self-update trial counts the engine's answer as good.
      net-ovmf's `release` boot is built that way. b2f6517. sc-build: no
      warnings, suites, espprobe, net-ovmf (`release`: `fallback : none …`,
      `no network boot: no claim gave this machine an image …`, no
      `attaching`, NIC given back, PXE after), both shells; the fw golden
      tree's conf has `fallback = none` and no nqn/nsid, and its ISO and the
      rustnic-disk image booted under OVMF (`NIC=virtio`) printed the
      `fallback` line; update-ovmf. (#115 was the first run's media-ovmf
      check without a NIC, which stops before the line.) **Not run:** the
      trial marked good by the engine's answer with no fallback. Ships with
      the next release.

- [x] **#67 — `esp.rs` reads a FAT32-labelled ESP with a FAT16 cluster
      count (P3, from #37). Closed 2026-10-08.** pvetest1's 11.53 ESP
      (`mkfs.fat -F 32`, 16,384 clusters at 4096-byte sectors) was refused
      as `a FAT12/16 with no root directory`. Linux decides FAT32 by
      `BPB_FATSz16 == 0`; `Fat::mount` now does too, and the cluster count
      only separates 12 from 16. Host test
      `fat32_with_a_fat16_cluster_count` (64 MiB `-F 32 -S 4096`). 71ed9fb;
      sc-build of 71ed9fb: no warnings, suites 9/7/9/8/13/8/13/7 (the new
      test passes), espprobe, net-ovmf, both shells, update-ovmf. No release
      yet: it ships with the next one.

- [x] **#37 — boot a 4096-byte ESP on firmware whose FAT can't (P0, owner
      2026-09-29). Closed, validated by the master:** server1 and pvetest1
      boot 4096-byte clones. **Which reader:** on the X9 blades the
      firmware's own FAT loads `BOOTX64.EFI` from the FAT16 4K ESP (70
      `boot : starting \EFI\BOOT\BOOTX64.EFI from the attached image`
      lines in server1's SOL log, none read by stormbootx); the bridge is
      the fallback. History: Volumes stay 4K. server1's console (#33)
      shows Aptio 4's FAT *mounting* the attached 4K ESP (an SFS was found)
      and then `LoadImage` NOT_FOUND, so the firmware's FAT misreads a
      4096-byte-sector FAT. A 512e shim would still give that driver a BPB
      that says 4096, so it would work only by luck. Chosen instead (the issue's option 2):
      stormbootx reads the ESP itself. Plan:
      1. `src/esp.rs`, core-only like `dnsname.rs`: GPT (CRC-checked) → ESP →
         FAT12/16/32 at any sector size 512..4096, 8.3 and LFN lookup, file
         read. Host tests on `mkfs.fat -S 4096`/`-S 512` images built in the
         sc-build job (`tests/esp-images.sh`).
      2. `blockio::boot_attached`: firmware first (the R230 path), and if
         that load fails, read `\EFI\BOOT\BOOTX64.EFI` with `esp.rs` and
         `LoadImage` it from the buffer. `esp = stormbootx` in
         `stormboot.conf` forces the bridge (the OVMF test), `esp = firmware`
         turns it off. stormuefi needs nothing: it reads pallets through
         whole-disk BlockIO and parses the GPT itself.
      3. `espprobe.efi` (third binary) runs the same bridge on a local 4K
         virtio disk under OVMF in the sc-build job, to prove LoadImage
         from the buffer starts an image.
      4. Metal: server1 and a pve VM boot a 4K clone (the master runs them).

      **Done and verified in sc-build (2026-09-29):** 1–3. `esp.rs`'s 12
      host tests pass: FAT12/16/32, 512 and 4096 sectors on 512 and 4096
      disks, long names, a fragmented file, CRC failures. Under OVMF (KVM),
      espprobe read the payload off a FAT16 at 4096-byte sectors on a
      4096-byte virtio disk, and LoadImage started it from the buffer. OVMF's
      own FAT loads that ESP too, so pve's `No bootable option` (stormblock#228)
      is not EDK2's FAT. **Left:** 4, on metal. `blockio.rs`'s own half (the
      firmware-first order and the NVMe namespace adapter `NsDisk`) has not
      run anywhere yet: it needs an attached namespace, and Fedora's OVMF
      has no TCP4.

      **Golden:** `golden-stormbootx-206d57c3601dcd17` (v0.5.1, b693698). The
      first request failed: `build-nic-drivers.sh` fetched the private
      stormnic-ixgbe, and the golden builder has no GitHub credentials. The
      media golden never carried that driver, so it no longer builds it
      (2fdd994). The nic-drivers golden still does, which is stormcentral#189.
      **Next:** the master boots that golden on server1 and a pve VM with a
      4K clone; expect `boot : the firmware did not load it (…); reading the
      ESP here` on server1, then stormuefi. **Handed off 2026-09-29**
      (`stormcentral shipped`): nothing is left in this repo, and the golden
      is current (only docs since b693698). The metal run closes it; a
      failure there comes back as a new issue or a reopen.
      **2026-09-30 ~21:37Z:** server1 (X9SRD-F, Aptio 4) booted release
      11.56 from a 4096-byte namespace on v0.7.0 media, once 11.56's ESP was
      FAT16 (stormcos#188; 11.50's FAT32-labelled ESP of 16,384 clusters was
      what Aptio misread, and #67 is `esp.rs` reading one as Linux does).
      Which reader loaded `BOOTX64.EFI` waits on the SOL capture
      (stormcentral#220, #33).

- [x] **#45 — two media goldens, served side by side (P0, owner
      2026-09-29). Closed 2026-09-29.** `stormbootx` (normal: iPXE `intelx`) and
      `stormbootx-rustnic` (the Rust `stormnic-ixgbe.efi`, no iPXE NIC driver),
      both from `deploy/build-golden.sh` at one commit. Folds in #44 and #43
      (ixgbe pin → 884cf18, owner's choice on #44, built `--locked`). Plan:
      1. `build-nic-drivers.sh`: pin 884cf18; skip iPXE entirely when no iPXE
         driver is wanted (no `IPXE-SOURCE.txt` then).
      2. `media = <label>` in `stormboot.conf` (`build-boot-agent.sh --media`),
         printed as `media : normal` / `media : rustnic ixgbe@884cf18`.
      3. `build-golden.sh stormbootx-rustnic OUT`: `bin/stormbootx.efi`,
         `boot/stormbootx-rustnic.iso` (the path stormcentral's media recipe
         reads), built its own drivers (no `nic-drivers` input).
      4. `stormcentral component add stormbootx-rustnic --kind media`, then
         both goldens. mlx4 joins rustnic once it binds (owner); until then
         it stays off (#34).
      Serving from minismbd and pointing BMCs is the master's (step 3 of the
      issue).

      **Done and verified in sc-build (e0c79d5, 2026-09-29):** 1–3. All three
      trees build at one commit; `bin/stormbootx.efi` is byte-identical in
      both media; the rustnic ESP carries `stormnic-ixgbe.efi` +
      `STORMNIC-SOURCE.txt` (884cf18, `locked`) and no iPXE; the normal ESP
      `ipxe-intelx.efi`. `tests/media-ovmf.sh` booted each ISO under OVMF
      (KVM) and found `media : rustnic ixgbe@884cf18` / `media : normal`
      under the banner, and `stormnic-ixgbe 0.1.0: driver binding installed`
      on the rustnic boot. `stormbootx-rustnic` is registered (kind `media`,
      no inputs). **Goldens (v0.6.0, fdeb0b7):**
      `golden-stormbootx-8732577aa6bda0ce` (normal, on
      `golden-nic-drivers-72fe4f89174d`) and
      `golden-stormbootx-rustnic-0e449102ceb5882d`. Their `stormbootx.efi`
      digests differ: separate build dirs, and the binary is not yet
      reproducible across them (same dir → identical, as above). Left for
      the master: serve both from minismbd, point BMCs (server2 on rustnic
      for stormnic-ixgbe#2, #44). #43 and #44 are folded in.

- [ ] **Everything is a golden (owner, 2026-09-28; #21 decided,
      stormcentral#126). In progress.** stormbootx ships as a golden, not as
      a file on dev: the boot media (`.efi`, ESP image, ISO) as one golden,
      the NIC drivers as their own bin golden. The owner has asked
      stormcentral to make stormbootx a component; its generic `binaries`
      build is musl-only, so stormcentral needs a build path for it. This
      repo's side: `deploy/build-golden.sh <golden> OUT` compiles and writes
      that golden's tree into OUT and nothing else (no platform work,
      stormcentral#128), for stormcentral to call into the output it mounts.
      The media scripts default to `tmp/` in the checkout, never
      `/build/images`. **Nothing is left on dev**: every build gets a fresh
      drive that is deleted, and anything outside it is deleted too. The
      7fd80dd ISO that was put on dev for server1 was removed (2026-09-28).
      **This repo's side is done (d10f734, sc-build 119 s):** both trees
      build; the ISO's `BOOTX64.EFI` is byte-identical to `bin/stormbootx.efi`
      and its ESP carries the driver and `stormboot.conf`. **Registered:**
      `stormbootx` and `stormbootx-rustnic` are stormcentral components of
      kind `media` (stormcentral#153's `media` kind); `stormcentral component
      build <name>` builds a drive golden whose bytes are the ISO, and every
      release since v0.5.1 has had one. `nic-drivers` is built the same way
      (stormcentral#189 for its private-repo fetch). Left: #41 (a USB `.img`
      golden), #35 (whether the media golden keeps the `.img`, `bin/` and
      `tcp4probe.iso` it builds), #52 (a third, firmware-drivers-only media).

- [x] #26 — **NIC UEFI drivers from the boot media. Closed 2026-09-28**
      on metal: server1 (Supermicro X9, AMI Aptio 4) booted
      `golden-stormbootx-74a242a6f0e89f75` (a709f9f): `drivers : 1 of 1
      started` (iPXE `intelx`, the owner-approved interim; hermon is opt-in,
      #30), `tcp4 : available`, name `server1a.g16.lo` → `server1` from the
      PTR, claim `boothost/server1` (the master created it on forge), and an
      NVMe/TCP attach (nsid 77, 32 GiB at 4096-byte blocks) with no
      `CreateEvent` failure. What stops the boot after that is #33:
      `BOOTX64.EFI` `NOT_FOUND` on the 4096-byte namespace, fixed on the
      engine side (stormblock#228). The Rust drivers replacing iPXE are
      #27/#29.

- [x] #13 — presentation at `docs/presentation.md` (Marp, 13 slides). Closed
      2026-09-28: re-checked against HEAD (cb326b0) and rewritten where it
      drifted; sc-build built the binary (152,064 bytes, as the title says),
      passed all four host suites and rendered the deck with marp-cli.
      Slide 2 matches `stormcentral check`. Keep it current with the code.
      Render it in sc-build with stdin closed: `npx -y @marp-team/marp-cli@latest
      docs/presentation.md -o t/p.html < /dev/null`. Build VMs give a job a
      piped stdin, which marp-cli reads as a second markdown, and `-o` then
      refuses two inputs (#112).

- [x] **#10 — extract the NVMe/TCP initiator into a transport-generic
      `no_std` crate (P3, for stormboot4bios). Closed 2026-10-08.**
      `crates/nvme-tcp-initiator` (workspace member, `no_std` + `alloc`, no
      dependencies): the whole of `nvme.rs` over a `Transport` (`send_all`,
      `recv_exact`, `link_mtu`) and a `Platform` (`connect`, `stall_ms`),
      with host tests against an in-memory fake controller that refuses a
      command without PSDT=01b and an admin command before CC.EN.
      `src/nvme.rs` becomes the glue (`TcpSocket` as the transport,
      `boot::stall`). Behaviour unchanged; net-ovmf is the acceptance test.
      The claim stays in `registry.rs`/`universal.rs` (the issue's "could").
      e5407fa. sc-build: no warnings, the full suite, the crate's 7 host
      tests, net-ovmf's 96 MiB reads on every boot, repro (`--locked`, so the
      hand-edited lock holds). A/B in one job, the shipped boot alternating
      78aa826's binary and e5407fa's: old 104–116 MiB/s, new 108–118.
      stormboot4bios (no repo yet) links it as a git path dependency.

- [x] **#83 — self-update of the boot media (USB stick / local ESP) from
      the current golden (P2, owner 2026-10-02). Closed 2026-10-02.** The
      owner's design: stormcentral serves `…/boothelpers/<golden>/current`
      (a signed text manifest), `current.sig` and `files/<path>`
      (stormcentral#279; the contract is posted there); Ed25519 keys compiled
      in; serial never down; A/B with a trial that must reach an attach.
      `src/manifest.rs` (core-only, 10 host tests), `src/selfupdate.rs`,
      `local.conf`, `build-boot-agent.sh --update/--tree`, goldens carry
      `media/` + `media.files`. Released **v0.13.0** (6a74b55). sc-build: no
      warnings, suites 9/7/7/8/12/8/10, espprobe, net-ovmf (the ISO skips its
      `update =` as read-only), both shells, and `tests/update-ovmf.sh`'s six
      boots (bad signature refused; serial 5 written, restarted, trial
      passed on the attach, `StormBootUpdate = good:5`; current; serial 6
      with a dead NVMe port fails two starts and the third puts serial 5
      back and chain-loads it, `failed:6`; disk checked with mtools). Goldens
      `golden-stormbootx-190ef2877df1330d` and
      `golden-stormbootx-rustnic-3cc3ee69c819e68d`. **Left: #86**,
      `RELEASE_KEYS` is empty until stormcentral#279 makes its key, so no
      medium updates yet (proposed after stormcentral#279). Not run: a real
      stick on metal, canary lines, a driver retired, a medium short of room.

- [x] **#86 — compile stormcentral's release key into `RELEASE_KEYS` (P1,
      2026-10-02). Closed 2026-10-02.** stormcentral#279 made the key
      (stormcentral 7b42262); public half `4fe28c02…0a171bce`, as posted on
      #86 and served open at `/api/v1/stormbootx/keys` (checked to match).
      `manifest::RELEASE_KEYS` (moved from `selfupdate.rs` so the host test
      `the_release_key_is_stormcentrals` holds it to that hex). e973cfb, the
      test's key count 559197b (#87), released **v0.14.0** (7e9810f).
      sc-build at the tag with `--locked`: no warnings, suites
      9/7/7/8/12/8/11, espprobe, net-ovmf, both shells, and update-ovmf's six
      boots, the bad-signature one checking against `2 compiled-in key(s)`
      (release + test). Goldens `golden-stormbootx-fe6117d741ddab41` and
      `golden-stormbootx-rustnic-75128a00457dab51`. **Not run:** a manifest
      signed by stormcentral's own key: nothing is promoted yet
      (`…/boothelpers/*/current` 404). The first `stormcentral stormbootx
      promote` and a writable stick on the v0.14.0 medium are the master's;
      pass is `update : -> v… (golden-…, serial 1)`. Only media at v0.14.0 or
      later can take an update: older sticks must be rewritten once.

- [x] **#66 — rustnic media pins stormnic-mlx4 v0.2.3 (0e50017) (P1).
      Closed 2026-10-06.** The issue asked for v0.2.2 (link diagnostics,
      stormnic-mlx4#15); its later comment v0.2.3, which adds the loop-back
      log line (stormnic-mlx4#21). Pinned in 77b9d3b. sc-build: no warnings,
      suites 9/7/7/8/12/8/11/7, espprobe, net-ovmf, both shells, update-ovmf,
      the nic-drivers and rustnic trees (`STORMNIC-SOURCE.txt` mlx4 0e50017
      `locked`, 81920 bytes, subsystem 11), rustnic ISO `iso-layout` PASS, and
      under OVMF `media : rustnic ixgbe@563ea8d mlx4@0e50017`, `stormnic-mlx4
      0.2.3: driver binding installed` and the ixgbe binding. Goldens
      `golden-stormbootx-rustnic-0b0aba5038360c60` and
      `golden-nic-drivers-9f614d980f62`; the fw medium carries no drivers and
      is unchanged. **Left for the master:** an X9 blade (server3) on the
      rustnic golden: per port, the speed/autoneg/module lines at the link
      wait (match against dellsw#14) and the loop-back line
      (stormnic-mlx4#21).

- [ ] **#89 — the self-update's unseen paths (P2, from #83/#86). OVMF
      half done 2026-10-06; the metal half waits on #96.** stormcentral serves
      a real promotion: `stormbootx-rustnic` serial 1 = v0.14.0
      (`golden-stormbootx-rustnic-75128a00457dab51`, hex signature);
      `stormbootx` (fw) still 404. 46048c0, `tests/update-boots.sh`, ten
      boots with the medium on a USB stick (`qemu-xhci` + `usb-storage`):
      stormcentral's captured manifest (`tests/fixtures/`) verified in the
      binary against the release key and went on to the file fetch (`…/files/
      EFI/BOOT/BOOTX64.EFI answered HTTP 404`, nothing written); serial 6
      refused as another MAC's canary (`is for its 1 canaries only`), then
      taken naming this MAC, `1 driver(s) retired` with `retire.efi.prev` on
      the disk; serial 7 `needs 4467 KB and the medium has 3727 KB free;
      nothing written`; serial 8's failed trial put serial 6 back. A non-PE
      `.efi` in `\stormboot\drivers` is `LoadImage: UNSUPPORTED` and the
      boot goes on. sc-build of 46048c0: no warnings, suites
      9/7/7/8/12/8/11/7, espprobe, net-ovmf, both shells, update-ovmf PASS.
      **Left:** a real stick on metal taking a real promotion end to end.
      **Behind #92 since 2026-10-08:** #96 is fixed (v0.23.1) and the
      writable golden exists (#41); what remains is a promotion newer than
      the stick (#92, after stormcentral#459, asked to mount v0.23.1) and a
      stick on a blade (the master's). Was blocked on #96: today's serial 1 (v0.14.0) would take any v0.15+
      writable stick backwards. There is no writable golden either (#41/#97).
      Pre-v0.14.0 media seen in the latest consoles: server8 rustnic v0.10.0
      and server3 rustnic v0.12.0. server4 is on v0.14.0. Whether those are
      sticks or BMC media is not in the console.
      **2026-10-28, metal (server1, X9, its real USB stick; consoles
      `server1-20261021-204056.log` … `-20261028-184850.log`):** stormcentral
      promoted `stormbootx-rustnic` serial 2 = v0.29.0
      (`golden-stormbootx-rustnic-7b965157e7f6353b`), canaries
      `ac:1f:6b:8a:a7:9c` and `f4:52:14:84:b7:e0`, both server1's NICs.
      stormbootx-stick (#161) verified stormcentral's signature and wrote
      the stick (`v0.0.0 -> v0.29.0 (serial 2), 6 file(s), 659 KB`);
      the next firmware boot printed `serial 2 on trial, start 1 of 2`,
      `passed its trial (the engine's intent is local)`, `good:2`; every
      boot since `current (serial 2, v0.29.0)`. Seen on metal: a
      stormcentral-signed manifest, a real stick, a canary promotion, a
      trial passed. **Not seen on metal:** the firmware's own fetch,
      `.new`/`.prev` swap and restart (`selfupdate.rs`), which needs a
      promotion newer than the stick (serial 3, e.g. v0.35.0's rustnic
      golden, server1 a canary). Driver retire and a short medium happen
      only when a release does that; update-ovmf covers them. #92 went
      `in_release`, so the queue let #89 go; now `wait-hardware` server1
      (2026-10-28): promote `golden-stormbootx-rustnic-30f13448364db159`
      (v0.35.0) as serial 3 to server1's MAC and boot it; pass is
      `v0.29.0 -> v0.35.0 … restarting into it`, then `good:3`.
      **2026-11-25, the master:** the hardware queue item is cancelled
      (owner: "There should be no hardware issues"; hardware time is the
      owner's to schedule); the issue stays open and the master re-proposes
      it when the owner names the machine and the day. **Checked
      2026-11-24 in stormcentral's syslog (30 days):** trials passed on
      metal for serials 6 and 7 (forge1, 11-13/14), 14 (C2NR0Q2, forge1,
      11-14) and 15 (C2NR0Q2 `attached`, forge1 `intent is local`, 11-15),
      but no host other than the test VMs (`mac-525400123456`) ever logged
      `update : v… -> v… …; restarting into it`: every serial on metal was
      put on its medium some other way (stormbootx-stick, or a stick
      written from a golden), not by `selfupdate.rs`'s fetch. Since v0.45.0
      (#229) that path writes a payload and a boot record rather than the
      `.new`/`.prev` swap, so the pass is now `… restarting into it`, then
      `payload : \stormboot\payload\<serial>.efi, started by the launcher`
      and `passed its trial`. Needs: a serial newer than the stick's,
      promoted to one machine as a canary (served today: rustnic serial 15,
      v0.43.0, canaries only), and that machine booting from its stick with
      no Linux updater run in between. Nothing to change in this repo.

- [x] **#90 — the claim names the boot agent (P2, stormcentral#286).
      Closed 2026-10-06.** Every claim body carries `"agent":{"name":
      "stormbootx","version","commit","media","update_serial","update"}`
      beside `{mac, serial}`. That is the channel the owner chose on #20 for
      firmware data ("with the claim to the boothost record"). The engine's
      `ClaimRequest` ignores unknown fields (v13.7.0 on forge and v20.0.0
      both), so it costs nothing until stormblock#177 records it (shape posted
      there). `selfupdate::medium_serial()`, `handoff::update_value()`,
      `registry::agent()`. bc1c83b, released **v0.20.0** (8f51155). sc-build
      of bc1c83b: no warnings, suites 9/7/7/8/12/8/11/7, espprobe, both shells,
      net-ovmf (`{"agent":{"name":"stormbootx","version":"0.19.0",…,"media":
      "agent test"}` on every claim), update-ovmf (`"commit":"update-test"}`
      on a fresh medium, `"update_serial":5,"update":"trial:5:1"}` on the
      trial, `serial:5` when current, `"update_serial":6,"update":"failed:8"}`
      after the revert). The tag built `--locked` and net-ovmf showed
      `0.20.0`. Goldens `golden-stormbootx-feb820e885a03a63` and
      `golden-stormbootx-rustnic-b01e86a2fbfca2ba`. **Left elsewhere:**
      stormblock#177 keeps it; stormcentral#286 reads it; stormcos#219 is the
      Linux half.

### Blocked on other repos

- [ ] **#214 — stormcentral still builds the retired fw medium (`stormbootx` component) as each release's boot helper.** `build-golden.sh stormbootx` refuses by design (#202). stormcentral#1880: the boot helper becomes `stormbootx-rustnic`, and the `stormbootx` and `nic-drivers` components are retired. Nothing in this repo changes. Closed 2026-11-27 as stale or fixed: #264, #249, #240 (the full builds on 7d47de1 and ffecb10 pass); #204 fixed in c3ff173 (one `allow(dead_code)` in `sha256.rs`).

- [x] **#220 — the boot panel in the boot screen's look (P2, owner
      2026-11-15). Released v0.44.0 (b1ea254), closed 2026-11-17.** Built
      on stormblock#637 (stormblock v24.18.0, `crates/screen-spec`, pinned
      at b74b783 in `Cargo.toml`; ab_glyph 0.2.32 in `Cargo.lock`). `ui.rs`
      draws into a RAM buffer per screen console's GOP (`Xrgb8888`, the Blt
      buffer's BGRx) and Blts the changed areas: the spec's frame
      (`frame::draw`), the header in the screen's places (name, lease,
      machine, build + clock; the big readout: the active step, `STOPPED`
      or `LOCAL`), the steps with state pills, the read's bar, the problem
      and what next, F2's log in the lower frame. A frame change (failed,
      F2, handoff, install) redraws it all; anything else redraws its areas.
      `handoff` redraws the frame as the screen's first (`Frame::default()`,
      `BOOT`/`INSTALL` via `ui::installing`) and leaves it up; `handed_back`
      restores ours. #219's ExitBootServices row is drawn by
      `ui::raw_targets` at `arm` and Blt'd in `before_ebs` (`Mark::show`).
      Binary 660 KB (the font 55 KB, ab_glyph).
      **Verified (sc-build, OVMF 1280x800):** the tag's full suite with
      `--locked` (b1ea254, first run, no warnings, repro the same bytes);
      screen-ovmf's frame check (header bar red, blocks blue/amber/peach),
      F2/Esc; net-ovmf `shipped`: `handover : the spec's frame stays up
      (amber header, 1280x800)` while tcp4probe runs; `ebs`: the row Blt'd
      before ExitBootServices and the green band after. Screenshots in
      `docs/screens/`. 7b037e5's first full run had a host-side abort
      (`corrupted size vs. prev_size`, laptop-ovmf `[local]`, 3 s in, before
      stormbootx printed), passed on the rerun. Image build 9a7ae75f5dcc.
      **Not run:** a real GOP (a BMC's KVM, a monitor) and the screen's
      hand-over on a node; serial captures cannot show the panel.

- [x] **#75 — stormnic-virtio, a Rust virtio-net UEFI driver (P2, owner).
      Closed 2026-10-07.** The master created the repo; its session wrote
      the driver. Pinned at 1a04808 with #108 (v0.23.0), which also makes it
      bind under OVMF. Left: stormnic-virtio#1's pvetest1/2 boot.

- [x] **#69 — stormnic-igb, a Rust i350/i210/i211/82576/82580 UEFI driver
      (P3, owner). Released v0.41.0 (eeac3a2), closed 2026-11-10.** Pinned
      80c9ea5 (stormnic-igb v0.1.0) in `build-nic-drivers.sh` and the default
      `STORMNIC_DRIVERS` (d663b71), with **no** `prefer_media_drivers`
      family (never run on igb silicon; as #70). sc-build of 4542296 (2046 s)
      and 2995d2e (1939 s): no warnings, the full suite; net-ovmf `igb` (QEMU
      82576, no ROM): `stormnic-igb 0.1.0: … 8086:10c9 82576 … link up 1000
      Mb/s …, SNP installed`, `nic 0: driver stormnic-igb.efi`, leased,
      claimed, 96 MiB, payload; the rustnic stick `igb@80c9ea5`, and with
      `NIC=igb` its driver bound the NIC; `REPRO_MEDIA` the same bytes. The
      tag `--locked`: the rustnic golden as `stormbootx 0.41.0`, `nic 0:
      driver stormnic-igb.efi`. Goldens requested (cae61d3). **Not run:**
      real igb silicon (none in the lab).

- [x] **#70 — stormnic-e1000e, a Rust 82574L/82579/I217–I219 UEFI driver
      (P3, owner). Released v0.40.0 (bf13e24), closed 2026-11-07.** Pinned
      d0bc5ec (stormnic-e1000e v0.1.0, 67 IDs) in `build-nic-drivers.sh`, in
      the default `STORMNIC_DRIVERS`, so on every rustnic medium and the
      nic-drivers golden; the build fails if its `src/ids.rs` and
      `drivers.rs`'s `E1000E_IDS` differ. An `e1000e` family for
      `prefer_media_drivers = e1000e`, which **no golden sets**: on metal
      Intel's UNDI holds these NICs, and the PCH parts have run only in
      simulation (the mlx5 rule, #131). The media carry it for an e1000e
      nothing else drives.
      **State (2026-11-07):** sc-build of cdbb85a (2081 s): no warnings, the
      full suite, `67 device IDs, the same as src/drivers.rs`; net-ovmf
      `e1000e` (QEMU 82574L, no ROM): `stormnic-e1000e 0.1.0: … 8086:10d3
      82574L …: link up 1000 Mb/s full duplex, … SNP installed`, `nic 0:
      driver stormnic-e1000e.efi`, leased, claimed, 96 MiB read, payload
      started; `e1000e-take` (iPXE's ROM): `taken from 808610d3.efidrv;
      stormnic-e1000e.efi drives it`, leased; `e1000e-kept`: `nic 0: driver
      808610d3.efidrv`; the rustnic stick under OVMF with `NIC=e1000e` drove
      it; `REPRO_MEDIA` the same bytes. The tag `--locked`: net-ovmf
      `e1000e`, rustnic golden layouts, media-ovmf `stormbootx 0.40.0`.
      Goldens requested (stormbootx, -rustnic, -rustnic-disk, -stick,
      nic-drivers). **Not run:** any real e1000e part (no test machine has
      one), a PCH part at all.

- [ ] **#71 — stormnic-i40e, a Rust X710/XL710/XXV710/X722 UEFI driver
      (P3, owner). Blocked on stormnic-i40e#2 (hardware) since 2026-11-10.**
      stormnic-i40e#1 closed on simulation only (the master for the owner,
      2026-11-10, option 1 there): v0.1.0 (6a28cc6), 26 PF IDs, 49 host
      tests against a simulated X710, x86_64 and aarch64 PE32+ subsystem 11.
      That decision keeps the untested driver **off the rustnic media and
      unpinned here** until it has run on a device (stormnic-i40e#2, as
      stormnic-ixgbe#23). No i40e in the lab and none in QEMU, so nothing
      here can test it either. This repo's side, once #2 passes: pin it in
      `build-nic-drivers.sh` (default `STORMNIC_DRIVERS`, its IDs checked
      against `drivers.rs` as e1000e's are), release, rustnic goldens.
      History: the repo was created paused (owner, 2026-10-07); the IDs
      were checked against pci.ids (2026-10-06).

- [ ] **#72 — stormnic-ice, a Rust Intel E810 UEFI driver (P3). Behind
      #71 (2026-10-08).** The owner accepted the master's (b) on 2026-10-06:
      write it from the datasheet and FreeBSD's BSD-3 `sys/dev/ice`, safe
      mode with no DDP package, build-checked only and off the rustnic media
      until it has run on a device, after #71, and not before the fleet's own
      NICs work fully. No E810 in the fleet and no `stormnic-ice` repo yet.

- [x] **#73 — stormnic-mlx5, a Rust ConnectX-4/4 Lx/5/6/6 Dx/6 Lx UEFI
      driver. Done 2026-11-14:** stormnic-mlx5#1 passed on metal (C2NR0Q2,
      forge1, serial 14, 9d86045); `mlx5` added to the default
      `STORMNIC_DRIVERS`, so the nic-drivers golden carries it (pin d11b572,
      unchanged). Still open there: stormnic-mlx5#15 (ExitBootServices quiesce bounds, #219). Earlier: **Blocked on stormnic-mlx5#1 (2026-10-08, P3).** The owner (2026-10-07) had the repo created and **paused**, drivers at low priority; its first issue is P3, and this item is moved behind it. History: was waiting on the owner (2026-10-06)
      for the master to create `glennswest/stormnic-mlx5` (as for
      stormnic-virtio, #75). The issue's seven IDs are right in pci.ids;
      ConnectX-7 (1021) and BlueField (a2d2/a2d6/a2dc) share the interface.
      The test card is the R230's ConnectX-4 Lx (`15b3:1015`, nic 0/3). Its
      firmware's FlexBoot holds it, so verification also needs #106. QEMU
      emulates no ConnectX. This repo's side, once it binds: pin it in
      `build-nic-drivers.sh`.

- [ ] **#74 — stormnic-realtek, a Rust RTL8111/8168, 8125, 8126 UEFI
      driver (P3, owner). Blocked on stormnic-realtek#1 (2026-10-09, P3).**
      The owner (2026-10-07) had the repo created and **paused**, drivers at
      low priority; moved behind its first issue as #69–#73 were (#129).
      History: was waiting on the owner (2026-10-06, `needs-owner`).
      The repo doesn't exist. On #75 the owner agreed that the master creates
      each `stormnic-*` repo and registers it with its own session. Asked on
      #74: do the same for `glennswest/stormnic-realtek`, and which machine
      with a Realtek port to verify on. QEMU emulates only rtl8139, so no VM
      (OVMF, pvetest1/2) can bind it, and no registered test machine is known
      to have one. IDs checked in pci.ids: 8168, 8125, 8126 right; 8161, 8127
      and Killer 2600/3000/5000 are the same family. This repo's side, once
      the driver binds: pin it in `build-nic-drivers.sh` (nic-drivers golden,
      rustnic media).

- [x] **#68 — smoltcp (#56) on metal: the rest (P2). Closed 2026-10-06.**
      From the consoles stormcentral keeps
      (`/var/lib/stormcentral/console/`): **25G and two live links**: the
      R230 (C2NR0Q2), on every boot since 2026-10-03 (rustnic media, v0.14.0),
      opens four SNPs. nic 0/3 are the ConnectX-4 Lx 25G ports (`5c:06:22`,
      mlx5 in Linux), both `link UP`; nic 6/9 are the tg3 1G ports, down.
      nic 0 ranked first, `reached 192.168.31.202:9090`, claimed and attached,
      and nic 3 leased too. **stormnic SNP** (ixgbe, mlx4) and **a down NIC
      skipped** were seen on server3/server1 earlier. **`net::release`** now
      prints `net : N of M NIC(s) given back …` (033e85f),
      and `tests/net-ovmf.sh`'s fifth boot, `release`, falls through with the
      firmware's IPv4 stack on (plus a virtio-rng). The firmware's `UEFI
      PXEv4` on the same NIC then leased and started tcp4probe over TFTP.
      Released **v0.21.0** (96d72d0, built `--locked`). Goldens
      `golden-stormbootx-125a23abbe7b5a47` and
      `golden-stormbootx-rustnic-16d7fcd957f5c8ed`. **Not seen:** the MTU tiebreak between two live
      links (every firmware SNP here reports 1500), the 25G link-settle wait
      (the links were up at the first sample), and the release line on a
      metal fall-through.

- [ ] **#92 — promote the install-config-capable media (P1). Handed off
      2026-10-15: the promotion is the master's, after the freeze.**
      stormcentral#459 closed (3336e54): a promotion `--canary` needs a pve
      boot alone; to everyone, a pve VM and a machine that is not one, the
      canary blade's next clean install (its banner the golden's commit)
      being that evidence. pvetest1 boots v0.29.0's rustnic golden
      (`golden-stormbootx-rustnic-7b965157e7f6353b`) and passed an install
      with banner `stormbootx 0.29.0 (212a6b0)`. Saturday 2026-10-17 the
      master runs `stormcentral stormbootx promote … --booted pvetest1
      --canary <server1's MAC>`; server1's stick self-updates and installs;
      then the promotion again without `--canary`. That ends serial 1
      (v0.14.0, no install-config slot, no #54 withdraw) and #96's downgrade.
      Nothing in this repo changes for it; it closes when the promotion is
      published.

- [x] #14 — test containers (short/medium/long). **Closed 2026-10-09:
      the suites are glennswest/stormbootx-test v0.1.0** (stormcentral#601:
      a project's suites live in `<project>-test`). Its `test/`
      (Containerfile, build.sh, check.sh, `stormbootx_test.py`, requires.toml
      with every suite `privileged` for `/dev/kvm`) boots stormbootx under
      qemu + OVMF in the pod from media built from the commit under test,
      against in-pod stubs. Verified there with `sc-build test/check.sh`:
      short 2 pass / 2 skip (a291da0), medium 16/16 in 307 s, long 3 waves
      with no residue (ed10692). Left in that repo, not this one:
      stormbootx-test#4 (the first run through the runner, after
      stormcentral#657), #2 (the node's own engine, after stormcentral#133),
      #3 (the golden ISOs). Nothing goes in a `test/` here; `tests/*.sh`
      stay this repo's sc-build checks.

- [x] #15 — **universal boot (P0, owner 2026-09-27). Closed 2026-10-06**
      after 1dc7232: `tests/net-ovmf.sh`'s `newhost` boot (no name from DHCP
      or PTR, stub engine 19.4.0) claimed `boothost/default as
      52:54:00:12:34:56` with the MAC in the body, got the provisional
      `mac-525400123456`, printed `booting the default image as
      mac-525400123456`, attached, read 96 MiB and started the payload, which
      read `StormBootTag = mac-525400123456` and its host NQN. The `jitter`
      boot covers a default claim that names a known host (`stubhost`).
      sc-build of 1dc7232 passed the full suite. **Not seen:** a real default
      claim (forge 13.7.0, `boothost/default` a 404); the rest is
      stormcentral#29, stormblock#202, stormblock#204. History: **the
      stormbootx side was done 2026-09-27 (sc-build passing).** One ISO boots any machine with
      no tag: with no `tag =`, it claims `boothost/default` carrying
      `{"mac", "serial"}` and the engine (stormblock#200, on stormblock main
      after v19.3.0) gives it its own CoW clone as host `mac-<hex>`. The
      console says `booting the default image as mac-<hex>`, or `booting
      <name>'s image` once the MAC is an alias. Pieces: `src/universal.rs`
      (version gate strictly after 19.3.0; lowest usable MAC; the reply's
      `host`, tested against the engine's sorted-key reply),
      `tcp4::machine_mac`, `registry::{engine_version, claim_default}`, and
      step 2a/3 in `run()`. Older engines or an unreadable version claim the
      serial as before; the MAC is now #7's floor for a board with no
      serial. A #200 engine's 404 (no default) retries by serial, which
      can then only find an existing host. Host NQN = the engine's host name.
      **Still open on (none in this repo):**
      - a stormblock **golden** containing #200, and forge on it. #200 is
        released in **v19.4.0** (6af6ad3); its claim reply and
        `ClaimRequest` were re-read at that tag and match `universal.rs`'s
        tests, and 19.4.0 passes the gate. But the newest stormblock golden
        is `stormblock@e00a1b0`, 16 commits before v19.4.0, and forge ran
        **13.7.0** (`/api/v1/health`, re-checked 2026-09-27);
      - stormcentral#29 / stormipmi: something sets `boothost/default`;
      - stormblock#202, the `serial` hint, so a machine the
        engine already knows by serial (C2NR0Q2) keeps its host instead of
        becoming `mac-<hex>` — until then, alias its MAC to it (#199);
      - a metal check: two machines, one ISO, no tag, two clones.

- [x] #23 — **identity from DNS (P1, owner 2026-09-27). The stormbootx side
      is done (2026-09-27, sc-build passing).** With no `name =`/`tag =`, a
      machine claims `boothost/<first label of its DNS name>`: DHCP option
      12 (+15 for the console) from the lease of **the interface that reached
      the engine**, else the PTR of that address over **DNS/TCP** to the
      option-6 server (microdns answers over TCP; checked on g8 and g10).
      Then #15's default-by-MAC, then the serial; a 404 moves down the list.
      Pieces: `src/dnsname.rs` (core-only, 6 host tests on captured microdns
      replies), `dhcp4::reply_for`, `Tcp4Socket::interface`,
      `registry::claim_boothost` with `{mac, serial}` and a status on error,
      `network_name`/`ptr_lookup` and step 3b/3c in `run()`. **Still open on:**
      - ~~stormblock#204~~ (closed 2026-10-07, 758239d; forge 13.7.0 lacks it): an unknown name claimed with a known MAC/serial must
        reach (and name) that host, not mint a new one from the default.
        Until then, rename on the engine before the reservation's hostname
        reaches the machine (C2NR0Q2 → `stormblock1`, #199).
      - the issue's test on real machines: a microdns reservation `serverN`
        claims `boothost/serverN`, and two shared-serial MicroCloud nodes get
        different images. Not run: no VM or metal harness here (#14/#22).
        That `EFI_DHCP4.GetModeData` on a fresh child shows the platform's
        own lease is EDK2 behaviour; on AMI Aptio 4 a fresh child returned
        no reply (#23's comments), which is why 648e366 keeps its own lease's
        reply. Since #56 the reply is smoltcp's, kept per NIC. **#23 is
        closed**; stormblock#204 is the engine's.
      **2026-09-28:** server1's first boot (#26, ISO 97045e0) printed `name :
      none` and claimed the shared chassis serial. 648e366 is the fix: the
      reply of a lease stormbootx ran is kept, microdns gives no option 12 so
      the PTR is the path (`dns =` when the reply names no server), the NIC
      name maps to the machine (`server1a` → `server1`), and the chassis
      serial is rejected. sc-build of 648e366 passes (build, 7+7+6+7 host
      tests). **Next evidence is server1 booting an ISO of ≥ 648e366**
      (master's build, #26; its first attempt died on the iPXE step, #28),
      which should print `name : server1a names this NIC; the machine is
      server1` and claim `boothost/server1`. Forge still reports 13.7.0.

- [x] #11 — per-machine boot intent. **Closed 2026-10-06** after cebeac1:
      `tests/net-ovmf.sh`'s `intent` boot (the stub engine answers
      stormblock's `intent_body` for the MAC alias `525400123456`) printed
      `intent : local` and `no network boot: boot intent for 525400123456
      is \`local\`: nothing claimed`, made no claim POST and attached
      nothing; the `jitter` boot, told `install`, claimed and booted. sc-build
      of cebeac1 passed the full suite. **Not seen:** forge serving a real
      intent (still 13.7.0 on 2026-10-06), so on metal every read is a 404
      and every boot claims. That is forge's upgrade, not this repo.
      History: **the stormbootx half landed on
      2026-09-27** (`src/intent.rs`, `registry::boot_intent`, step 3a in
      `run()`). It reads `GET /api/v1/synonyms/boothost/<tag>/intent` before
      the claim. `local` falls through with no claim and no clone. `install`
      and `auto` claim as before. Every doubt (404, non-2xx, unreachable, no
      intent or an unknown one) reads as `auto`. It's verified by sc-build: the
      binary builds and `intent.rs`'s 7 host tests pass. **Still open on:**
      - **stormblock#148**: the engine route, the one-shot `install` → `local`
        reset, and carrying `install` in the claim reply for the initramfs.
        **Released in stormblock v20.0.0** (0e3c47b, tagged 2026-09-28);
        forge still on 13.7.0 (re-checked 2026-10-02). GET is open and resolves names and
        aliases through `host_of`; the reply is `{host, intent, updated_at}`
        (+`resolved_from`); PUT is admin; `POST …/installed {volume}` resets
        `install` → `local` (the node's OS sends it, not this binary); the
        claim reply carries `intent`. Until forge runs it every read is a
        404 and every boot is `auto`, exactly as before.
      - **Done 2026-09-28 (sc-build passing, intent 8/8):** the intent is
        read down the same name list the claim uses (DNS name → MAC →
        serial/tag; a stated tag alone), moving on only on a 404. A `local`
        set on a host the engine knows by its MAC was missed whenever the
        DNS name was not yet a host or alias (stormblock#204).
        `the_engines_own_reply` tests 0e3c47b's `intent_body` shape.
        **Left for the close:** forge on stormblock v20 (#148),
        then one metal boot with `local` set that prints `nothing claimed`.
      - ~~**#3**~~: done in v0.8.0, then overridden in v0.8.1 (owner,
        2026-09-30): `auto` claims, and the local-ESP rule runs only with
        `local_when_bootable = true`. stormcos#30's marker is not needed.
      - Not yet seen on metal: nothing can serve `local` until #148 lands.

- [x] #3 — **owner override, 2026-09-30 (later the same day): until
      intents work on forge v20 (stormblock#148), always claim.** `auto` and
      every doubt claim, as before v0.8.0; only `local` stays local. The
      local-ESP rule stays in the code, off by default:
      `local_when_bootable = true` in `stormboot.conf` turns it on (no media
      script writes it). Done in 2a32afb, released v0.8.1 (ab28481); sc-build
      clean, suites 9/7/6/7/12, espprobe PASS under OVMF. Goldens
      `golden-stormbootx-7d8b3de0e246002a` and
      `golden-stormbootx-rustnic-bc483f74f381eaad` supersede v0.8.0's.
- [x] #3 (the rest) — **answered 2026-09-30 (owner, via the master): built
      in 086c046, released v0.8.0 (d65157a). Closed 2026-09-30.** sc-build:
      no warnings, host suites 9/7/6/7/12 (`the_owners_rule`,
      `doubt_boots_a_bootable_disk_and_claims_on_a_bare_one`), and under
      OVMF espprobe's `local : ESP partition 1, FAT16, …` (`espboot::find`,
      what `auto` asks) agreed with the full read. Goldens
      `golden-stormbootx-4dad2bc3ecdd68bb` and
      `golden-stormbootx-rustnic-6cd745d27f0d0fbd`. **Not run:** `run()`'s
      step 3a itself (needs TCP4, which Fedora's OVMF lacks); the master's
      next metal boot shows `local : …`. Note C2NR0Q2's stale Windows SAS
      disk, if GPT, likely has a BOOTX64.EFI, and `auto` would boot it there: set `install`,
      or wipe that disk. Was: `install` claims; `local` boots the
      local disk; `auto`, a 404 or any other doubt boots the local disk only if
      a local, non-removable disk other than the boot media carries an ESP with
      `\EFI\BOOT\BOOTX64.EFI` (read with `esp.rs`, no network), else claims
      as today. Unreachable engine: local, as now. Also answers #31. Plan:
      1. `intent::decide(intent, local_bootable) -> Action` (core-only, host
         tests);
      2. `blockio::local_bootloader()`: every whole, present, non-removable
         disk except the one this image was loaded from, `espboot::find` on
         it (GPT → ESP → FAT → the file, not read);
      3. step 3a in `run()` probes only when the intent is `auto`;
      4. docs (README, intent.rs, main.rs), CHANGELOG, sc-build, golden.
      Earlier: **re-scoped by the owner on #19 (2026-09-29), then
      `needs-owner`.** No golden comparison, and a new golden never installs
      by itself. At every boot one question: was an install requested (the
      intent record, stormblock#148, in stormblock v20.0.0)? Yes → install;
      no → the local disk. stormcos#30's marker is no longer needed. **Open
      question (posted on #3, 2026-09-29):** what "no request" means for a
      machine with nothing bootable locally, and whether a 404/unknown
      MAC/forge on 13.7.0 counts as "no". Recommended: `auto` and every
      doubt boot local only if a local ESP carries `\EFI\BOOT\BOOTX64.EFI`
      (checked with `esp.rs`, no network), else claim as today. No code
      until answered. That answer also settles #31. The history below
      predates the re-scope.
      Previously: **blocked, re-checked 2026-09-24 (now P0).** Three
      things, none of them in this repo:
      1. ~~**stormblock#123**~~, closed 2026-09-24 in stormblock v16.2.0: the
         flow-over now lays an ESP (stormuefi) and kernel pallets, so an
         installed disk boots on its own. It has been verified under OVMF but
         not yet on metal.
      2. **stormcos#30** — nothing writes an installed marker yet, and its
         natural home is the ESP that #123 adds.
      3. **The compare key** — an owner decision, #19, see below.
         **Superseded: #19 was decided 2026-09-29 (no golden comparison;
         install only on request) and is closed.** Was, 2026-09-27: still
         unanswered, so no code. New
         since: on stormblock ≥ 17 the `GET boothost/<tag>` below needs a
         token (only the claim and `/api/v1/health` are open), so option 2
         also needs an engine change: e.g. the intended golden's key in the
         `…/intent` reply (stormblock#148). Recorded on #19. With #15 the
         key is read under the MAC-resolved name, not the serial.

      The owner's rule on #11 (2026-09-24) supersedes the issue's "different →
      reinstall": a node boots **local** unless there is a new golden **and**
      an install was requested. So #3 is the "is there a new golden?" half and
      #11 the "was it requested?" half; neither reinstalls on its own.
      **Superseded (history only):** #19's decision dropped the golden
      comparison, and the owner's 2026-09-28 reply on stormblock#148 wants a
      fresh clone on **every** network boot (#31, #32), so ending the
      per-boot clone is not a goal of #3 or #11.

      Found while re-checking: the intended golden is answerable **without a
      claim**. `GET /api/v1/synonyms/boothost/<tag>` returns the synonym's
      target volume, `version` and free-form `label` and mints nothing, where
      the issue's plan (attach, read `version_label` via
      `stormblock-pallet-format`) needs a claim — a fresh clone every boot,
      the churn #11 and stormblock#119 want gone. Using the GET means the
      marker has to carry the same key (e.g. the initramfs's
      `claimed_from.volume`), which is the contract stormcos#30 has to agree.
- [x] **#84 — arm64 boot media (`BOOTAA64.EFI`, storminstall#1) (P3).
      Built 2026-10-09; booted under AAVMF and closed 2026-11-20.** Owner's
      decision (2026-10-09, the master's recommendation): a separate
      **`stormbootx-arm64`** boot helper, its own golden, firmware drivers
      only (no arm64 rustnic), `"arch": "arm64"` in its manifest row.
      Done: 5a23953 (`entropy::ticks()`: TSC / CNTVCT_EL0 for the three TSC
      reads; the bootloader path per arch in `espboot`, `manifest`,
      `selfupdate`, `blockio`), 0d4810d (no aarch64 warning), a291da0
      (`build-boot-agent.sh --arch arm64`, PE machine checked;
      `build-golden.sh stormbootx-arm64`; `iso-layout.sh` `EFI_NAME`).
      sc-build of a291da0 (job 31563659b1, exit 0): the full x86 suite
      unchanged (net-ovmf, shells, repro, update-ovmf), all three binaries
      built for aarch64 with no warning (`PE32+ … ARM64`), an x86 binary
      refused by `--arch arm64` (`PE machine 0x8664`), the arm64 golden tree
      (`media/EFI/BOOT/BOOTAA64.EFI`, startup.nsh looking for it, no
      drivers) and its ISO `iso-layout` PASS. **Left, after
      stormcentral#604** (qemu-system-aarch64, AAVMF): boot the arm64 ISO
      under AAVMF against net-ovmf's stubs, then `component add
      stormbootx-arm64 --kind media` and its golden. The attached image's
      `BOOTAA64.EFI` (stormuefi on arm64) is not this repo's.
      **2026-11-20: stormcentral#604 closed** (template v0.3.5:
      `aarch64-unknown-uefi`, qemu-system-aarch64 10.2.2, edk2-aarch64).
      Done: `ARCH=arm64 tests/net-ovmf.sh` sources
      `tests/aavmf-boots.sh` after the stubs: the arm64 golden's ISO and
      `-disk` stick boot to `media : fw arm64` under AAVMF (virt, TCG), and
      the golden's binary on a test ISO claims from the stub engine,
      attaches the NVMe/TCP stub (payload: tcp4probe for aarch64 as
      `BOOTAA64.EFI`) and starts it. 2092806..09c964e (tcp4probe opens
      its own arch's bootloader; AAVMF's silent build, the DEBUG one's lines
      split ours on the PL011). Full sc-build of 09c964e (2499 s, exit 0):
      every x86 boot unchanged, then a64-golden and a64-stick 7 s each to
      `media : fw arm64`, a64-claim 11 s: lease, engine 19.4.0, default
      claim `stubhost`, RTC to 2031, attach, `96 MiB read in all` (87 MiB/s
      under TCG), `starting \EFI\BOOT\BOOTAA64.EFI`, tcp4probe reading
      StormBootTag/HostNqn/Engine/Clock and `BOOTAA64.EFI is 100663296
      bytes`. The components are already registered (#172). Real arm64
      hardware is #172's O6N.

- [x] **#17 — the old sbregistry `/v1/clones/claim` path sends no
      credential and speaks plain HTTP (P3). Closed 2026-10-08.** The
      path was compiled out (`USE_REGISTRY = false`) since the boothost claim
      replaced it, and the node registry goes to TLS with auth
      (stormcos#355): making it work would mean HTTPS with node-CA
      verification and a credential in firmware, for a path nothing runs.
      Removed instead, as DNS discovery was (#1): `registry::claim`/`existing`
      and `main.rs`'s `USE_REGISTRY`, `REGISTRY_*`, `GOLDEN`. Recoverable from
      history. fd7c370; sc-build: no warnings, the full suite (every boot
      claims `boothost/…` as before).

- [x] **#25 — mlxfec: a ConnectX-3 is a ConnectX with no FEC, not
      "unknown" (P3). Closed 2026-10-08.** server1 printed `15b3:1003
      not a ConnectX physical function this code knows — skipped` then `no
      ConnectX on the bus`. `src/connectx.rs` (core-only): ids with FEC (was
      `mlxfec::KNOWN`), ConnectX-3/-3 Pro (1003/1007) without, and "no
      ConnectX" only when no Mellanox function was seen. QEMU emulates no
      ConnectX and can't fake a 15b3 id, so the ConnectX-3 line is host-tested
      and the metal line is the next blade boot. 3be647a. sc-build: no
      warnings, full suite, connectx 4/4; OVMF (no Mellanox) still printed
      `no ConnectX on the bus` and no `no FEC to report`. **Not run:** an X9
      blade, which should print `05:00.0  ConnectX-3 (15b3:1003): no FEC to
      report (10/40G, no RS-FEC)` and no "no ConnectX" line.

- [x] **#4 (the registration half) — the firmware inventory with the
      claim (P3). Closed 2026-10-08.** Unblocked: stormblock#177
      (closed 2026-10-08, golden-stormblock-d9aa620422e3) keeps the claim
      body's `inventory` as given, a JSON object of at most 16 KiB, in the
      host's last-claim record, and drops it (never the claim) otherwise.
      Scope is the owner's #20 option 2: firmware MACs and which driver bound
      each NIC, storage controllers and disks UEFI sees; CPU and memory too
      when there is no BMC (no SMBIOS Type 38/42). `src/inventory.rs`
      (core-only: SMBIOS parse, JSON, 15 KiB budget, host tests),
      `src/hardware.rs` (collection, once, at the first claim, before
      `blockio::publish`), `registry::hints`. net-ovmf's shipped boot
      requires it in the stub's claim log, and the stub checks it is an
      object within 16 KiB as the engine does. 80dc3a8. sc-build: no
      warnings, full suite, inventory 6/6; shipped claim (512 bytes) carried
      the virtio NIC under `Virtio Network Driver`, q35's AHCI (`Sata
      Controller Init Driver`), the CD as `medium`, CPU and `memory 1024 MB
      / 1 DIMM`, kept by the stub's engine rule; virtio boots
      `stormnic-virtio.efi`, `media_driver: true`; noesp listed the local
      virtio-scsi controller and disk and not the attached namespace. **Not
      run:** a real engine storing it (golden-stormblock-d9aa620422e3 on
      forge), a machine with a BMC (Type 38), metal.

- [x] #2 — self-update of the boot media (P3). **Closed, superseded by #83
      (v0.13.0).** stormbootx has no golden and
      nothing publishes `stormbootx.efi`, so there is not yet an artifact for a
      controlled digest to name. SHA-256 is done; what is left is
      gated on #4, because updating to "whatever was on the last image
      attached" is exactly the uncontrolled update this must not become. The
      next piece that needs no one else is hashing a file through
      `EFI_FILE_PROTOCOL` a buffer at a time — the streaming API is already
      shaped for it.
