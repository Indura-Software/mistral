//! What is on the disks, and starting it.

use super::*;
use anyhow::Context;
use mistral::{disks::{self, Partition}, files, kexec, luks, manifest::{self, Manifest}};
use serde::Serialize;
use std::{collections::HashMap, path::{Path, PathBuf}};

#[derive(Clone)]
pub struct Entry {
    /// Where its files are: a dataset, or a partition under /dev.
    pub source: String,
    pub manifest: Manifest,
}

#[derive(Serialize)]
pub struct Locked {
    /// An encryption root, or a LUKS partition under /dev.
    pub dataset: String,
    pub supported: bool,
    /// The system this menu was installed by is in it.
    pub default: bool,
    /// What udev found, for LUKS.
    pub partition: Option<Partition>,
}

/// A LUKS partition that has been unlocked.
pub struct Volume {
    pub partition: Partition,
    /// The whole of it, decrypted.
    pub mapping: String,
    /// Where its filesystems are: the same, or logical volumes.
    pub inside: Vec<String>,
    /// Those of them that are not listed, such as /home beside a root filesystem.
    pub beside: Vec<String>,
    /// See `luks::identity`.
    pub identity: String,
}

/// A partition that can be looked at. Mounting a filesystem exposes kernel code to
/// whoever wrote it, so each one is opened only when it is chosen.
#[derive(Serialize)]
pub struct Listed {
    #[serde(flatten)]
    pub partition: Partition,
    /// The LUKS partition it is in.
    pub inside: Option<Partition>,
    pub opened: bool,
    /// Why it cannot be read, if it cannot.
    pub damaged: Option<String>,
}

/// What is on the disks, and what has been unlocked there.
#[derive(std::default::Default, Serialize)]
pub struct Found {
    #[serde(serialize_with = "listed")]
    pub entries: Vec<Entry>,
    pub locked: Vec<Locked>,
    pub partitions: Vec<Listed>,
    pub failed: Vec<zfs::Failed>,
    pub notes: Vec<String>,
    /// What was plugged in at the last look, to tell whether anything has changed.
    #[serde(skip)]
    pub seen: Vec<u8>,
    #[serde(skip)]
    pub volumes: Vec<Volume>,
    /// By encryption root, or the identity of a volume.
    #[serde(skip)]
    pub passphrases: HashMap<String, Zeroizing<String>>,
    /// Something was unlocked over the network, so whoever is at the keyboard may
    /// not know its passphrase, and must not get a root shell out of it.
    #[serde(skip)]
    pub unlocked_from_afar: bool,
}

const ENTRIES: &str = "var/mistral/entries";

impl Daemon {
    pub fn look(&mut self) -> Result<()> {
        if disks::snapshot()? == self.found.seen {
            return Ok(());
        }
        // A new disk is listed before udev has worked out what is on it.
        settle();
        // Taken before looking, so that whatever changes meanwhile is noticed next time.
        let seen = disks::snapshot()?;
        (self.found.notes, self.found.failed) = zfs::import_all()?;
        self.note_what_is_off();
        self.look_at_partitions()?;
        self.refresh()?;
        self.found.seen = seen;
        eprintln!("disks: {} partitions, {} locked, {} entries", self.found.partitions.len(), self.found.locked.len(), self.found.entries.len());
        Ok(())
    }

    /// Tells whoever is at the screen what they would otherwise find out too late.
    fn note_what_is_off(&mut self) {
        for (uid, key, what) in [(self.settings.ssh_uid, SSH_KEY, "SSH"), (self.settings.network_uid, NETWORK_KEY, "Network unlock")] {
            if uid.is_some() && !self.had_recovery && !Path::new(key).exists() {
                eprintln!("{what} is off: no key");
                self.found.notes.push(format!("{what} is off: the TPM could not provide its key."));
            }
        }
        if efi::started_from_previous() {
            self.found.notes.push("This is the previous menu, kept in case a new one does not start.".into());
        }
    }

