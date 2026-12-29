//! stormbootx — a UEFI NVMe/TCP boot extension.
//!
//! Boots a machine from an image that lives on the storage engine (stormblock,
//! forge), with no kernel, no initramfs and no local media beyond the binary
//! itself. The sequence is:
//!
//!   identity (conf or SMBIOS, then MAC)  ->  boot intent  ->  claim  ->  clock (NTP, #77)
//!     ->  attach nvme-tcp://  ->  publish EFI_BLOCK_IO_PROTOCOL  ->  chain-load its BOOTX64.EFI
//!
//! The claim is `boothost/<tag>` for a tag the media states, and otherwise
//! `boothost/default` carrying the machine's MAC (#15, `universal.rs`): one
//! boot medium for every machine, each getting a clone of its own. An engine
//! too old for that is claimed by SMBIOS serial, as before.
//!
//! *Which* image a machine boots is a fleet decision, and it lives next to the
//! images rather than on the media or in DHCP: a `boothost/<service tag>`
//! synonym on the storage engine. An intent beside it (`install`, `local` or
//! `auto`, see `intent.rs`) is read first: `local` falls through to the disk
//! without claiming anything. `auto` and every doubt claim; with
//! `local_when_bootable = true` on the media they fall through instead when a
//! local disk carries an ESP with a bootloader (#3, off by default). One request returns a copy-on-write clone of
//! the golden that machine is assigned *and* the address, NQN and NSID that
//! reach it. Moving a box to a new version is a PUT on its name.
//!
//! Once BlockIO is installed the firmware's own drivers read the GPT and mount
//! the ESP, and this binary then loads `\EFI\BOOT\BOOTX64.EFI` from that ESP
//! and starts it — on a stormcos image, stormuefi. It does not hand back to
//! the boot manager: a disk that appears mid-boot-option is not in
//! `BootOrder`, so the manager would never boot it (see `blockio::boot_attached`).
//!
//! Identity used to be the **service tag** alone, on the reasoning that NICs
//! get swapped and the service tag is the chassis. Serials turned out not to
//! be unique (seven Supermicro MicroCloud nodes share one), so a machine
//! nothing has named is now known to the engine by its MAC until it is given
//! a name there; the engine keeps the MAC and a unique serial as aliases of
//! that name (stormblock#199/#200), which is what survives a NIC swap.
//!
//! Deliberately not used: EFI_HTTP (a driver stack firmware may not carry, when
//! one HTTP request over the TCP we already carry is a hundred lines), and PXE
//! or TFTP anywhere at all.
//!
//! **Nothing in here is fatal.** Every failure — no service tag, no TCP stack,
//! no engine, no portal, a target that refuses the connection — ends in the
//! same place: the firmware moves on to the local disk and the machine boots
//! what it already has. A boot path that needs the network in order to boot
//! *without* the network turns one provisioning outage into a fleet outage,
//! because every machine that reboots for any reason during it stays down. See
//! `fall_through`.

#![cfg_attr(not(test), no_main)]
#![cfg_attr(target_os = "uefi", no_std)]

extern crate alloc;

mod api;
mod blockio;
// Shared with stormbootx-launch and stormbootx-stick (#229); each uses part.
#[allow(dead_code)]
mod bootrec;
mod clock;
mod command;
mod config;
mod pcibus;
mod distmedia;
mod dnsname;
mod drivers;
mod entropy;
mod esp;
mod espboot;
mod espfs;
mod handoff;
mod handoffguard;
mod hardware;
mod installconf;
mod installed;
mod localinstall;
mod intent;
mod inventory;
mod lastlog;
mod logwire;
mod manifest;
mod net;
mod netlog;
mod nvme;
mod profile;
mod registry;
mod selfupdate;
mod shell;
mod snpwatch;
mod ui;
mod sha256;
mod smbios;
mod sntp;
#[cfg(target_arch = "x86_64")]
mod spcr;
mod universal;
mod wipe;

use alloc::format;
use alloc::string::{String, ToString};
use alloc::vec::Vec;

use uefi::prelude::*;


/// The floor: what to attach when the config file says nothing.
///
/// `nqn` and `nsid` are the fallback for a claim that cannot be reached, not
/// the intended image — which image this machine boots is a `boothost/<service
/// tag>` synonym on the engine, and nothing on the media names it.
const DEFAULTS: config::Defaults = config::Defaults {
    portal: [192, 168, 31, 202], // forge.g16.lo, eth1 (MTU 9000)
    port: 4420,
    nqn: "nqn.2026-09.lo.g16:stormcos",
    nsid: 2, // drives[1] = stormcos-sno-10.21.img
    api_port: 9090, // the engine API on the same host as the portal
    boot_port: 9089, // its plain boot-only port, asked first (#183, stormblock#524)
};

fn banner(line: &str) {
    uefi::println!("{line}");
}

/// Identify the build, always. Four separate boots during hardware bring-up
/// were spent reading output from three *different* stale sticks in the same
/// machine, each looking plausible, because nothing on the console said
/// which binary was talking. A version and a commit cost one line.
fn identify() {
    banner("");
    match option_env!("STORMBOOTX_BUILD") {
        Some(b) => uefi::println!(
            "stormbootx {} ({b}) — NVMe/TCP boot extension",
            env!("CARGO_PKG_VERSION")
        ),
        None => uefi::println!(
            "stormbootx {} (unstamped build) — NVMe/TCP boot extension",
            env!("CARGO_PKG_VERSION")
        ),
    }
    banner("============================================================");
}

/// Why `run` stopped short of the chain-load.
enum Stop {
    /// A failure: the hold (#167), then the fall-through.
    Failed(String),
    /// Nothing failed: the local disk is what was asked for (the intent, a
    /// command).
    Local(String),
    /// A command said hold.
    Hold(String),
    /// A command said boot again, claiming as it says.
    Retry(api::Claim),
}

impl From<String> for Stop {
    fn from(s: String) -> Self {
        Stop::Failed(s)
    }
}

impl From<&str> for Stop {
    fn from(s: &str) -> Self {
        Stop::Failed(String::from(s))
    }
}

/// What a command taken at one of the boot's fixed points means here
/// (#167): `Ok` goes on, claiming as it says.
fn after_command(next: api::Next) -> Result<api::Claim, Stop> {
    match next {
        api::Next::Go => Ok(api::Claim::Intent),
        api::Next::Install => Ok(api::Claim::Install),
        api::Next::Maint => Ok(api::Claim::Maint),
        api::Next::Local => Err(Stop::Local(String::from("a command said local: nothing claimed"))),
        api::Next::Retry => Err(Stop::Retry(api::Claim::Intent)),
        api::Next::Hold => Err(Stop::Hold(String::from("a command said hold"))),
    }
}

