//! Joining a Wi-Fi network through wpa_supplicant's control socket.
//!
//! Drivers and wpa_supplicant parse whatever is in the air. So none of this runs
//! until the menu has let go of every disk passphrase, and it accepts none until
//! all of it has stopped.

use crate::manifest::hex;
use anyhow::{bail, ensure, Context, Result};
use serde::Serialize;
use std::{
    fs,
    os::unix::net::UnixDatagram,
    path::{Path, PathBuf},
    process::Command,
    thread::sleep,
    time::{Duration, Instant},
};
use zeroize::Zeroizing;

const CONTROL: &str = "/run/mistral-wifi/ctl";
const CLIENT: &str = "/run/mistral/wifi-client.sock";
/// Anyone nearby can announce as many networks as they like.
const MAX_NETWORKS: usize = 200;
/// Asks wpa_supplicant for just the id, level, flags and ssid (WPA_BSS_MASK_*).
/// The rest is long, and its reply is cut off at 4 KiB.
const FIELDS: &str = "MASK=0x1881";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Security {
    Open,
    Password,
    /// Company logins and WEP.
    Unsupported,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Network {
    pub id: String,
    pub name: String,
    pub security: Security,
    /// 0 to 4.
    pub bars: u8,
    #[serde(skip)]
    ssid: Vec<u8>,
    #[serde(skip)]
    level: i32,
    #[serde(skip)]
    psk: bool,
    #[serde(skip)]
    sae: bool,
    #[serde(skip)]
    owe: bool,
}

/// Loads the drivers for whatever adapters are present, and returns the wireless
/// interface. The drivers are blacklisted, so nothing has loaded them before.
pub fn start_adapter(allowed: &[String]) -> Result<String> {
    // Some adapters only show their real device once a bus driver is loaded.
    for _ in 0..2 {
        for alias in aliases() {
            // Without the usual configuration: its blacklist would hide the match.
            let out = Command::new("modprobe").args(["-C", "/var/empty", "-R", "--", &alias]).output()?;
            for name in String::from_utf8_lossy(&out.stdout).lines().filter(|n| allowed.iter().any(|a| a == n)) {
                let _ = Command::new("modprobe").arg(name).status();
            }
        }
        let _ = Command::new("udevadm").args(["settle", "--timeout=5"]).status();
    }
    let end = Instant::now() + Duration::from_secs(8);
    loop {
        if let Some(name) = interface() {
            unblock()?;
            return Ok(name);
        }
        ensure!(Instant::now() < end, "No supported Wi-Fi adapter found. A network cable needs no setup.");
        sleep(Duration::from_millis(250));
    }
}

fn aliases() -> Vec<String> {
    let mut out: Vec<String> = ["pci", "usb", "sdio", "bcma"]
        .iter()
        .filter_map(|bus| fs::read_dir(format!("/sys/bus/{bus}/devices")).ok())
        .flatten()
        .flatten()
        .filter_map(|d| fs::read_to_string(d.path().join("modalias")).ok())
        .map(|a| a.trim().to_string())
        .collect();
    out.sort();
    out.dedup();
    out
}

fn interface() -> Option<String> {
    let mut names: Vec<String> = fs::read_dir("/sys/class/net").ok()?.flatten()
        .filter(|d| d.path().join("phy80211").exists())
        .filter_map(|d| d.file_name().into_string().ok())
        .collect();
    names.sort();
    names.into_iter().next()
}

fn unblock() -> Result<()> {
    for d in fs::read_dir("/sys/class/rfkill").into_iter().flatten().flatten() {
        let read = |f: &str| fs::read_to_string(d.path().join(f)).unwrap_or_default().trim().to_string();
        if read("type") == "wlan" {
            ensure!(read("hard") != "1", "Wi-Fi is turned off by a switch on this computer");
            let _ = fs::write(d.path().join("soft"), "0");
        }
    }
    Ok(())
}

pub struct Control {
    socket: UnixDatagram,
}

impl Drop for Control {
    fn drop(&mut self) {
        let _ = self.socket.send(b"DETACH");
        let _ = fs::remove_file(CLIENT);
    }
}

impl Control {
    pub fn open(interface: &str) -> Result<Self> {
        let _ = fs::remove_file(CLIENT);
        let socket = UnixDatagram::bind(CLIENT)?;
        socket.set_read_timeout(Some(Duration::from_secs(2)))?;
        let at: PathBuf = Path::new(CONTROL).join(interface);
        let end = Instant::now() + Duration::from_secs(8);
        while let Err(e) = socket.connect(&at) {
            ensure!(Instant::now() < end, "Wi-Fi did not start: {e}");
            sleep(Duration::from_millis(100));
        }
        let c = Self { socket };
        c.ok("ATTACH")?;
        Ok(c)
    }

    fn receive(&self) -> Result<String> {
        let mut buf = vec![0; 16 * 1024];
        let n = self.socket.recv(&mut buf)?;
        Ok(String::from_utf8_lossy(&buf[..n]).into_owned())
    }

    /// One command, one reply. Never put a request in an error: it may hold
    /// the password.
    fn ask(&self, request: &str) -> Result<String> {
        self.socket.send(request.as_bytes())?;
        let end = Instant::now() + Duration::from_secs(5);
        while Instant::now() < end {
            let r = self.receive().context("Wi-Fi stopped responding")?;
            if !r.starts_with('<') {
                return Ok(r);
            }
        }
        bail!("Wi-Fi stopped responding")
    }

    fn ok(&self, request: &str) -> Result<()> {
        let what = request.split(' ').next().unwrap_or_default();
        ensure!(self.ask(request)?.trim() == "OK", "Wi-Fi refused {what}");
        Ok(())
    }

    /// Waits for an event containing one of `names`.
    fn event(&self, names: &[&str], timeout: Duration) -> Result<Option<String>> {
        let end = Instant::now() + timeout;
        while Instant::now() < end {
            match self.receive() {
                Ok(r) if names.iter().any(|n| r.contains(n)) => return Ok(Some(r)),
                _ => {}
            }
        }
        Ok(None)
    }

    pub fn scan(&self) -> Result<Vec<Network>> {
        // The reply does not matter. "Busy" means a scan is already under way, and
        // its results will do.
        let _ = self.ask("SCAN")?;
        self.event(&["CTRL-EVENT-SCAN-RESULTS", "CTRL-EVENT-SCAN-FAILED"], Duration::from_secs(15))?;
        self.list()
    }

    /// What the last scan found, without waiting, and starts the next one.
    pub fn refresh(&self) -> Result<Vec<Network>> {
        let found = self.list()?;
        let _ = self.ask("SCAN")?;
        Ok(found)
    }

    fn list(&self) -> Result<Vec<Network>> {
        let mut found = vec![];
        let mut next = "FIRST".to_string();
        for _ in 0..MAX_NETWORKS {
            let Some(id) = field(&self.ask(&format!("BSS {next} {FIELDS}"))?, "id").map(str::to_string).filter(|i| !i.is_empty()) else { break };
            let text = self.ask(&format!("BSS ID-{id} {FIELDS}"))?;
            found.extend(parse(&text));
            next = format!("NEXT-{id}");
        }
        Ok(merge(found))
    }

    pub fn connected(&self) -> Result<Option<String>> {
        let s = self.ask("STATUS")?;
        Ok((field(&s, "wpa_state") == Some("COMPLETED")).then(|| display(&unescape(field(&s, "ssid").unwrap_or_default()))))
    }

    pub fn join(&self, n: &Network, password: &str) -> Result<()> {
        ensure!(n.security != Security::Unsupported, "This network needs a company login, or uses security that is too old");
        let settings = settings(n, password)?;
        self.ok("REMOVE_NETWORK all")?;
        let id = self.ask("ADD_NETWORK")?.trim().parse::<u32>().context("Wi-Fi refused ADD_NETWORK")?;
        let joined = (|| {
            for s in &settings {
                self.ok(&Zeroizing::new(format!("SET_NETWORK {id} {}", s.as_str())))?;
            }
            self.ok(&format!("SELECT_NETWORK {id}"))?;
            match self.event(&["CTRL-EVENT-CONNECTED", "CTRL-EVENT-SSID-TEMP-DISABLED"], Duration::from_secs(25))? {
                Some(e) if e.contains("CTRL-EVENT-CONNECTED") => Ok(()),
                Some(_) if n.security == Security::Password => bail!("Could not join {}. Check the password.", n.name),
                _ => bail!("Could not join {}", n.name),
            }
        })();
        if joined.is_err() {
            let _ = self.ok("REMOVE_NETWORK all");
        }
        joined
    }
}

/// Values for SET_NETWORK. The access point chooses the name, and commands are
/// plain text. So the name goes in as hex and the password is checked, and
/// neither can add a setting of its own.
fn settings(n: &Network, password: &str) -> Result<Vec<Zeroizing<String>>> {
    let mut out = vec![Zeroizing::new(format!("ssid {}", hex(&n.ssid)))];
    let mut set = |s: String| out.push(Zeroizing::new(s));
    if n.security == Security::Open {
        set(format!("key_mgmt {}", if n.owe { "OWE" } else { "NONE" }));
        if n.owe {
            set("ieee80211w 2".into());
        }
        return Ok(out);
    }
    ensure!(!password.is_empty() && password.len() <= 128 && !password.chars().any(char::is_control), "That cannot be a Wi-Fi password");
    // WPA2 allows only these lengths, WPA3 any. A network that offers both is
    // joined with whichever this password can be for.
    let psk = n.psk && (8..=63).contains(&password.len());
    ensure!(psk || n.sae, "Wi-Fi passwords have 8 to 63 characters");
    set(format!("key_mgmt {}", match (psk, n.sae) {
        (true, true) => "WPA-PSK WPA-PSK-SHA256 SAE",
        (true, false) => "WPA-PSK WPA-PSK-SHA256",
        _ => "SAE",
    }));
    set(format!("ieee80211w {}", if psk { 1 } else { 2 })); // WPA3 requires protected management frames
    if psk {
        set(format!("psk \"{password}\""));
    }
    if n.sae {
        set(format!("sae_password \"{password}\""));
    }
    Ok(out)
}

fn field<'a>(text: &'a str, name: &str) -> Option<&'a str> {
    text.lines().find_map(|l| l.strip_prefix(name)?.strip_prefix('='))
}