    /// Lists the partitions again. What has been opened stays open while its disk is
    /// there, so that plugging in another one does not ask for passphrases again.
    fn look_at_partitions(&mut self) -> Result<()> {
        let encrypted = disks::encrypted()?;
        for gone in self.found.volumes.extract_if(.., |v| !encrypted.contains(&v.partition)) {
            self.found.passphrases.remove(&gone.identity);
            if let Err(e) = luks::close(&gone.mapping, &gone.inside) {
                eprintln!("{}: {e:#}", gone.partition.device);
            }
        }
        let mut before = std::mem::take(&mut self.found.partitions);
        self.found.partitions = disks::list()?.into_iter().filter(|p| !self.found.volumes.iter().any(|v| v.beside.contains(&p.device))).map(|partition| {
            if let Some(i) = before.iter().position(|b| b.partition == partition) {
                return before.swap_remove(i);
            }
            self.found.entries.retain(|e| e.source != partition.device);
            let damaged = partition.filesystem.is_empty().then(|| "It has no readable filesystem.".to_string());
            let inside = self.found.volumes.iter().find(|v| v.inside.contains(&partition.device)).map(|v| v.partition.clone());
            Listed { partition, inside, opened: false, damaged }
        }).collect();
        self.found.entries.retain(|e| !is_partition(&e.source) || self.found.partitions.iter().any(|p| p.partition.device == e.source));
        Ok(())
    }

    /// Lets go of every pool and key, before something else gets the disks.
    pub fn release(&mut self) -> Result<()> {
        self.found = Found::default();
        zfs::export_all()?;
        luks::close_all()
    }

    /// Reads the entries of every dataset that is open by now, and lists the rest as
    /// locked.
    pub fn refresh(&mut self) -> Result<()> {
        let sets = zfs::datasets()?;
        self.found.entries.retain(|e| is_partition(&e.source));
        self.found.locked.clear();
        for d in sets.iter().filter(|d| d.hinted) {
            match &d.encryption_root {
                Some(root) if !d.key_loaded => self.want_key(root, d.passphrase),
                _ => match self.read_entries(&d.name, true) {
                    Ok(e) => self.found.entries.extend(e),
                    Err(e) => self.found.notes.push(format!("{}: {e:#}", d.name)),
                },
            }
        }
        // /nix may be readable while the root it boots into is still locked.
        let roots: Vec<_> = self.found.entries.iter().map(|e| e.manifest.root.dataset.clone()).collect();
        for d in sets.iter().filter(|d| roots.contains(&d.name) && !d.key_loaded) {
            if let Some(root) = &d.encryption_root {
                self.want_key(root, d.passphrase);
            }
        }
        let default = self.settings.default.as_ref().and_then(|d| fs::canonicalize(d.luks.as_ref()?).ok());
        for p in disks::encrypted()?.into_iter().filter(|p| !self.found.volumes.iter().any(|v| v.partition == *p)) {
            let default = default.is_some() && fs::canonicalize(&p.device).ok() == default;
            self.found.locked.push(Locked { dataset: p.device.clone(), supported: true, default, partition: Some(p) });
        }
        self.sort();
        Ok(())
    }

    /// Unlocks a LUKS partition and looks inside.
    pub fn open_volume(&mut self, device: &str, passphrase: Zeroizing<String>) -> Result<()> {
        let partition = disks::encrypted()?.into_iter().find(|p| p.device == device).context("That partition is no longer there")?;
        let identity = luks::identity(device)?;
        ensure!(self.found.volumes.iter().all(|v| v.identity != identity), "Another copy of it is open. Disconnect one of them.");
        let mapping = luks::open(device, &identity, passphrase.as_bytes())?;
        settle();
        self.found.volumes.push(Volume { partition, mapping: mapping.clone(), inside: vec![mapping], beside: vec![], identity: identity.clone() });
        self.found.passphrases.insert(identity.clone(), passphrase);
        let r = self.look_inside(&identity);
        if r.is_err() {
            if let Some(v) = self.found.volumes.pop_if(|v| v.identity == identity) {
                self.found.passphrases.remove(&identity);
                luks::close(&v.mapping, &v.inside)?;
            }
            self.look_at_partitions()?;
        }
        self.refresh()?;
        r
    }

