//! The part of the boot menu that runs as root. The interface is a web engine, so
//! this service assumes that it can be taken over: it accepts a short list of
//! requests and nothing else. Someone unlocking over SSH gets a shorter one.
//!
//! - main.rs: what can be asked, and by whom
//! - systems.rs: what is on the disks, and starting it
//! - alone.rs: what happens when nobody asks
//! - recovery.rs: the terminal, browser and network

mod alone;
mod recovery;
mod systems;
#[cfg(test)]
mod tests;

use alone::Alone;
use anyhow::{bail, ensure, Context, Result};
use argon2::{Argon2, PasswordHash, PasswordVerifier};
use mistral::{efi, manifest::TrustedKeys, zfs};
use recovery::{online, Wifi};
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    fs,
    io::{BufRead, BufReader, Read, Write},
    os::unix::{fs::{chown, PermissionsExt}, net::{UnixListener, UnixStream}},
    process::{Command, Stdio},
    sync::Arc,
    thread::{self, sleep},
    time::{Duration, Instant},
};
use systems::Found;
use zeroize::Zeroizing;

const RUN: &str = "/run/mistral";
/// Keeps the interface from filling the memory of a root process.
const MAX_REQUEST: u64 = 16 * 1024;
/// Written by mistral-keys.service, if the TPM works; see nix/image/unlock-keys.nix.
const SSH_KEY: &str = "/run/mistral-ssh/key";
const NETWORK_KEY: &str = "/run/mistral-network/key";

/// Built into the image; see nix/image/image.nix.
#[derive(Deserialize)]
struct Settings {
    gpu: String,
    gpu_modules: Vec<String>,
    wifi_modules: Vec<String>,
    version: String,
    ui_uid: u32,
    trusted_keys: String,
    rescue_password_hash: Option<String>,
    lock_password_hash: Option<String>,
    /// Who asks on behalf of someone connected over SSH, if that is set up.
    ssh_uid: Option<u32>,
    /// Who the Tang server unlocks for.
    network_uid: Option<u32>,
    /// The group of both. Set if either is, which means there are keys to wait for.
    socket_gid: Option<u32>,
    /// The system this menu was installed by.
    default: Option<Default>,
    /// Seconds until it starts by itself.
    auto_start: Option<u64>,
    /// Appearance. Passed on as it is, so that a new option needs no change here.
    interface: Value,
}

