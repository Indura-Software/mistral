//! The terminal, browser and network. None of them runs while the menu holds a
//! passphrase, because a root shell or a hole in the browser could read it.

use super::*;
use anyhow::Context;
use mistral::wifi;
use serde::Serialize;

#[derive(Serialize)]
pub struct Wifi {
    #[serde(skip)]
    pub interface: String,
    pub networks: Vec<wifi::Network>,
    pub connected: Option<String>,
}

/// Stops the network, and makes sure of it. A program that uses one of its sockets
/// at that moment starts it again and cancels the stop. So the sockets go first,
/// and it is tried more than once.
fn network_off() -> Result<()> {
    for attempt in 0..5 {
        sleep(Duration::from_millis(200 * attempt));
        let stopped = systemctl(&["stop", "systemd-networkd*.socket", "systemd-resolved*.socket"])
            .and_then(|()| systemctl(&["stop", "mistral-network.target", "systemd-networkd-wait-online.service",
                "systemd-timesyncd.service", "systemd-resolved.service", "systemd-networkd.service"]));
        // Succeeds if either of them is active.
        let running = Command::new("systemctl").args(["is-active", "--quiet", "systemd-networkd.service", "systemd-resolved.service"]).status()?;
        if stopped.is_ok() && !running.success() {
            return Ok(());
        }
        eprintln!("the network did not stop, trying again");
    }
    bail!("The network could not be turned off. Try again, or restart the computer.")
}

impl Daemon {
    /// Opens recovery. It lets go of every pool and key first: a root shell could
    /// read the keys, and has to import the pools again anyway, for writing. SSH and
    /// network unlock stay off until the next start, for the same reason.
    pub fn recover(&mut self, password: String) -> Result<()> {
        self.authorise(password)?;
        if !self.recovery {
            if self.settings.socket_gid.is_some() {
                systemctl(&["stop", "mistral-ssh*.socket", "mistral-ssh@*.service", "mistral-network-unlock*.service"])?;
                let _ = (fs::remove_file(SSH_KEY), fs::remove_file(NETWORK_KEY));
            }
            self.release()?;
            self.recovery = true;
            self.had_recovery = true;
        }
        Ok(())
    }

    /// Ends everything recovery started, before a passphrase is typed again.
    pub fn leave(&mut self) -> Result<()> {
        systemctl(&["stop", "mistral-terminal.service", "mistral-browser.service", "mistral-wifi@*.service"])?;
        for link in fs::read_dir("/sys/class/net")?.flatten().filter(|l| l.file_name() != "lo") {
            let _ = Command::new("networkctl").arg("down").arg(link.file_name()).stderr(Stdio::null()).status();
        }
        network_off()?;
        self.wifi = None;
        let loaded = fs::read_to_string("/proc/modules")?;
        for name in loaded.lines().filter_map(|l| l.split(' ').next()).filter(|n| self.settings.wifi_modules.iter().any(|w| w == n)) {
            // The next kernel starts without a reset of the hardware, and its driver
            // expects the adapter as it was at power-on.
            let _ = Command::new("modprobe").args(["-q", "-r", name]).status();
        }
        // Disks the shell left mounted, innermost first. The menu's own files are on
        // a loop device.
        let mounts = fs::read_to_string("/proc/mounts")?;
        for line in mounts.lines().rev().filter(|l| l.starts_with("/dev/") && !l.starts_with("/dev/loop")) {
            let at = line.split(' ').nth(1).unwrap_or_default().replace("\\040", " ");
            let ok = Command::new("umount").args(["--", &at]).stderr(Stdio::null()).status()?;
            ensure!(ok.success(), "{at} is still in use");
        }
        self.release()?;
        self.recovery = false;
        eprintln!("recovery closed");
        Ok(())
    }

    pub fn wifi_scan(&mut self, password: String) -> Result<()> {
        self.recover(password)?;
        let interface = wifi::start_adapter(&self.settings.wifi_modules)?;
        systemctl(&["start", &format!("mistral-wifi@{interface}.service")])?;
        let control = wifi::Control::open(&interface)?;
        let networks = control.scan()?;
        eprintln!("Wi-Fi: {} networks in range", networks.len());
        self.wifi = Some(Wifi { networks, connected: control.connected()?, interface });
        Ok(())
    }

    pub fn wifi_join(&mut self, id: &str, password: String) -> Result<()> {
        let password = Zeroizing::new(password);
        // Only `wifi_scan` sets this, after it has checked the password.
        let w = self.wifi.as_mut().context("Look for networks first")?;
        let n = w.networks.iter().find(|n| n.id == id).context("That network is no longer listed")?;
        let control = wifi::Control::open(&w.interface)?;
        w.connected = None;
        control.join(n, &password)?;
        w.connected = Some(n.name.clone());
        // Otherwise the address from the last network would count as being online.
        systemctl(&["start", "systemd-networkd.service"])?;
        let _ = Command::new("networkctl").args(["reconfigure", &w.interface]).status();
        systemctl(&["restart", "systemd-networkd-wait-online.service"])
            .and_then(|()| systemctl(&["start", "mistral-network.target"]))
            .map_err(|_| anyhow::anyhow!("Joined {}, but it did not give this computer an address.", n.name))?;
        Ok(())
    }

    pub fn wifi_look(&mut self) -> Result<()> {
        let w = self.wifi.as_mut().context("Look for networks first")?;
        let control = wifi::Control::open(&w.interface)?;
        w.networks = control.refresh()?;
        w.connected = control.connected()?;
        Ok(())
    }
}

/// Whether there is a default route, by cable or Wi-Fi: a way out of the local
/// network. It does not show that anything out there answers.
pub fn online(v4: &str, v6: &str) -> bool {
    let column = |line: &str, n: usize| line.split_whitespace().nth(n).unwrap_or_default().to_owned();
    v4.lines().skip(1).any(|l| column(l, 1) == "00000000" && column(l, 7) == "00000000")
        || v6.lines().any(|l| column(l, 1) == "00" && column(l, 0).bytes().all(|b| b == b'0') && column(l, 9) != "lo")
}