fn parse(text: &str) -> Option<Network> {
    let ssid = unescape(field(text, "ssid")?);
    if ssid.is_empty() || ssid.len() > 32 || ssid.iter().all(|b| *b == 0) {
        return None; // hidden
    }
    let flags = field(text, "flags")?;
    let level = field(text, "level")?.parse().ok()?;
    let (psk, sae, owe) = (flags.contains("PSK"), flags.contains("SAE"), flags.contains("OWE-") && !flags.contains("OWE-TRANS"));
    let security = if psk || sae {
        Security::Password
    } else if flags.contains("EAP") || flags.contains("WEP") || (flags.contains("WPA") && !owe) {
        Security::Unsupported
    } else {
        Security::Open
    };
    Some(Network {
        id: format!("{}-{security:?}", hex(&ssid)),
        name: display(&ssid),
        security, ssid, level, psk, sae, owe,
        bars: match level { -55.. => 4, -65..=-56 => 3, -75..=-66 => 2, -85..=-76 => 1, _ => 0 },
    })
}

/// One row per name and kind of security, because a network can have many access
/// points. An open one that copies a protected one's name stays a separate row,
/// or it could pass for it.
fn merge(mut found: Vec<Network>) -> Vec<Network> {
    found.sort_by_key(|n| -n.level); // so that each row shows its strongest access point
    let mut out: Vec<Network> = vec![];
    for n in found {
        match out.iter_mut().find(|o| o.id == n.id) {
            Some(o) => {
                o.psk |= n.psk;
                o.sae |= n.sae;
            }
            None => out.push(n),
        }
    }
    // By name within a strength, so rows do not jump about between scans.
    out.sort_by(|a, b| b.bars.cmp(&a.bars).then_with(|| a.name.cmp(&b.name)));
    out
}