    /// Opens every filesystem in the volume that was unlocked last. If any has
    /// something to start, the others, such as /home, are not listed.
    fn look_inside(&mut self, identity: &str) -> Result<()> {
        let volume = self.found.volumes.last_mut().filter(|v| v.identity == identity).context("The volume is gone")?;
        if disks::is_volume_group(&volume.mapping)? {
            volume.inside = luks::start_group(&volume.mapping)?;
            settle();
        }
        let inside = volume.inside.clone();
        self.look_at_partitions()?;
        let found: Vec<_> = self.found.partitions.iter().map(|p| p.partition.device.clone()).filter(|d| inside.contains(d)).collect();
        ensure!(!found.is_empty(), "There is no filesystem in it that the menu can open.");
        let mut problem = None;
        for device in &found {
            if let Err(e) = self.open_partition(device) {
                eprintln!("{device}: {e:#}");
                problem = Some(e);
            }
        }
        let starts = |d: &String| self.found.entries.iter().any(|e| e.source == *d);
        if !found.iter().any(starts) {
            return problem.map_or(Ok(()), Err);
        }
        let beside = found.iter().filter(|d| !starts(d)).cloned().collect();
        self.found.volumes.last_mut().context("The volume is gone")?.beside = beside;
        self.look_at_partitions()
    }

    pub fn open_partition(&mut self, device: &str) -> Result<()> {
        let at = self.found.partitions.iter().position(|p| p.partition.device == device).context("That partition is no longer listed")?;
        self.found.entries.retain(|e| e.source != device);
        if self.found.partitions[at].damaged.is_some() {
            return Ok(());
        }
        eprintln!("opening {device}");
        let found = match self.read_entries(device, false) {
            Err(e) if e.is::<disks::Damaged>() => {
                eprintln!("damaged: {device}");
                self.found.partitions[at].damaged = Some(e.to_string());
                return Ok(());
            }
            r => r?,
        };
        eprintln!("opened {device}: {} entries", found.len());
        self.found.partitions[at].opened = true;
        self.found.entries.extend(found);
        self.sort();
        Ok(())
    }

    pub fn sort(&mut self) {
        // The first row is what Enter and the countdown start. So the newest comes
        // first, and the plain system before its specialisations.
        self.found.entries.sort_by(|a, b| {
            let (a, b) = (&a.manifest, &b.manifest);
            b.generation.cmp(&a.generation).then_with(|| a.specialisation.cmp(&b.specialisation))
        });
        self.found.notes.sort();
        self.found.notes.dedup();
    }

    pub fn want_key(&mut self, root: &str, supported: bool) {
        if !self.found.locked.iter().any(|l| l.dataset == root) {
            let default = self.settings.default.as_ref().is_some_and(|d| format!("{}/", d.root).starts_with(&format!("{root}/")));
            self.found.locked.push(Locked { dataset: root.into(), supported, default, partition: None });
        }
    }

    /// `expected`: this place was marked as holding entries, so none is an error.
    pub fn read_entries(&mut self, source: &str, expected: bool) -> Result<Vec<Entry>> {
        let at = PathBuf::from(RUN).join("mnt");
        mount(source, &at)?;
        // Some damaged filesystems still mount, and fail only when read.
        let top = fs::read_dir(&at).and_then(|d| d.into_iter().try_for_each(|e| e.map(drop)));
        let r = match nix_prefix(&at) {
            _ if is_partition(source) && top.as_ref().is_err_and(disks::is_damage) => Err(disks::Damaged.into()),
            Some(prefix) => self.read_mounted(source, &at, prefix),
            None if expected => Err(anyhow::anyhow!("no boot entries")),
            None => Ok(vec![]),
        };
        let left = umount(source, &at);
        let entries = r?;
        left?;
        Ok(entries)
    }