#[derive(Deserialize)]
struct Default {
    root: String,
    /// The device its boot entries are on, unless that is ZFS.
    partition: Option<String>,
    /// The LUKS partition it is in, if that is known.
    #[serde(default)]
    luks: Option<String>,
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
enum Request {
    Status,
    /// Open the menu itself, when it has a password.
    Enter { password: String },
    /// Notice disks that came or went. The interface asks every few seconds.
    Look,
    /// Someone is there: do not start by itself.
    Stay,
    /// Look for signed systems on one partition.
    OpenPartition { device: String },
    /// Restart into another system through the firmware.
    Other { id: u16 },
    Unlock { dataset: String, passphrase: String },
    /// `cmdline` replaces the signed kernel parameters, for this start only.
    Boot { source: String, id: String, #[serde(default)] cmdline: Option<String>, #[serde(default)] password: String },
    Terminal { password: String },
    Browser { password: String },
    /// Start the adapter and list networks.
    WifiScan { password: String },
    WifiJoin { id: String, password: String },
    /// Update the list of networks. The interface asks every few seconds.
    WifiLook,
    /// Close the terminal, browser and network, and go back to starting systems.
    Leave,
    Power { action: Power },
}

#[derive(Deserialize, Clone, Copy)]
#[serde(rename_all = "snake_case")]
enum Power {
    Reboot,
    Poweroff,
    Firmware,
}

#[derive(Clone, Copy, PartialEq)]
enum Asker {
    Screen,
    Ssh,
    /// Network unlock, once the Tang server has answered. No person is asking.
    Network,
}

struct Daemon {
    settings: Arc<Settings>,
    keys: TrustedKeys,
    found: Found,
    alone: Option<(Instant, Alone)>,
    /// A root shell, browser or network may be running, and could record a
    /// passphrase. Until recovery is closed, none is accepted and no disk is read.
    recovery: bool,
    /// Recovery has been open since the computer started, so the keys for SSH and
    /// network unlock were deleted on purpose.
    had_recovery: bool,
    /// Only for the log, which the tests and timings go by.
    menu_up: bool,
    /// Waiting for the menu password. No disk is looked at until then.
    shut: bool,
    /// Wrong passwords in a row. Each makes the next answer slower.
    failures: u32,
    wifi: Option<Wifi>,
}

/// Someone who asked, and is waiting for the answer. `request` is None if it could
/// not be understood, which they are told in their turn.
struct Call {
    stream: UnixStream,
    asker: Asker,
    request: Option<Request>,
}

/// What to do once the reply has been sent. These end the menu, which could then
/// no longer answer.
enum After {
    Nothing,
    Kexec,
    Power(Power),
}

fn main() -> Result<()> {
    let settings: Settings = serde_json::from_slice(&fs::read("/etc/mistral/settings.json")?)?;
    let keys = TrustedKeys::parse(&settings.trusted_keys)?;
    fs::create_dir_all(RUN)?;

    let path = format!("{RUN}/daemon.sock");
    let _ = fs::remove_file(&path);
    let listener = UnixListener::bind(&path)?;
    chown(&path, Some(settings.ui_uid), settings.socket_gid)?;
    fs::set_permissions(&path, fs::Permissions::from_mode(if settings.socket_gid.is_some() { 0o660 } else { 0o600 }))?;
    // Systemd starts the screen after this. Drawing takes as long as the TPM does
    // below, so both should happen at once.
    notify_ready();
    // The TPM gives out the network's keys only until it is told that the start is
    // over. That has to come first: afterwards, someone may reach a root shell.
    if settings.socket_gid.is_some() {
        if let Err(e) = systemctl(&["start", "mistral-keys.service"]) {
            eprintln!("keys: {e:#}");
        }
    }

    let mut d = Daemon::new(settings, keys);
    // Usually done by the time the interface asks. A locked menu touches no disk.
    if !d.shut {
        let waiting;
        (d, waiting) = d.look_first(&listener)?;
        for call in waiting {
            if let Err(e) = d.serve(call) {
                eprintln!("request: {e:#}");
            }
        }
    }
    loop {
        let r = if asked(&listener, d.alone.as_ref().map(|a| a.0))? {
            receive(&listener, &d.settings).and_then(|call| d.serve(call))
        } else {
            d.act_alone()
        };
        if let Err(e) = r {
            eprintln!("request: {e:#}");
        }
    }
}

/// Waits for a request, until `end` at the latest.
fn asked(listener: &UnixListener, end: Option<Instant>) -> Result<bool> {
    use rustix::event::{poll, PollFd, PollFlags, Timespec};
    loop {
        let left = end.map(|e| e.saturating_duration_since(Instant::now()));
        let wait = left.map(|l| Timespec { tv_sec: l.as_secs() as _, tv_nsec: l.subsec_nanos() as _ });
        match poll(&mut [PollFd::new(listener, PollFlags::IN)], wait.as_ref()) {
            Err(rustix::io::Errno::INTR) => {}
            r => return Ok(r? > 0),
        }
    }
}

fn receive(listener: &UnixListener, settings: &Settings) -> Result<Call> {
    let (stream, _) = listener.accept()?;
    let peer = rustix::net::sockopt::socket_peercred(&stream)?;
    let asker = match peer.uid.as_raw() {
        uid if uid == settings.ui_uid => Asker::Screen,
        uid if Some(uid) == settings.ssh_uid => Asker::Ssh,
        uid if Some(uid) == settings.network_uid => Asker::Network,
        uid => bail!("refused uid {uid}"),
    };
    stream.set_read_timeout(Some(Duration::from_secs(5)))?;
    let mut line = Zeroizing::new(String::new());
    BufReader::new((&stream).take(MAX_REQUEST)).read_line(&mut line)?;
    Ok(Call { request: serde_json::from_str(&line).ok(), stream, asker })
}

fn reply(mut stream: &UnixStream, reply: &Value) -> Result<()> {
    Ok(stream.write_all(format!("{reply}\n").as_bytes())?)
}

fn notify_ready() {
    if let Some(p) = std::env::var_os("NOTIFY_SOCKET") {
        if let Ok(s) = std::os::unix::net::UnixDatagram::unbound() {
            let _ = s.send_to(b"READY=1", p);
        }
    }
}

fn systemctl(args: &[&str]) -> Result<()> {
    let s = Command::new("systemctl").args(args).stdin(Stdio::null()).status()?;
    ensure!(s.success(), "systemctl {} failed", args.join(" "));
    Ok(())
}

impl Daemon {
    fn new(settings: Settings, keys: TrustedKeys) -> Self {
        Daemon {
            shut: settings.lock_password_hash.is_some(), settings: Arc::new(settings), keys, found: Found::default(),
            alone: None, recovery: false, had_recovery: false, menu_up: false, failures: 0, wifi: None,
        }
    }