fn display(ssid: &[u8]) -> String {
    let hidden = |c: char| c.is_control() || matches!(c, '\u{200b}'..='\u{200f}' | '\u{2028}'..='\u{202e}' | '\u{2060}'..='\u{206f}' | '\u{feff}');
    String::from_utf8_lossy(ssid).chars().map(|c| if hidden(c) { '\u{fffd}' } else { c }).collect()
}

/// Undoes wpa_supplicant's printf_encode. Its replies are text, but a network's
/// name can be any bytes.
fn unescape(s: &str) -> Vec<u8> {
    let b = s.as_bytes();
    let mut out = vec![];
    let mut i = 0;
    while i < b.len() {
        if b[i] != b'\\' || i + 1 == b.len() {
            out.push(b[i]);
            i += 1;
            continue;
        }
        i += 2;
        match b[i - 1] {
            b'n' => out.push(b'\n'),
            b'r' => out.push(b'\r'),
            b't' => out.push(b'\t'),
            b'e' => out.push(0x1b),
            b'x' => {
                if let Some(v) = b.get(i..i + 2).and_then(|h| std::str::from_utf8(h).ok()).and_then(|h| u8::from_str_radix(h, 16).ok()) {
                    out.push(v);
                    i += 2;
                }
            }
            c => out.push(c),
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn bss(ssid: &str, level: i32, flags: &str) -> Option<Network> {
        parse(&format!("id=1\nlevel={level}\nflags={flags}\nssid={ssid}\n"))
    }

    #[test]
    fn reads_scan_results() {
        let n = bss("Caf\\xc3\\xa9 \\\"1\\\"", -60, "[WPA2-PSK+SAE-CCMP][SAE-H2E][ESS]").unwrap();
        assert_eq!((n.name.as_str(), n.security, n.bars, n.psk, n.sae), ("Café \"1\"", Security::Password, 3, true, true));
        for (flags, want) in [
            ("[ESS]", Security::Open), ("[OWE-TRANS][ESS]", Security::Open), ("[WPA2-OWE-CCMP][ESS]", Security::Open),
            ("[WPA2-PSK-CCMP][WPS][ESS]", Security::Password), ("[WPA2-SAE-CCMP][ESS]", Security::Password),
            ("[WPA2-EAP-CCMP][ESS]", Security::Unsupported), ("[WEP][ESS]", Security::Unsupported),
        ] {
            assert_eq!(bss("a", -50, flags).unwrap().security, want, "{flags}");
        }
        assert!(bss("", -50, "[ESS]").is_none());
        assert!(bss("\\x00\\x00", -50, "[ESS]").is_none());
    }

    #[test]
    fn open_copy_of_a_network_is_a_separate_row() {
        let all = ["[WPA2-PSK-CCMP]", "[ESS]", "[WPA2-SAE-CCMP]"].iter().enumerate().filter_map(|(i, f)| bss("home", -40 - i as i32, f)).collect();
        let rows = merge(all);
        assert_eq!(rows.len(), 2);
        assert!(rows[0].psk && rows[0].sae && rows[1].security == Security::Open);
    }

    #[test]
    fn names_and_passwords_cannot_add_settings() {
        let n = bss("x\\nkey_mgmt NONE", -40, "[WPA2-PSK-CCMP]").unwrap();
        assert!(!n.name.contains('\n'));
        let s = settings(&n, "pass\"word 1").unwrap();
        assert!(s.iter().all(|l| !l.contains('\n')));
        assert_eq!(s.last().unwrap().as_str(), "psk \"pass\"word 1\"");
        assert!(settings(&n, "password\nkey_mgmt NONE").is_err());
        assert!(settings(&n, "short").is_err());
        assert!(settings(&bss("x", -40, "[WPA2-SAE-CCMP]").unwrap(), "short").is_ok());
    }
}