    pub fn read_mounted(&mut self, source: &str, at: &Path, prefix: &str) -> Result<Vec<Entry>> {
        let dir = format!("{prefix}{ENTRIES}");
        let mut out = vec![];
        let mut rejected = 0;
        for name in files::list_in(at, &dir, 2000)? {
            let Some(stem) = name.strip_suffix(".json") else { continue };
            let opened = files::read_limited(at, &format!("{dir}/{name}"), manifest::MAX_BYTES)
                .and_then(|body| Ok((body, files::read_limited(at, &format!("{dir}/{stem}.sig"), manifest::MAX_SIGNATURE)?)))
                .and_then(|(body, sig)| self.keys.open(&body, &sig));
            match opened {
                Ok(manifest) => out.push(Entry { source: source.into(), manifest }),
                Err(e) => {
                    eprintln!("{source}: rejected an entry: {e:#}");
                    rejected += 1;
                }
            }
        }
        if rejected > 0 {
            self.found.notes.push(format!("{rejected} boot entries on {source} are not signed by a trusted key and were hidden."));
        }
        Ok(out)
    }

    pub fn prepare(&mut self, source: &str, id: &str, edited: Option<String>, password: String) -> Result<()> {
        let e = self.found.entries.iter().find(|e| e.source == source && e.manifest.id() == id).context("Unknown entry")?.clone();
        let m = &e.manifest;
        let edited = edited.filter(|c| *c != m.cmdline);
        if let Some(line) = &edited {
            manifest::check_cmdline(line)?;
            ensure!(!self.found.unlocked_from_afar, "It was unlocked over the network. Restart to edit its parameters.");
            // Parameters can open a root shell. An encrypted system has had its
            // passphrase typed for that. For any other, it takes the password of the
            // recovery terminal, which gives the same shell.
            if m.root.lock().is_none() {
                self.authorise(password)?;
            }
            eprintln!("starting with edited kernel parameters");
        }

        let extra = self.key_for(&e)?;
        let at = PathBuf::from(RUN).join("mnt");
        mount(&e.source, &at)?;
        let blobs = (|| {
            let prefix = nix_prefix(&at).context("The boot entries are gone")?;
            let local = |p: &str| format!("{prefix}{}", p.trim_start_matches("/nix/"));
            Ok::<_, anyhow::Error>((
                kexec::verified_copy(&at, &local(&m.kernel.path), &m.kernel)?,
                kexec::verified_copy(&at, &local(&m.initrd.path), &m.initrd)?,
            ))
        })();
        let left = umount(&e.source, &at);
        let (kernel, mut initrd) = blobs?;
        left?;
        eprintln!("checked the kernel");
        kexec::load(&kernel, &mut initrd, extra, edited.as_deref().unwrap_or(&m.cmdline))?;
        eprintln!("loaded the kernel");
        Ok(())
    }