    fn serve(&mut self, Call { stream, asker, request }: Call) -> Result<()> {
        let (answer, after) = match request {
            None => (json!({"error": "bad request"}), After::Nothing),
            Some(req) => match self.handle(req, asker) {
                Ok((v, a)) => (json!({"ok": v}), a),
                Err(e) => {
                    eprintln!("refused: {e:#}");
                    (json!({"error": format!("{e:#}")}), After::Nothing)
                }
            },
        };
        reply(&stream, &answer)?;
        drop(stream);
        match after {
            After::Nothing => Ok(()),
            After::Kexec => self.jump(),
            After::Power(p) => systemctl(match p {
                Power::Reboot => &["reboot"],
                Power::Poweroff => &["poweroff"],
                Power::Firmware => &["reboot", "--firmware-setup"],
            }),
        }
    }

    fn handle(&mut self, req: Request, asker: Asker) -> Result<(Value, After)> {
        match asker {
            Asker::Screen => ensure!(!self.shut || matches!(req, Request::Status | Request::Enter { .. }), "The menu is locked"),
            // Even while the screen is locked: whoever has the SSH key was let in
            // by the owner, as with the menu password.
            Asker::Ssh => ensure!(matches!(req, Request::Look | Request::Unlock { .. } | Request::Boot { cmdline: None, .. }), "Not allowed over SSH"),
            Asker::Network => ensure!(matches!(req, Request::Look | Request::Unlock { .. }), "Not allowed over the network"),
        }
        if asker == Asker::Screen && !std::mem::replace(&mut self.menu_up, true) {
            eprintln!("the menu is up");
        }
        let first = self.found.seen.is_empty();
        // Someone is there, so nothing starts by itself. The interface sends the
        // other two on its own.
        if asker == Asker::Ssh || asker == Asker::Screen && !matches!(req, Request::Status | Request::Look) {
            self.alone = None;
        }
        match req {
            Request::Status | Request::Stay => {}
            Request::Enter { password } => {
                if let Some(hash) = self.settings.lock_password_hash.clone().filter(|_| self.shut) {
                    self.check(&hash, password, "Wrong password")?;
                    self.shut = false;
                    eprintln!("menu unlocked");
                }
            }
            Request::Look => {
                self.clean()?;
                if first { self.first_look()? } else { self.look()? }
                // Whoever connects over SSH chooses for themselves. A locked menu
                // starts only what network unlock opens.
                if asker == Asker::Ssh || self.shut {
                    self.alone = None;
                }
            }
            Request::Unlock { dataset, passphrase } => {
                let pass = Zeroizing::new(passphrase);
                self.clean()?;
                let default = self.found.locked.iter().find(|l| l.dataset == dataset && l.supported).context("Unknown dataset")?.default;
                if dataset.starts_with("/dev/") {
                    self.open_volume(&dataset, pass)?;
                } else {
                    zfs::load_key(&dataset, pass.as_bytes())?;
                    self.found.passphrases.insert(dataset.clone(), pass);
                    self.refresh()?;
                }
                eprintln!("unlocked {dataset}");
                self.found.unlocked_from_afar |= asker != Asker::Screen;
                if default && asker != Asker::Ssh {
                    self.count_down();
                }
            }
            Request::OpenPartition { device } => {
                self.clean()?;
                self.open_partition(&device)?;
            }
            Request::Other { id } => {
                efi::set_next(id)?;
                self.release()?;
                return Ok((json!({}), After::Power(Power::Reboot)));
            }
            Request::Boot { source, id, cmdline, password } => {
                self.clean()?;
                self.prepare(&source, &id, cmdline, password)?;
                return Ok((json!({}), After::Kexec));
            }
            Request::Terminal { password } => {
                self.recover(password)?;
                systemctl(&["start", "--no-block", "mistral-terminal.service"])?;
            }
            Request::Browser { password } => {
                self.recover(password)?;
                systemctl(&["start", "mistral-network.target"])
                    .map_err(|_| anyhow::anyhow!("No network. Plug in a cable, or join one under Network."))?;
                systemctl(&["start", "--no-block", "mistral-browser.service"])?;
            }
            Request::WifiScan { password } => self.wifi_scan(password)?,
            Request::WifiJoin { id, password } => self.wifi_join(&id, password)?,
            Request::WifiLook => self.wifi_look()?,
            Request::Leave => {
                if self.recovery {
                    self.leave()?;
                    self.look()?;
                }
            }
            Request::Power { action } => return Ok((json!({}), After::Power(action))),
        }
        Ok((self.status(asker), After::Nothing))
    }