/// One boot from the media to the chain-load. `pass` counts the boots a hold
/// started again (#167): the media's NIC drivers, the
/// self-update and the install-config hand-down run on the first only.
/// `ask` is what a command said to claim: this machine's image whatever the
/// intent says, or the maintenance image.
fn run(pass: u32, ask: api::Claim) -> Result<(), Stop> {
    let first = pass == 0;
    api::phase("booting", if first { "" } else { "again, after a hold" });
    // A disk an earlier start published and left behind (#54): its BlockIO
    // points into an unloaded image.
    match blockio::stale() {
        0 => {}
        n => uefi::println!("blockio     : {n} handle(s) an earlier start published are still installed"),
    }
    // Two media goldens share a commit and differ in their NIC drivers (#45):
    // the stamp above cannot tell them apart, this line does.
    if let Some(m) = config::stated_media() {
        uefi::println!("media       : {m}");
    }
    // UEFI HTTP boot (#172: the Orion O6N, whose PXE never sends TFTP): the
    // firmware downloaded the medium's ISO and mounted it in memory.
    if first && config::boot_from_ram_disk() {
        uefi::println!("media       : a RAM disk (UEFI HTTP boot): the downloaded image, gone at reset");
    }
    // Who reads the attached image's ESP (#37), read here with the rest of the
    // media, not after the attach: once an image is attached, the boot opens
    // nothing on the media again, as before #37 (#46).
    let esp_reader = config::esp_reader();
    if esp_reader != config::EspReader::Auto {
        uefi::println!("esp         : {esp_reader:?} only (esp = in {})", config::file_of(&["esp"]));
    }
    // Reads in flight on the attached image (#100), read here for the same
    // reason.
    let nvme_depth = config::stated_nvme_depth();
    // Whether `auto` may boot a bootable local disk (#3). Off unless the media
    // says so: until intents work on forge, every boot claims (owner,
    // 2026-09-30).
    let local_when_bootable = config::local_when_bootable();
    if local_when_bootable {
        uefi::println!("local       : auto boots a bootable local disk (local_when_bootable in {})", config::file_of(&["local_when_bootable"]));
    }

    // The node's first-boot input (#79), handed down whatever this boot does
    // next: it lives on the media, which nothing opens after the attach.
    if first {
        handoff::set_install_config();
        // Kept for the fresh install's wipe (#262), read after the claim.
        let _ = config::install_config_text();
    }

    // 1. Who am I? No network, no configuration, no BMC.
    // A stated tag wins. Discovery is a convenience for a machine nobody has
    // told; one that has been told should not have its answer second-guessed,
    // and stating one is the only way to bench-test a box as another host or
    // to name a board whose SMBIOS serial is a placeholder shared by every
    // board of its model.
    //
    // No stated tag and no usable serial is no longer the end: the MAC, read
    // once the network stack exists (step 2a), identifies the machine.
    let stated = config::stated_tag();
    let serial = match &stated {
        Some(t) => {
            uefi::println!("service tag : {t}  (stated in {})", config::file_of(&["name", "tag"]));
            netlog::name(t, netlog::Rank::Named);
            api::name(t);
            None
        }
        None => match smbios::identity(None) {
            Some(id) => {
                uefi::println!("service tag : {}  ({})", id.value(), id.source());
                api::name(id.value());
                Some(id.value().to_string())
            }
            None => {
                uefi::println!(
                    "service tag : none  (no usable SMBIOS serial; the MAC will identify it)"
                );
                None
            }
        },
    };
    if let Some(model) = smbios::model() {
        // Printed because whether a platform carries the TCP/IP driver stack is
        // a per-model fact, not a per-machine one. A console line naming the
        // model is what makes that something to write down once.
        uefi::println!("model       : {model}");
    }

    // 1b. No FEC here (#202; the owner, 2026-11-14: "Stormbootx calls the
    //     driver, the driver resposible for the nic getting up - speed and
    //     fec"). stormbootx chooses which driver binds a NIC
    //     (by PCI ID, `drivers::take_over`) and knows nothing else about the card.
    //     The FEC pin (#186), its API (#203) and `mlxfec`'s NV writes are gone.
    ui::machine(&format!(
        "{}   serial {}",
        smbios::model().unwrap_or_else(|| String::from("unknown machine")),
        stated.as_deref().or(serial.as_deref()).unwrap_or("none")
    ));
    ui::step(ui::Step::Nic, "NIC drivers and links");

    // 1c. NIC drivers the media carries (#26). A platform can have the whole
    //     upper stack and no UEFI driver for its own NICs (the Supermicro X9
    //     blades), and then there is no SNP for TCP4 to sit on. The platform's
    //     drivers bind first; a media driver only takes a NIC nothing else did.
    //     Media with none (`media : fw`, #52) leave every NIC to the
    //     firmware's own drivers, and the console says so.
    let loaded = if first { drivers::load_from_media() } else { Vec::new() };
    profile::mark("drivers");
    lastlog::save();
    if first && loaded.is_empty() {
        uefi::println!("drivers     : none on the media; the firmware's own NIC drivers");
    } else if first {
        let ok = loaded.iter().filter(|l| l.result.is_ok()).count();
        uefi::println!("drivers     : {ok} of {} started from {}", loaded.len(), drivers::DRIVERS_DIR);
        for l in loaded.iter().filter(|l| l.result.is_err()) {
            uefi::println!("    not started: {}", l.name);
        }
    }

    // 2. The network: stormbootx's own TCP/IP (smoltcp) on every NIC's SNP
    //    (#56). The firmware's TCP4 is never used: it is optional, off in
    //    setup on some machines, and missing on server3 even with a NIC
    //    driver loaded. All this needs is a NIC driver, the firmware's or one
    //    from the media (step 1c).
    let up = net::up(config::stated_rng())?;
    profile::mark("nics");
    uefi::println!("tcp4        : smoltcp over SNP ({})", up.nics);
    if up.waited_ms > 0 {
        uefi::println!("              (the first SNP appeared after {} ms; the platform was not ready)", up.waited_ms);
    }
    if up.shared > 0 {
        uefi::println!(
            "              {} NIC(s) shared with the firmware's own stack (it would not let go)",
            up.shared
        );
    }
    uefi::println!("rng         : {}  ({})", up.rng.name(), up.rng.detail());
    lastlog::save();

    // 2a. The machine's MAC: its identity to the engine when the media names
    //     none (#15). Read now because the NICs a platform left unbound only
    //     exist after `net::up`.
    let mac = net::machine_mac();
    let mac_colon = mac.map(|(m, _)| String::from_utf8_lossy(&universal::mac_colon(&m)).into_owned());
    match (&mac_colon, mac) {
        (Some(c), Some((_, n))) => uefi::println!("mac         : {c}  (lowest of {n} NIC(s))"),
        _ => uefi::println!("mac         : none usable"),
    }
    if let Some((m, _)) = mac {
        let p = universal::provisional_name(&m);
        netlog::name(core::str::from_utf8(&p).unwrap_or(""), netlog::Rank::Mac);
        api::name(core::str::from_utf8(&p).unwrap_or(""));
    }
    {
        let nics = net::nic_summary();
        let up = nics.iter().filter(|n| n.2).count();
        let first = nics.iter().find(|n| n.2).or(nics.first());
        let detail = match first {
            Some((h, m, _, _)) => format!(
                "{} {m}{}",
                snpwatch::driver_of(*h).unwrap_or_else(|| String::from("?")),
                if nics.len() > 1 { format!("  ({up} of {} with link)", nics.len()) } else { String::new() }
            ),
            None => String::from("none"),
        };
        ui::done(ui::Step::Nic, &detail);
    }
    if !net::leased() {
        ui::step(ui::Step::Dhcp, "waiting for a lease");
    }

    // 2c. The medium updates itself (#83): ask stormcentral for the current
    //     release of this medium's golden and, if it is newer and its signed
    //     manifest verifies, write it to the medium and restart into it.
    //     Read-only media, `update = off` and every failure go on booting.
    if first {
        selfupdate::check(mac_colon.as_deref());
    }

    // What an older engine is asked for, and what the host NQN falls back to:
    // the stated tag, else the SMBIOS serial, else the MAC (#7's floor).
    let tag = match (&stated, &serial) {
        (Some(t), _) | (None, Some(t)) => t.clone(),
        (None, None) => smbios::identity(mac_colon.as_deref())
            .map(|id| id.value().to_string())
            .ok_or(
                "no usable identity: no stated tag, the SMBIOS system, baseboard and chassis \
                 serials are all empty or a shared placeholder, and no NIC has a usable MAC. \
                 State one with `tag = <id>` in \\stormboot\\stormboot.conf",
            )?,
    };

    // 3. What should I boot?
    // The DNS name the network gives this machine (#23): full name, the host
    // label the engine knows it by, and where it came from. Set in step 3b.
    let mut dns: Option<(String, String, &'static str)> = None;

    // The name the claim was made on, as the engine knows it (#76): the
    // reply's host when it named one, else the name claimed. `None` when
    // nothing was claimed.
    // A fresh install (#262): the drives the install takes are wiped after
    // the claim and before the image's bootloader. Set from the intent.
    let mut fresh = false;
    // An install somebody asked for (the intent, a command, `maint`): the
    // image is started whatever the disks have (#291).
    let mut install_asked = false;
    let (attach, claimed_name) = {
        // Where to attach: the config file, else the compiled floor. Nothing
        // on the network is asked for this — the portal is an appliance
        // address, and the question worth asking is answered below.
        let mut cfg = config::resolve(&DEFAULTS);
        uefi::println!("target      : {}", cfg.source);
        if !cfg.fallback {
            uefi::println!("fallback    : none (a claim that finds nothing falls through to the local disk)");
        }

        // Resolution says *where*; the claim says *which*. Which image this
        // machine runs is a fleet decision that lives next to the images, as a
        // `boothost/<service tag>` synonym — so moving this box to a new
        // version is a PUT on its name rather than a visit to the machine, and
        // nothing on the media has to change. The engine's API is the same host
        // as the portal: one serves the bytes, the other says which bytes.
        //
        // Falling back rather than failing is the rule here, unless the media
        // says `fallback = none` (the goldens, #36): then a machine with no
        // synonym yet, or an engine that is down, falls through to the local
        // disk instead of attaching a namespace nobody assigned it.
        let mut engine_answered = false;
        // A command said `maint` (#167): the maintenance image, claimed down
        // the same names with `"image":"maint"` (stormblock#497), and never
        // the media's fallback.
        let mut maint = false;
        let claimed = if cfg.claim {
            let [a, b, c, d] = cfg.portal;

            // The engine's version first. It is the first request of the boot,
            // so it is also what brings the network up, and it says which
            // interface reached the engine: the one whose lease names the
            // machine (#23). Universal boot (#15) needs an engine that gives
            // each machine claiming the default a clone of its own; one from
            // before stormblock#200 would give them all one, so anything but
            // a version after 19.3.0 is "no".
            //
            // That read also picks the port (#183): the boot port, else
            // `api_port`, for every request of this boot. The initramfs is told
            // which answered, since it claims from the same place.
            //
            // 3a. This machine's own forge (#271): a DHCP reservation may
            //     name it in option 17 as `stormboot://a.b.c.d`, and then it
            //     is the engine and the NVMe/TCP portal for the whole boot.
            //     Without one, the medium's forge, the default. A choice that
            //     is made and does not work stops here: never a claim from
            //     the medium's forge instead.
            let medium_portal = cfg.portal;
            let engine = match choose_portal(&mut cfg) {
                Err(why) => {
                    ui::fail(ui::Step::Engine, &why);
                    return Err(Stop::Failed(why));
                }
                Ok(Portal::NoLease(e)) => {
                    ui::step(ui::Step::Engine, &format!("{a}.{b}.{c}.{d}"));
                    registry::Engine {
                        port: cfg.api_port,
                        host: format!("{a}.{b}.{c}.{d}:{}", cfg.api_port),
                        version: Err(e),
                        iface: None,
                    }
                }
                Ok(_) if dnsname::is_own_address(cfg.portal, &net::addresses()) => {
                    profile::mark("lease");
                    // A command the API took is done first, as at the
                    // checkpoint this boot never reaches (#167).
                    after_command(api::checkpoint(false))?;
                    return Err(own_forge(cfg.portal, stated.as_deref()));
                }
                Ok(how) => {
                    let explicit = how == Portal::Dhcp;
                    let [a, b, c, d] = cfg.portal;
                    ui::step(ui::Step::Engine, &format!("{a}.{b}.{c}.{d}"));
                    let e = registry::find_engine(cfg.portal, cfg.boot_port, cfg.api_port);
                    if explicit {
                        check_chosen_portal(&cfg, medium_portal, &e.version)?;
                    }
                    e
                }
            };
            let registry::Engine { port: engine_port, host, version, iface } = engine;
            if version.is_ok() {
                handoff::set_engine(&host);
            }
            profile::mark("lease+engine");
            engine_answered = version.is_ok();
            match &version {
                Ok(v) => ui::done(ui::Step::Engine, &format!("stormblock {v} at {host}")),
                Err(e) => {
                    if !net::leased() {
                        ui::fail(ui::Step::Dhcp, "no lease");
                    }
                    ui::fail(ui::Step::Engine, e)
                }
            }
            let default_mac = if stated.is_none() { mac.map(|(m, _)| m).zip(mac_colon.clone()) } else { None };
            let universal = match &version {
                Ok(v) if universal::supports_default_claim(v) => {
                    uefi::println!("engine      : stormblock {v}  (universal boot)");
                    default_mac.is_some()
                }
                Ok(v) => {
                    uefi::println!("engine      : stormblock {v}  (before universal boot)");
                    false
                }
                Err(e) => {
                    uefi::println!("engine      : version unknown ({e})");
                    false
                }
            };

            // 3b. The machine's DNS name, when the media states none (#23):
            //     DHCP option 12 on the interface that reached the engine,
            //     else the PTR of its address. The engine knows hosts by the
            //     first label. No name is not a failure; the MAC and the
            //     serial are still there.
            if stated.is_none() {
                if iface.is_none() {
                    uefi::println!("name        : the engine's interface is unknown, so no lease to read");
                }
                dns = iface.and_then(|i| network_name(&i));
                profile::mark("name");
                match &dns {
                    Some((full, h, from)) => {
                        ui::name(h);
                        netlog::name(h, netlog::Rank::Named);
                        api::name(h);
                        uefi::println!("name        : {full}  (from {from})")
                    }
                    None => uefi::println!("name        : none from DHCP or reverse DNS"),
                }
            }
            let dns_host = dns.as_ref().map(|(_, h, _)| h.clone());

            // The log so far goes out now that a lease and a name are known
            // (#162): a boot that hangs from here on has left its lines.
            netlog::flush();

            // The names the intent is read under, in the order the claim
            // below tries them: a stated tag alone; else the DNS name, the MAC
            // as twelve hex digits (which the engine resolves as an alias to
            // whatever the machine is called now), then the tag when the claim
            // would reach it. The engine resolves every one through the same
            // host table, so the first that is not a 404 is the machine's: a
            // DNS name the engine does not know yet (stormblock#204) must not
            // hide a `local` set on the host it knows by MAC. A claim that
            // goes on past that name reads the intent again where it lands
            // (#265, `says_local` below): the engine can hold two hosts.
            let mut intent_keys: Vec<String> = Vec::new();
            if stated.is_some() {
                intent_keys.push(tag.clone());
            } else {
                intent_keys.extend(dns_host.clone());
                let by_mac = default_mac.as_ref().filter(|_| universal);
                if let Some((m, _)) = by_mac {
                    intent_keys.push(
                        String::from_utf8_lossy(&universal::provisional_name(m)[4..]).into_owned(),
                    );
                }
                if by_mac.is_none() || serial.is_some() {
                    intent_keys.push(tag.clone());
                }
            }
            let mut seen: Vec<String> = Vec::new();
            intent_keys.retain(|k| {
                let new = !seen.iter().any(|s| s.eq_ignore_ascii_case(k));
                seen.push(k.clone());
                new
            });

            // 3a. What has this machine been told to do? Read before the
            //     claim, because the claim mints a clone and `local` is there so
            //     that nothing is minted. Every doubt reads as `auto`, which
            //     claims (or, with `local_when_bootable`, boots a bootable
            //     local disk; see intent.rs).
            //     Only a 404 moves on to the next name; any other answer is
            //     this machine's.
            ui::step(ui::Step::Intent, "");
            // Every name the intent was read under, for the claim below (#265).
            let mut asked: Vec<String> = Vec::new();
            let (intent_key, reply) = {
                let last = intent_keys.len().saturating_sub(1);
                let mut found = None;
                for (i, key) in intent_keys.iter().enumerate() {
                    asked.push(key.clone());
                    let r = registry::boot_intent(cfg.portal, engine_port, &host, key);
                    let not_found = matches!(&r, Ok((s, b)) if intent::from_reply(*s, b) == intent::Reply::NotFound);
                    if not_found && i < last {
                        uefi::println!("intent      : none under {key}");
                        continue;
                    }
                    found = Some((key.clone(), r));
                    break;
                }
                found.unwrap_or_else(|| (tag.clone(), Err("no name to ask under".to_string())))
            };
            let said = match &reply {
                Ok((status, body)) => intent::from_reply(*status, body),
                Err(_) => intent::Reply::Status(0),
            };
            let mut chosen = said.intent();
            profile::mark("intent");
            match (&reply, said) {
                (_, intent::Reply::Stated(i)) => {
                    uefi::println!("intent      : {}", i.name())
                }
                (_, intent::Reply::NotFound) => uefi::println!(
                    "intent      : auto  (the engine has none for {intent_key}, or no intent route)"
                ),
                (Err(e), _) => {
                    uefi::println!("intent      : auto  (could not ask the engine: {e})")
                }
                (_, intent::Reply::Status(code)) => {
                    uefi::println!("intent      : auto  (the engine answered HTTP {code})")
                }
                (_, intent::Reply::Unreadable(Some(v))) => {
                    uefi::println!("intent      : auto  (unrecognised intent \"{v}\")")
                }
                (_, intent::Reply::Unreadable(None)) => {
                    uefi::println!("intent      : auto  (the reply stated no intent)")
                }
            }
            // The host the intent answered for is one of this machine's names,
            // as the claim reply's is: a MAC alias of `server7` is server7,
            // and the record's commands are signed for that name (#167).
            if let Ok((200..=299, body)) = &reply {
                if let Some(h) = command::json_str(body, "host") {
                    if universal::handoff_value_ok(&h) {
                        api::name(&h);
                    }
                }
            }
            // A command for this machine (#167): one the API took, else the
            // engine's record under the name the intent answered for.
            api::engine(cfg.portal, engine_port, &host, &intent_key);
            let told = match ask {
                api::Claim::Intent => after_command(api::checkpoint(true))?,
                a => a,
            };
            match told {
                api::Claim::Intent => {}
                // A command's install keeps the engine's fresh: both install.
                api::Claim::Install if chosen.installs() => {}
                api::Claim::Install => {
                    uefi::println!("intent      : install  (a command said so; the engine's is {})", chosen.name());
                    chosen = intent::Intent::Install;
                }
                api::Claim::Maint => {
                    uefi::println!(
                        "intent      : maint  (a command said so; the engine's is {}): the maintenance image",
                        chosen.name()
                    );
                    chosen = intent::Intent::Install;
                    maint = true;
                }
            }
            // `wipe: fresh` in the media's install-config.yaml makes an
            // install a fresh one (#262). Never the maintenance image's boot.
            if chosen == intent::Intent::Install
                && !maint
                && config::install_config_text().is_some_and(|c| wipe::wipe_word(c) == wipe::Wipe::Fresh)
            {
                uefi::println!("intent      : fresh  (install, and wipe: fresh in {})", installconf::PATH);
                chosen = intent::Intent::Fresh;
            }
            fresh = chosen.wipes() && !maint;
            install_asked = chosen.installs();
            let image = maint.then_some("maint");
            // With `local_when_bootable = true` only, `auto` and every doubt
            // boot the local disk when one can boot (#3). Off by default: the
            // owner's override of 2026-09-30 is that every boot claims until
            // intents work on forge. Only `auto` looks: `install` claims over
            // whatever is there, and `local` does not care.
            let local_bootable = local_when_bootable
                && chosen.asks_the_disk()
                && match blockio::local_bootloader() {
                    Ok(found) => {
                        uefi::println!("local       : {found}");
                        true
                    }
                    Err(why) => {
                        uefi::println!("local       : nothing to boot ({why}); claiming");
                        false
                    }
                };
            ui::done(ui::Step::Intent, &format!("{}  (under {intent_key})", chosen.name()));
            if chosen.installs() {
                ui::installing();
            }
            if intent::decide(chosen, local_bootable) == intent::Action::Local {
                ui::skip(ui::Step::Claim, "nothing claimed: the intent is local");
                ui::skip(ui::Step::Image, "");
                ui::skip(ui::Step::Handoff, "");
                // The engine answered: a medium on trial (#83) has reached it.
                if matches!(said, intent::Reply::Stated(_)) {
                    selfupdate::mark_good("the engine's intent is local");
                }
                // The local disk's Linux gets the name only when stormbootx
                // named the machine anyway (a stated tag, a DNS name), never
                // a serial or MAC guess (#76).
                handoff::set_tag(stated.as_deref().or(dns_host.as_deref()));
                return Err(Stop::Local(if local_bootable {
                    format!(
                        "boot intent for {intent_key} is `{}` and a local disk can boot: nothing claimed",
                        chosen.name()
                    )
                } else {
                    format!("boot intent for {intent_key} is `{}`: nothing claimed", chosen.name())
                }));
            }

            // 3c. Claim, best name first. A 404 means "not under this name",
            //     so the next one is tried; anything else falls back to the
            //     resolved target rather than guessing at another identity.
            ui::step(ui::Step::Claim, "");
            let what = if maint { "  (the maintenance image)" } else { "" };
            // A claim that moves on to a name the intent was not read under
            // reads that record's intent first (#265). The engine can hold
            // two hosts for one machine: C2NR0Q2's reverse-DNS name
            // `stormblock1` answered `auto` and had no image, and the tag's
            // record, `local`, was claimed without being asked. Only for an
            // `auto` nobody overrode: a command's install or maint, and the
            // engine's install, claim whatever the record says.
            let ask_again = chosen == intent::Intent::Auto && told == api::Claim::Intent && !maint;
            let local_under: core::cell::RefCell<Option<String>> = core::cell::RefCell::new(None);
            let says_local = |name: &str| -> bool {
                if !ask_again || asked.iter().any(|k| k.eq_ignore_ascii_case(name)) {
                    return false;
                }
                let r = registry::boot_intent(cfg.portal, engine_port, &host, name);
                match &r {
                    Ok((status, body)) => match intent::from_reply(*status, body) {
                        intent::Reply::Stated(intent::Intent::Local) => {
                            uefi::println!(
                                "intent      : local under {name}, the record this claim reaches \
                                 ({intent_key} said auto): nothing claimed"
                            );
                            *local_under.borrow_mut() = Some(name.to_string());
                            true
                        }
                        intent::Reply::Stated(i) => {
                            uefi::println!("intent      : {} under {name}, the record this claim reaches", i.name());
                            false
                        }
                        _ => false,
                    },
                    Err(_) => false,
                }
            };
            let claim_as = |name: &str, hints: bool| {
                uefi::println!("claim       : {}/{name} at {host}{what}", registry::BOOTHOST_NS);
                let (m, s) = if hints { (mac_colon.as_deref(), serial.as_deref()) } else { (None, None) };
                registry::claim_boothost(cfg.portal, engine_port, &host, name, m, s, image)
            };
            let claimed_ok = |a: registry::Attach, name: &str| {
                match (&a.host, a.maint) {
                    (Some(h), true) => uefi::println!("  claimed {h}'s clone of the maintenance image"),
                    (None, true) => uefi::println!("  claimed this machine's clone of the maintenance image"),
                    (Some(h), false) => uefi::println!("  claimed a clone of {h}'s image"),
                    (None, false) => uefi::println!("  claimed a clone of this machine's image"),
                }
                Some((a, name.to_string()))
            };
            let give_up = |e: &str| -> Option<(registry::Attach, String)> {
                uefi::println!("  {e}");
                if !maint {
                    uefi::println!("  falling back to the resolved target");
                }
                None
            };
            let by_tag = || {
                if says_local(&tag) {
                    return None;
                }
                match claim_as(&tag, false) {
                    Ok(a) => claimed_ok(a, &tag),
                    Err((_, e)) => give_up(&e),
                }
            };

            // A stated tag is the answer, and the only one tried.
            let got = if stated.is_some() {
                by_tag()
            } else {
                let by_name = match &dns_host {
                    Some(h) => match claim_as(h, true) {
                        Ok(a) => Ok(claimed_ok(a, h)),
                        Err((404, e)) => {
                            uefi::println!("  {e}");
                            Err(())
                        }
                        Err((_, e)) => Ok(give_up(&e)),
                    },
                    None => Err(()),
                };
                match by_name {
                    Ok(done) => done,
                    Err(()) => match default_mac.as_ref().filter(|_| universal) {
                        Some((m, colon)) => {
                            let provisional = universal::provisional_name(m);
                            let provisional = core::str::from_utf8(&provisional).unwrap_or("mac-?");
                            // A MAC that is a known host's alias claims that
                            // host: its record's intent first (#265).
                            if says_local(&provisional[4..]) {
                                None
                            } else {
                                uefi::println!(
                                    "claim       : {}/default as {colon} at {host}{what}",
                                    registry::BOOTHOST_NS
                                );
                                match registry::claim_default(
                                    cfg.portal,
                                    engine_port,
                                    &host,
                                    colon,
                                    serial.as_deref(),
                                    image,
                                ) {
                                    Ok(a) if maint => claimed_ok(a, provisional),
                                    Ok(a) => {
                                        match (&a.host, a.provisional) {
                                            (Some(h), false) => uefi::println!(
                                                "  booting {h}'s image (this MAC is its alias)"
                                            ),
                                            (Some(h), true) => {
                                                uefi::println!("  booting the default image as {h}")
                                            }
                                            (None, _) => uefi::println!(
                                                "  booting the default image as {provisional}"
                                            ),
                                        }
                                        Some((a, provisional.to_string()))
                                    }
                                    // No default to give: a machine the engine
                                    // already knows by its serial can still boot
                                    // that, and with no default the engine cannot
                                    // mint a serial host.
                                    Err((404, e)) if serial.is_some() => {
                                        uefi::println!("  {e}");
                                        by_tag()
                                    }
                                    Err((_, e)) => give_up(&e),
                                }
                            }
                        }
                        None => by_tag(),
                    },
                }
            };
            if let Some(name) = local_under.borrow_mut().take() {
                ui::skip(ui::Step::Claim, &format!("nothing claimed: the intent under {name} is local"));
                ui::skip(ui::Step::Image, "");
                ui::skip(ui::Step::Handoff, "");
                selfupdate::mark_good("the engine's intent is local");
                handoff::set_tag(stated.as_deref().or(dns_host.as_deref()));
                return Err(Stop::Local(format!(
                    "boot intent for {name} is `local` ({intent_key} said auto): nothing claimed"
                )));
            }
            got
        } else {
            uefi::println!("claim       : disabled by the config file");
            ui::skip(ui::Step::Engine, "");
            ui::skip(ui::Step::Intent, "");
            ui::skip(ui::Step::Claim, "disabled by the config file");
            None
        };

        match claimed {
            // An engine before stormblock#497 (stormboot-serve v22.3.0 too)
            // ignores `"image"` and answers with this machine's own image:
            // booting that is not what `maint` asked for.
            Some((a, name)) if maint && !a.maint => {
                let name = a.host.clone().unwrap_or(name);
                uefi::println!(
                    "  the engine answered with {name}'s own image, not the maintenance image \
                     (no \"image\":\"maint\" in the reply: an engine before stormblock#497); not attached"
                );
                ui::fail(ui::Step::Claim, "the engine gave no maintenance image");
                ui::skip(ui::Step::Image, "");
                ui::skip(ui::Step::Handoff, "");
                return Err(Stop::Failed(String::from(
                    "a command said maint, and the engine answered with this machine's own image",
                )));
            }
            Some((a, name)) => {
                let name = a.host.clone().unwrap_or(name);
                ui::name(&name);
                netlog::name(&name, netlog::Rank::Claimed);
                api::name(&name);
                if maint {
                    ui::done(ui::Step::Claim, &format!("the maintenance image for {name}, nsid {}", a.nsid));
                } else {
                    ui::done(ui::Step::Claim, &format!("a clone of {name}'s image, nsid {}", a.nsid));
                }
                (a, Some(name))
            }
            // Never the media's fallback for a maintenance boot: that is
            // this machine's own image, which `maint` was sent not to boot.
            None if maint => {
                ui::fail(ui::Step::Claim, "no claim gave this machine the maintenance image");
                ui::skip(ui::Step::Image, "");
                ui::skip(ui::Step::Handoff, "");
                return Err(Stop::Failed(String::from(
                    "a command said maint, and no claim gave this machine the maintenance image",
                )));
            }
            None if !cfg.fallback => {
                // The engine answered, so a medium on trial (#83) has done
                // what it can: no attach is coming for a machine nothing
                // names, and that must not count against the new set.
                if engine_answered {
                    selfupdate::mark_good("the engine answered; no fallback to attach");
                }
                handoff::set_tag(stated.as_deref().or(dns.as_ref().map(|(_, h, _)| h.as_str())));
                ui::fail(ui::Step::Claim, "nothing claimed, and the media names no fallback");
                ui::skip(ui::Step::Image, "");
                ui::skip(ui::Step::Handoff, "");
                return Err(Stop::Failed(String::from(
                    "no claim gave this machine an image, and the media names no fallback (fallback = none)",
                )));
            }
            None => {
                if cfg.claim {
                    ui::done(ui::Step::Claim, &format!("none; the media's fallback, nsid {}", cfg.nsid));
                }
                (
                    registry::Attach {
                        address: cfg.portal,
                        port: cfg.port,
                        nqn: cfg.nqn,
                        nsid: cfg.nsid,
                        host: None,
                        provisional: false,
                        maint: false,
                    },
                    None,
                )
            }
        }
    };

    // 3d. The fresh install's wipe (#262): after the claim gave this machine
    //     its image and before the installer (the image's bootloader) runs.
    //     Never the boot medium, removable or USB media, a stormbootx or
    //     stormdist medium, or a drive `storage: drives:` leaves out; refused
    //     outright when the boot medium cannot be told apart (`wipe.rs`).
    if fresh {
        if claimed_name.is_none() {
            uefi::println!("wipe        : REFUSED: a fresh install was asked for and nothing was claimed; nothing wiped");
            ui::fail(ui::Step::Image, "fresh install: nothing claimed, nothing wiped");
            ui::skip(ui::Step::Handoff, "");
            return Err(Stop::Failed(String::from(
                "a fresh install was asked for, and no claim gave this machine an image: nothing wiped",
            )));
        }
        api::phase("wiping", "the drives the fresh install takes");
        ui::next("wiping the drives the fresh install takes");
        let cfg = config::install_config_text().unwrap_or("");
        let done = hardware::wipe_fresh(cfg);
        profile::mark("wipe");
        lastlog::save();
        match done {
            Ok(lines) => {
                let wiped = lines.iter().filter(|l| l.contains(": wiped")).count();
                uefi::println!("wipe        : {wiped} of {} drive(s) wiped; the rest skipped", lines.len());
                handoff::set_wipe(&lines);
            }
            Err(e) => {
                ui::fail(ui::Step::Image, &e);
                ui::skip(ui::Step::Handoff, "");
                return Err(Stop::Failed(e));
            }
        }
    }

    netlog::flush();

    // The hardware clock (#77): the network is up and leased, so ask NTP once
    // and correct the RTC before Linux reads it. Bounded, never fatal. A boot
    // that falls through instead does this in `fall_through`.
    profile::mark("claim");
    clock::sync();
    profile::mark("clock");

    // Hand the name down to Linux (#76, stormblock#249): the initramfs claims
    // again, and on a chassis whose blades share one SMBIOS serial its own
    // guess is another machine's image. Set now, so a failed attach that
    // falls through to the local disk still names the machine. Nothing
    // claimed: only a name stormbootx was given or found (stated, DNS).
    handoff::set_tag(
        claimed_name
            .as_deref()
            .or(stated.as_deref())
            .or(dns.as_ref().map(|(_, h, _)| h.as_str())),
    );

    let [a, b, c, d] = attach.address;
    uefi::println!(
        "  portal    : {a}.{b}.{c}.{d}:{}  nsid {}",
        attach.port,
        attach.nsid
    );
    uefi::println!("  nqn       : {}", attach.nqn);

    // 4. Attach. The host NQN is derived from the machine's name so the target
    //    sees a stable initiator identity across reboots: the engine's name
    //    for it when the claim said one, else the tag. Not the serial for a
    //    machine booted as `mac-<hex>`, which may be the chassis serial seven
    //    other nodes share.
    let hostnqn = format!(
        "nqn.2026-09.lo.storm:host-{}",
        attach
            .host
            .as_deref()
            .or(dns.as_ref().map(|(_, h, _)| h.as_str()))
            .unwrap_or(&tag)
    );
    uefi::println!("attaching   : {hostnqn}");
    api::phase("attaching", &hostnqn);
    ui::step(ui::Step::Image, &format!("attaching nsid {} at {a}.{b}.{c}.{d}", attach.nsid));

    // Nothing on the medium is opened once an image is attached (#46),
    // until `withdraw` takes it back: the last write of `last.log` was the
    // claim's flush above.
    lastlog::seal();
    let mut ns = nvme::attach(
        attach.address,
        attach.port,
        &attach.nqn,
        attach.nsid,
        &hostnqn,
    )?;
    if let Some(n) = nvme_depth {
        ns.set_depth(n);
    }

    // An attach is what a new medium on trial has to reach (#83).
    selfupdate::mark_good("attached");

    let g = ns.geometry;
    let gib = (g.blocks.saturating_mul(g.block_size as u64)) / (1024 * 1024 * 1024);
    uefi::println!(
        "  namespace : {} blocks x {} bytes  ({gib} GiB)",
        g.blocks,
        g.block_size
    );
    // Say which transfer size was chosen and where the number came from. This
    // used to be a constant edited by hand to match the network, and then a
    // number derived from the MTU that got it backwards on a jumbo path, so
    // the console has to show the input as well as the answer.
    let source = if ns.mdts == 0 {
        String::from("controller stated no MDTS")
    } else {
        format!("controller MDTS {}", ns.mdts)
    };
    let path = match ns.mtu {
        Some(mtu) if mtu >= 9000 => format!("path MTU {mtu}, jumbo"),
        Some(mtu) => format!("path MTU {mtu}"),
        None => String::from("the stack reported no MTU"),
    };
    let stated = if nvme_depth.is_some() { ", nvme_depth" } else { "" };
    uefi::println!(
        "  transfer  : {} KiB per command, {} in flight{stated}  ({source}; {path})",
        ns.max_transfer / 1024,
        ns.depth
    );

    // 4a. A disk that already has what this image installs boots instead of
    //     being installed again (#291: C2NR0Q2 installed twice, its stick
    //     first in the boot order and its boothost still the installer).
    //     Read from the attached image before it is published, so nothing
    //     has to be taken back. Never over an install that was asked for.
    if install_asked {
        uefi::println!("installed   : not compared: an install was asked for, so the image is started");
    } else if let Some(why) = blockio::same_install(&mut ns) {
        uefi::println!("installed   : {why}");
        // Closes the connection; the clone claimed for this boot stays the
        // engine's to collect.
        drop(ns);
        ui::skip(ui::Step::Image, &why);
        ui::skip(ui::Step::Handoff, "");
        return Err(Stop::Local(why));
    }

    // The host NQN the namespace is attached as, for the initramfs to attach
    // as too (#76). Only once an attach has worked under it.
    handoff::set_host_nqn(&hostnqn);
    let size = match gib {
        0 => format!("{} MiB", g.blocks.saturating_mul(g.block_size as u64) >> 20),
        n => format!("{n} GiB"),
    };
    ui::detail(ui::Step::Image, &format!("{size} at {}-byte blocks, nsid {}", g.block_size, attach.nsid));

    // 5. Publish it as an ordinary disk, then boot it.
    let handle = blockio::publish(ns)?;
    uefi::println!("blockio     : published on handle {handle:p}");
    // The last point a command is taken (#167): from here the image's own
    // bootloader runs. `maint` here boots again for the maintenance image.
    if after_command(api::checkpoint(false))? == api::Claim::Maint {
        return Err(Stop::Retry(api::Claim::Maint));
    }
    api::phase("handed off", "the image's bootloader");
    profile::mark("attach");
    profile::print();

    // Do not hand back to the firmware boot manager and hope it boots the new
    // disk — it will not, because the disk is not in BootOrder, and the machine
    // drops to setup instead. Chain-load the image's own bootloader. This does
    // not return unless the bootloader fails or exits.
    banner("");
    banner("RESULT: image attached; starting its bootloader.");
    banner("============================================================");
    // The last lines to the collectors (#162): the bootloader's own are not
    // sent, as nothing here runs between its reads.
    netlog::flush();
    blockio::boot_attached(handle, esp_reader)?;
    Err(Stop::Failed(String::from("the attached image did not boot; nothing to chain-load")))
}

/// How the portal was chosen (#271).
#[derive(Debug, Clone, PartialEq, Eq)]
enum Portal {
    /// The medium's `portal =`: no lease named another.
    Medium,
    /// A DHCP reservation's `stormboot://` (option 17): explicit.
    Dhcp,
    /// No lease came: nothing to read, and the engine is not asked (it would
    /// wait for the same lease again). The error is `lease_within`'s.
    NoLease(String),
}

/// How long a lease is waited for before the portal is chosen: the engine
/// read's own budget, which this wait now spends (#271).
const PORTAL_LEASE_SECS: u32 = 30;
/// How long more for every NIC with link to lease too (#271).
const PORTAL_SETTLE_SECS: u32 = 3;

fn dotted([a, b, c, d]: [u8; 4]) -> String {
    format!("{a}.{b}.{c}.{d}")
}

/// Choose this boot's engine and NVMe/TCP portal (#271, stormcentral#1452):
/// a DHCP reservation's option 17, `stormboot://a.b.c.d`, else the medium's
/// `portal =`. Every leased NIC is read, after a short wait for every NIC
/// with link to lease. `Err` is a choice that was made and cannot be used
/// (unreadable, or two NICs naming different forges): the caller claims
/// nothing, from either forge.
fn choose_portal(cfg: &mut config::Config) -> Result<Portal, String> {
    let medium = dotted(cfg.portal);
    if let Err(e) = net::lease_within(PORTAL_LEASE_SECS) {
        uefi::println!("portal      : {medium} (the medium's; no lease to read a reservation's forge from)");
        return Ok(Portal::NoLease(e));
    }
    let waited = net::settle_leases(PORTAL_SETTLE_SECS);
    let replies = net::lease_replies();
    let raw = |nic: usize| -> String {
        replies
            .iter()
            .find(|(i, _)| *i == nic)
            .and_then(|(_, r)| dnsname::dhcp_option(r, dnsname::OPT_ROOT_PATH))
            .map(|o| o.iter().map(|&b| if (0x20..0x7f).contains(&b) { b as char } else { '?' }).collect())
            .unwrap_or_default()
    };
    let found: Vec<(usize, dnsname::RootPath)> = replies
        .iter()
        .map(|(i, r)| (*i, dnsname::root_path(dnsname::dhcp_option(r, dnsname::OPT_ROOT_PATH))))
        .collect();
    let settle = if waited > 0 { format!(", {waited} s for every NIC with link to lease") } else { String::new() };
    match dnsname::choose_portal(&found) {
        dnsname::PortalChoice::Medium => {
            uefi::println!(
                "portal      : {medium} (the medium's; no {} root path in {} lease(s){settle})",
                dnsname::PORTAL_SCHEME,
                replies.len()
            );
            Ok(Portal::Medium)
        }
        dnsname::PortalChoice::Dhcp { addr, nic } => {
            uefi::println!(
                "portal      : {} (DHCP option 17 on nic {nic}: {}; the medium names {medium}{settle})",
                dotted(addr),
                raw(nic)
            );
            cfg.portal = addr;
            cfg.source = format!("{}; portal from DHCP option 17 on nic {nic}", cfg.source);
            Ok(Portal::Dhcp)
        }
        dnsname::PortalChoice::Conflict { a: (na, a), b: (nb, b) } => Err(format!(
            "DHCP option 17 names two forges, {} on nic {na} and {} on nic {nb}: \
             nothing claimed from either, nor from the medium's {medium}",
            dotted(a),
            dotted(b)
        )),
        dnsname::PortalChoice::Bad { nic } => Err(format!(
            "DHCP option 17 on nic {nic} is `{}`, not {}<IPv4 address>: \
             nothing claimed, not even from the medium's {medium}",
            raw(nic),
            dnsname::PORTAL_SCHEME
        )),
    }
}

/// The portal is an address one of this machine's own NICs leased: it is its
/// own forge (#289; forge1, whose reservation names 192.168.31.203 as every
/// blade's does). Its engine runs once its own OS is up, so nobody answers
/// now and nobody will: nothing is asked or claimed, and the local disk
/// boots without the hold a dead forge gets. With a disk that boots, that is
/// all a boot of this machine ever does, so a medium on trial passes it here;
/// waiting for an attach failed every release on forge1's stick.
fn own_forge(portal: [u8; 4], stated: Option<&str>) -> Stop {
    let why = format!("the portal {} is this machine's own address: it is its own forge, nothing claimed", dotted(portal));
    uefi::println!("portal      : {} is this machine's own address; its engine is not up before its OS", dotted(portal));
    match blockio::local_bootloader() {
        Ok(found) => {
            uefi::println!("local       : {found}");
            ui::skip(ui::Step::Engine, "this machine is its own forge");
            ui::skip(ui::Step::Intent, "");
            ui::skip(ui::Step::Claim, "nothing claimed: this machine is its own forge");
            ui::skip(ui::Step::Image, "");
            ui::skip(ui::Step::Handoff, "");
            selfupdate::mark_good("this machine is its own forge and its local disk boots");
            handoff::set_tag(stated);
            Stop::Local(why)
        }
        Err(e) => {
            let why = format!("{why}, and no local disk boots ({e})");
            ui::fail(ui::Step::Engine, &why);
            Stop::Failed(why)
        }
    }
}

/// A forge a reservation chose must serve both halves of the boot (#271):
/// its engine answered, and its NVMe/TCP port takes a connection. Either
/// failing stops the boot before a claim, which would mint a clone nothing
/// can attach; the medium's forge is never asked instead.
fn check_chosen_portal(
    cfg: &config::Config,
    medium: [u8; 4],
    version: &Result<String, String>,
) -> Result<(), Stop> {
    let chosen = dotted(cfg.portal);
    if let Err(e) = version {
        let why = format!(
            "the forge this machine's DHCP reservation names, {chosen}, did not answer ({e}): \
             nothing claimed, not even from the medium's {}",
            dotted(medium)
        );
        ui::fail(ui::Step::Engine, &why);
        return Err(Stop::Failed(why));
    }
    match net::TcpSocket::connect_within(cfg.portal, cfg.port, 10) {
        Ok(sock) => {
            drop(sock);
            uefi::println!("portal      : {chosen}:{} takes NVMe/TCP connections", cfg.port);
            Ok(())
        }
        Err(e) => {
            let why = format!(
                "the forge this machine's DHCP reservation names, {chosen}, answered as an engine \
                 but its NVMe/TCP port {} took no connection ({e}): nothing claimed, not even \
                 from the medium's {}",
                cfg.port,
                dotted(medium)
            );
            ui::fail(ui::Step::Engine, &why);
            Err(Stop::Failed(why))
        }
    }
}

/// The machine's DNS name from the network it booted on (#23): DHCP option 12
/// on this interface's lease (with option 15 for the domain), else the PTR of
/// the interface's address asked of the option 6 DNS server, or of `dns =` in
/// `stormboot.conf`. Returns the full name, the machine the engine knows it
/// by, and the source.
///
/// Each way this comes up empty says so on the console: on server1 it printed
/// only `none`, and which of four things had gone wrong took a reading of
/// microdns's source to find (#26). microdns sends no option 12 at all; it
/// puts the reservation's name in DNS, so the PTR is the path that matters.
///
/// A reservation names the NIC (`server1a`); the machine is `server1`
/// (`dnsname::machine_label`). The full name printed is the NIC's, as DNS
/// has it.
fn network_name(iface: &registry::Interface) -> Option<(String, String, &'static str)> {
    let (mac, mac_len, addr) = iface;
    let reply = net::dhcp_reply(&mac[..], *mac_len);
    let msg: &[u8] = reply.as_deref().unwrap_or(&[]);
    let machine = |full: &str| -> Option<String> {
        let nic = dnsname::host_label(full)?;
        let m = dnsname::machine_label(nic);
        if m != nic {
            uefi::println!("name        : {nic} names this NIC; the machine is {m}");
        }
        Some(m.to_string())
    };
    if let Some(name) = dnsname::dhcp_option(msg, dnsname::OPT_HOST_NAME).and_then(dnsname::text) {
        match machine(name) {
            Some(host) => {
                let domain = dnsname::dhcp_option(msg, dnsname::OPT_DOMAIN)
                    .and_then(dnsname::text)
                    .filter(|d| dnsname::valid_name(d));
                let full = match domain {
                    Some(d) if !name.contains('.') => format!("{name}.{d}"),
                    _ => name.to_string(),
                };
                return Some((full, host, "DHCP"));
            }
            None => uefi::println!("name        : DHCP host name {name:?} is not a DNS name; ignored"),
        }
    }
    let from_lease = dnsname::dhcp_option(msg, dnsname::OPT_DNS).and_then(dnsname::first_dns);
    let server = match (from_lease, config::stated_dns()) {
        (Some(s), _) => s,
        (None, Some(s)) => {
            uefi::println!(
                "name        : {}; asking the dns = server",
                if reply.is_none() { "no DHCP reply readable" } else { "the DHCP reply names no DNS server" }
            );
            s
        }
        (None, None) => {
            uefi::println!(
                "name        : {}, and {} states no dns =",
                if reply.is_none() {
                    "no DHCP reply readable on this interface"
                } else {
                    "no host name and no DNS server in the DHCP reply"
                },
                config::CONF_PATH
            );
            return None;
        }
    };
    let [a, b, c, d] = *addr;
    let [s0, s1, s2, s3] = server;
    let full = match ptr_lookup(server, *addr) {
        Ok(f) => f,
        Err(e) => {
            uefi::println!("name        : PTR of {a}.{b}.{c}.{d} at {s0}.{s1}.{s2}.{s3}: {e}");
            return None;
        }
    };
    let host = machine(&full)?;
    Some((full, host, "reverse DNS"))
}

/// One PTR query over DNS/TCP. Any failure is "no name", never a failed
/// boot: the machine still has its MAC. The reason is returned for the
/// console.
fn ptr_lookup(server: [u8; 4], addr: [u8; 4]) -> Result<String, String> {
    let id = u16::from_be_bytes([addr[2] ^ 0x5b, addr[3]]);
    let mut query = [0u8; 64];
    let n = dnsname::ptr_query(addr, id, &mut query);
    let mut sock = net::TcpSocket::connect_within(server, 53, 5)?;
    sock.send(&query[..n])?;
    let len = sock.read_exact(2)?;
    let msg = sock.read_exact(u16::from_be_bytes([len[0], len[1]]) as usize)?;
    let mut out = [0u8; 256];
    let k = dnsname::ptr_answer(&msg, id, &mut out).ok_or("no PTR record in the answer")?;
    core::str::from_utf8(&out[..k])
        .map(String::from)
        .map_err(|_| "the PTR answer is not text".to_string())
}

#[entry]
fn main() -> Status {
    uefi::helpers::init().unwrap();
    // Where the seconds go (#168): a `timing :` line before the result.
    profile::begin();
    // Every line from here is kept for the network (#162), the banner too.
    netlog::begin();
    identify();
    // What the previous start left on the medium, read before anything
    // writes it (#213).
    lastlog::begin();

    // A medium that updated itself counts its trial starts here, before
    // anything else runs, and one whose new set never attached puts the old
    // one back and starts it instead (#83).
    if let Some(status) = selfupdate::at_start() {
        netlog::end();
        returning(status, "the self-update's start (its lines are above)");
        return status;
    }
    // From here the medium keeps this start's lines (#213): a trial that
    // hangs or never reaches the network still says how far it got.
    lastlog::save();

    // The boot panel (#144): from here the screen shows the steps, and every
    // line goes to the serial console (and F2). `ui = log` keeps the scroll.
    ui::begin();

    // Read with the rest of the media, before anything is attached (#46).
    let local = Local { boot: config::local_boot(), reader: config::esp_reader() };
    // The API (#167): its port and command keys, and the hold, from the media.
    api::init();
    // The handoff's watchdog (#219), read now: the handoff has an image
    // attached, and opens nothing on the medium (#242).
    handoffguard::prepare();

    // A stormdist release medium (#198): found and checked before the
    // network, installed from now (`install_source = local`) or when the
    // network boot gives no image and nothing local boots (the default).
    let source = config::install_source();
    // Every stormdist medium is looked at even when `off`, so that none is
    // ever taken for the local disk (#241).
    let mut dist = localinstall::find(source != config::InstallSource::Off);
    if dist.is_some() {
        profile::mark("dist find");
    }
    if source == config::InstallSource::Local {
        let file = config::file_of(&["install_source"]);
        match dist.take() {
            Some(f) => {
                uefi::println!("dist        : install_source = local (in {file}): before the network");
                if let Err(why) = localinstall::install(&f) {
                    uefi::println!("dist        : not installed: {why}; the network boot goes on");
                }
            }
            None => uefi::println!(
                "dist        : install_source = local (in {file}), but no checked stormdist medium is attached; the network boot goes on"
            ),
        }
    }

    // run() hands off to the image's bootloader and does not return on
    // success; every path back here is a failure to fall through from, a
    // `local` to fall through to, or a hold. A hold that is told to boot
    // again runs it again.
    let (mut pass, mut ask) = (0u32, api::Claim::Intent);
    loop {
        let stop = match run(pass, ask) {
            Ok(()) => Stop::Failed(String::from("attach succeeded but no bootloader started")),
            Err(s) => s,
        };
        let (why, how, retry) = match stop {
            Stop::Local(why) => return fall_through(&why, local, true),
            Stop::Retry(i) => {
                withdraw();
                (pass, ask) = (pass + 1, i);
                continue;
            }
            Stop::Hold(why) => (why, api::Hold::Forever, 0),
            Stop::Failed(why) => {
                if let Some(f) = dist.take() {
                    offline(&f, &why);
                }
                let (how, retry, _) = api::policy();
                (why, how, retry)
            }
        };
        if how == api::Hold::Off || !net::leased() {
            return fall_through(&why, local, false);
        }
        withdraw();
        // A machine with nothing local that boots holds until a command:
        // falling through would only reach the firmware's shell or setup
        // (server1, 2026-10-14).
        let how = match (how, blockio::local_bootloader()) {
            (api::Hold::Secs(_), Err(nothing)) => {
                uefi::println!("hold        : nothing local to fall through to ({nothing}); until a command");
                api::Hold::Forever
            }
            (h, _) => h,
        };
        match api::hold(&why, how, retry) {
            api::After::FallThrough => return fall_through(&why, local, false),
            api::After::Retry(i) => (pass, ask) = (pass + 1, i),
        }
    }
}

/// The network boot gave no image: install from the stormdist medium (#198)
/// when nothing local boots. A node already installed boots its own disk
/// with a release stick left in. Returns when nothing was started.
fn offline(f: &localinstall::Found, why: &str) {
    // The network boot's own time, apart from the clock and the medium's.
    profile::mark("network");
    if let Ok(found) = blockio::local_bootloader() {
        uefi::println!("dist        : stormdist {} not installed: the local disk boots ({found})", f.name());
        return;
    }
    withdraw();
    uefi::println!("dist        : the network boot gave no image ({why}) and nothing local boots: the stormdist medium");
    // The installed system's clock, while a lease may still be up (#77).
    clock::sync();
    profile::mark("clock");
    if let Err(e) = localinstall::install(f) {
        uefi::println!("dist        : not installed: {e}");
    }
}

/// Take the attached disk back before this image leaves it (#54) or boots
/// again: its BlockIO lives in this image, and it is not a local disk.
fn withdraw() {
    match blockio::withdraw() {
        None => lastlog::unseal(),
        Some(Ok(())) => {
            uefi::println!("blockio     : withdrawn (the attached image is not left to the firmware)");
            lastlog::unseal();
        }
        Some(Err(e)) => {
            // Returning would leave the boot manager a disk whose functions
            // are freed: a crash, not a fall-through. A reset is a boot that
            // tries again, which is what a fall-through would have been.
            uefi::println!("blockio     : could not withdraw the attached disk ({e}); resetting instead of returning");
            uefi::boot::stall(core::time::Duration::from_secs(10));
            uefi::runtime::reset(uefi::runtime::ResetType::WARM, Status::SUCCESS, None);
        }
    }
}

/// How the fall-through boots the local disk (#145).
#[derive(Clone, Copy)]
struct Local {
    /// Start its bootloader here (`local_boot`), rather than return.
    boot: bool,
    /// Who reads its ESP (`esp =`).
    reader: config::EspReader,
}

/// Nothing here is fatal. Give up on the network and let the machine boot
/// itself.
///
/// This is the policy, not an error handler: **a boot path must never need the
/// network in order to boot without it.** An agent that stops when the portal
/// is unreachable turns one provisioning outage into a fleet outage — every
/// machine that reboots for any reason during it stays down, and the blast
/// radius of a maintenance window on one server becomes the whole estate.
/// Falling through costs a machine one stale boot; stopping costs the fleet.
///
/// The local disk's bootloader is started here (#145): returning goes back to
/// whatever started this image, and when that is the EFI Shell running the
/// media's `startup.nsh` (the X9 blades), the shell starts stormbootx again
/// instead of booting the disk. `local_boot = firmware` returns instead.
///
/// `ABORTED` rather than `SUCCESS` when nothing local started (or what
/// started came back), because it is the conventional signal to the boot
/// manager that this option did not boot anything and the next one should be
/// tried. It is the fall-through, not a complaint.
///
/// `asked`: nothing failed, the local disk is what the intent or a command
/// asked for. Then there is no console wait (#189), when that disk can boot.
fn fall_through(err: &str, local: Local, asked: bool) -> Status {
    // The attached disk first (#54): its BlockIO lives in this image, which
    // the firmware unloads when this returns, and it is not a local disk.
    withdraw();
    api::phase("falling through", err);
    let disks = blockio::local_disks();

    uefi::println!("");
    uefi::println!("no network boot: {err}");
    ui::problem(err);

    // Offer a console before falling through. Firmware is the worst place to
    // debug blind, and every question worth asking here — what NICs are there,
    // what address do they hold, can this machine reach that host — needs a
    // machine that has already failed, which is exactly this moment.
    //
    // Offered on a timer and never forced: a machine that reboots unattended
    // must not stop at a prompt because nobody was watching. Silence takes the
    // path it would have taken anyway.
    //
    // Not on the ordinary reboot (#189): a `local` intent with a disk that
    // boots is every reboot of every machine, and nobody is being waited for.
    // A `c` pressed during the boot still opens the console. A `local` with
    // nothing local to boot is trouble, and keeps the wait.
    let no_wait = asked
        && match blockio::local_bootloader() {
            Ok(_) => true,
            Err(why) => {
                uefi::println!("local       : nothing to boot ({why}); the console's wait stays");
                false
            }
        };
    // What happened, to the collectors, before anything waits (#162).
    netlog::flush();
    let console = if no_wait {
        uefi::println!("console     : no wait, the local disk was asked for (a c pressed during the boot opens it)");
        shell::pressed()
    } else {
        shell::offer(5)
    };
    if console {
        // The console is interactive: the screen is the firmware's again.
        ui::suspend();
        shell::run();
        ui::resume();
    }
    profile::mark("fall-through");
    // The local disk's OS needs the right time too (#77). Once per boot: a
    // claim that got this far has already done it. Nothing waits for a lease.
    clock::sync();
    profile::mark("clock");
    profile::print();
    netlog::flush();
    // Give the NICs back, so a later boot option (PXE, HTTP boot) finds the
    // firmware's own network stack bound again (#56).
    net::release();

    if disks > 0 {
        // Short. This runs on every reboot while a portal is down, and a boot
        // path that adds half a minute to each of them is its own outage.
        uefi::println!(
            "RESULT: falling through to the local disk ({disks} found). \
             The machine boots what it already has."
        );
        ui::next(&format!("falling through to the local disk ({disks} found)"));
        if local.boot {
            if let Err(why) = blockio::boot_local(local.reader) {
                uefi::println!("local       : not started here ({why}); returning to what started stormbootx");
            }
        }
    } else {
        // Nothing to fall through to, so there is time to read this and it is
        // the one case where a human is definitely needed.
        uefi::println!(
            "RESULT: nothing to fall through to — this machine has no local disk \
             and nothing booted from the network."
        );
        ui::next("nothing to fall through to: no local disk; returning to the firmware in 30 s");
        // An EFI Shell gets its own 30 s in `returning`, on its console.
        if !started_by_shell() {
            ui::wait(30);
        }
    }
    uefi::println!("============================================================");
    // Whatever runs next (the boot manager, the EFI Shell) gets its screen,
    // and a ConOut that does not point into this image.
    ui::end();
    netlog::end();
    ui::end_saying("returning to what started it (nothing booted)");
    returning(Status::ABORTED, err);
    Status::ABORTED
}

/// `EFI_SHELL_PARAMETERS_PROTOCOL` (Shell 2.x) and `EFI_SHELL_INTERFACE`
/// (the EDK shell, Aptio 4's): an EFI Shell installs one on the image it
/// starts, so either on ours says a shell started this image.
const SHELL_PARAMETERS: uefi::Guid = uefi::guid!("752f3136-4e16-4fdc-a22a-e5f46812f4ca");
const SHELL_INTERFACE: uefi::Guid = uefi::guid!("47c7b223-c42a-11d2-8e57-00a0c969723b");

/// Whether an EFI Shell started this image (`startup.nsh`, or by hand):
/// this image, or what started it. A shell starts the medium's launcher
/// (#229), and the launcher starts this payload, so the shell's protocol is
/// on the launcher's handle, our `LoadedImage.ParentHandle`.
fn started_by_shell() -> bool {
    let Some(bs) = snpwatch::bs() else { return false };
    let mut image = uefi::boot::image_handle().as_ptr() as uefi_raw::Handle;
    for _ in 0..3 {
        if image.is_null() {
            return false;
        }
        let mut guids: *mut *const uefi_raw::Guid = core::ptr::null_mut();
        let mut count = 0usize;
        let mut found = false;
        unsafe {
            if (bs.protocols_per_handle)(image, &mut guids, &mut count) == Status::SUCCESS && !guids.is_null() {
                for i in 0..count {
                    let g = *(*guids.add(i) as *const uefi::Guid);
                    found |= g == SHELL_PARAMETERS || g == SHELL_INTERFACE;
                }
                let _ = (bs.free_pool)(guids as *mut u8);
            }
        }
        if found {
            return true;
        }
        // The next image up: whoever loaded this one.
        let mut li: *mut core::ffi::c_void = core::ptr::null_mut();
        let guid = uefi_raw::protocol::loaded_image::LoadedImageProtocol::GUID;
        if unsafe { (bs.handle_protocol)(image, &guid, &mut li) } != Status::SUCCESS || li.is_null() {
            return false;
        }
        image = unsafe { (*(li as *const uefi_raw::protocol::loaded_image::LoadedImageProtocol)).parent_handle };
    }
    false
}

/// Every return to what started this image says so, with why (#263). An
/// EFI Shell clears nothing, but its script's next line and prompt follow at
/// once and a BMC's console shows only the last screen, so before returning
/// to a shell it waits 30 s (a key ends the wait). server8 (X9, AMI EFI Shell
/// 2.31) sat at `Shell>` with nothing to say why. The boot manager is not
/// kept waiting: its next option is the machine's next way to boot.
fn returning(status: Status, why: &str) {
    if !started_by_shell() {
        uefi::println!("stormbootx  : returning {status:?} to the boot manager: {why}");
        return;
    }
    uefi::println!("stormbootx  : returning {status:?} to the EFI Shell in 30 s (a key returns now): {why}");
    let stdin = uefi::table::system_table_raw().map(|st| unsafe { st.as_ref().stdin }).unwrap_or(core::ptr::null_mut());
    for left in (1..=30u32).rev() {
        if left % 10 == 0 && left != 30 {
            uefi::println!("stormbootx  : returning to the EFI Shell in {left} s");
        }
        for _ in 0..10 {
            let mut key = uefi_raw::protocol::console::InputKey::default();
            if !stdin.is_null() && unsafe { ((*stdin).read_key_stroke)(stdin, &mut key) } == Status::SUCCESS {
                uefi::println!("stormbootx  : a key: returning now");
                return;
            }
            uefi::boot::stall(core::time::Duration::from_millis(100));
        }
    }
}