    /// The passphrase to hand to the next system, packed for its initrd. None if its
    /// root is not encrypted.
    ///
    /// A signed entry can be copied to another disk, and ZFS does not authenticate
    /// names. So a disk can have a genuine entry beside a plaintext root by the same
    /// name, which would get the passphrase. Hence the check that the root really is
    /// on what the passphrase opened.
    fn key_for(&self, e: &Entry) -> Result<Option<Zeroizing<Vec<u8>>>> {
        let root = &e.manifest.root;
        let archive = match (&root.encryption_root, &root.luks) {
            (None, None) => return Ok(None),
            (None, Some(identity)) => {
                let volume = self.found.volumes.iter().find(|v| v.inside.contains(&e.source)).context("The root filesystem should be encrypted but is not. Refusing to boot.")?;
                ensure!(volume.identity == *identity, "It was signed for another encrypted volume. Refusing to boot.");
                let pass = self.found.passphrases.get(identity).context("Unlock it first")?;
                kexec::key_archive("luks", identity, pass.as_bytes())
            }
            (Some(_), _) => {
                let sets = zfs::datasets()?;
                let set = sets.iter().find(|d| d.name == root.dataset).context("The root dataset is missing")?;
                let actual = set.encryption_root.as_deref().context("The root dataset should be encrypted but is not. Refusing to boot.")?;
                ensure!(set.key_loaded, "Unlock {actual} first");
                let pass = self.found.passphrases.get(actual).with_context(|| format!("Unlock {actual} first"))?;
                kexec::key_archive("dataset", actual, pass.as_bytes())
            }
        };
        Ok(Some(Zeroizing::new(archive)))
    }

    /// Leaves for the kernel that `prepare` loaded. Returns only if that fails.
    pub fn jump(&mut self) -> Result<()> {
        self.release()?;
        eprintln!("released the disks");
        let _ = systemctl(&["stop", "mistral-session.service"]);
        eprintln!("stopped the menu");
        // kexec does not reset the graphics card, so unload its driver. NVIDIA's
        // GSP firmware would keep running, and the next driver could not start. The
        // text console uses the driver too, and has to be detached first.
        for vt in fs::read_dir("/sys/class/vtconsole").into_iter().flatten().flatten() {
            if fs::read_to_string(vt.path().join("name")).is_ok_and(|n| n.contains("frame buffer")) {
                let _ = fs::write(vt.path().join("bind"), "0");
            }
        }
        for m in &self.settings.gpu_modules {
            let _ = Command::new("modprobe").args(["-r", m]).status();
        }
        eprintln!("switching");
        Err(kexec::exec())
    }
}

/// Where the installed system's /nix is on this filesystem. It can be a root
/// filesystem, a /nix of its own, or btrfs, where only the top level is mounted and
/// subvolumes have one of the usual names.
fn nix_prefix(at: &Path) -> Option<&'static str> {
    ["nix/", "", "@/nix/", "@nix/", "root/nix/"].into_iter().find(|p| {
        files::open_dir_in(at, &format!("{p}{ENTRIES}")).is_ok()
    })
}

fn settle() {
    let _ = Command::new("udevadm").args(["settle", "--timeout=5"]).status();
}

/// What the interface is told about each entry. Less than there is, because it
/// decides nothing by hashes and paths.
fn listed<S: serde::Serializer>(entries: &[Entry], s: S) -> Result<S::Ok, S::Error> {
    s.collect_seq(entries.iter().map(|e| json!({
        "source": e.source,
        "id": e.manifest.id(),
        "generation": e.manifest.generation,
        "specialisation": e.manifest.specialisation,
        "label": e.manifest.label,
        "created": e.manifest.created,
        "cmdline": e.manifest.cmdline,
        "root": e.manifest.root.dataset,
        "encrypted": e.manifest.root.lock().is_some(),
    })))
}

fn is_partition(source: &str) -> bool {
    source.starts_with("/dev/")
}

fn mount(source: &str, at: &Path) -> Result<()> {
    // An earlier `umount` failed because something still used it. Perhaps nothing
    // does by now.
    if files::is_mounted(at)? {
        files::umount(at).context("The last system that was opened is still in use")?;
    }
    if is_partition(source) { disks::mount(source, at) } else { zfs::mount(source, at) }
}

/// A failure stops the start: the next system would find a disk that is in use.
fn umount(source: &str, at: &Path) -> Result<()> {
    if is_partition(source) { disks::umount(source, at) } else { files::umount(at) }.map_err(|e| {
        eprintln!("{source}: {e:#}");
        anyhow::anyhow!("{source} is still in use. Try again.")
    })
}