    fn status(&self, asker: Asker) -> Value {
        // SSH may have had the disks looked at while the screen is locked.
        let hide = self.shut && asker == Asker::Screen;
        let mut status = if hide { json!(Found::default()) } else { json!(self.found) };
        let rest = json!({
            "version": self.settings.version,
            "gpu": self.settings.gpu,
            "secure_boot": efi::secure_boot(),
            "config": self.settings.interface,
            "rescue_password": self.settings.rescue_password_hash.is_some() && !self.recovery,
            "wifi": self.wifi,
            "online": online(&fs::read_to_string("/proc/net/route").unwrap_or_default(), &fs::read_to_string("/proc/net/ipv6_route").unwrap_or_default()),
            "recovery": self.recovery,
            "screen_locked": self.shut,
            "others": if self.shut { vec![] } else { efi::others() },
            "default": self.settings.default.as_ref().map(|d| &d.root),
            "starting": match &self.alone {
                Some((at, Alone::Start { source, id })) if !hide => json!({"source": source, "id": id, "ms": at.saturating_duration_since(Instant::now()).as_millis() as u64}),
                _ => Value::Null,
            },
        });
        status.as_object_mut().expect("an object").extend(rest.as_object().cloned().unwrap_or_default());
        status
    }

    fn clean(&self) -> Result<()> {
        ensure!(!self.recovery, "Close recovery first");
        Ok(())
    }

    fn authorise(&mut self, password: String) -> Result<()> {
        // The password was given when recovery was opened.
        if self.recovery {
            return Ok(());
        }
        let Some(hash) = self.settings.rescue_password_hash.clone() else { return Ok(()) };
        self.check(&hash, password, "Wrong rescue password")
    }

    fn check(&mut self, hash: &str, password: String, wrong: &'static str) -> Result<()> {
        let password = Zeroizing::new(password);
        let hash = PasswordHash::new(hash).map_err(|e| anyhow::anyhow!("password hash: {e}"))?;
        if Argon2::default().verify_password(password.as_bytes(), &hash).is_err() {
            self.failures += 1;
            sleep(Duration::from_secs(self.failures.min(10).into()));
            bail!(wrong);
        }
        self.failures = 0;
        Ok(())
    }
}
