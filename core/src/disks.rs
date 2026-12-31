//! NixOS systems on ordinary partitions.

use crate::{files, text};
use anyhow::{bail, ensure, Context, Result};
use serde::{Deserialize, Serialize};
use rustix::mount::MountFlags;
use std::{ffi::CStr, fs, io, path::Path, process::{Command, Stdio}};

/// The kernel's name for a filesystem, and the option that stops it replaying
/// its journal. Even a read-only mount may do that, and so write to the disk.
/// Not every filesystem has such an option, so `mount` also makes the device
/// read-only.
fn driver(fs: &str) -> (&str, &'static CStr) {
    match fs {
        "ext2" | "ext3" | "ext4" => ("ext4", c"noload"),
        "xfs" | "f2fs" | "nilfs2" => (fs, c"norecovery"),
        "btrfs" => (fs, c"rescue=nologreplay"),
        "ntfs" => ("ntfs3", c""),
        _ => (fs, c""),
    }
}

/// Holds something other than files, which `zfs`, `luks` or nobody opens.
fn is_container(fs: &str) -> bool {
    fs.ends_with("_member") || ["crypto_LUKS", "BitLocker", "swap", "swsuspend"].contains(&fs)
}

/// The ESP (GPT and MBR) and the Windows recovery partition. Listing them would only
/// be noise.
const NOT_SYSTEMS: [&str; 3] = ["c12a7328-f81f-11d2-ba4b-00a0c93ec93b", "0xef", "de94bba4-06d1-4d40-a16a-bfd50179d6ac"];
/// Linux (GPT and MBR), Linux root and ZFS. When nothing is recognised on one of
/// these, that is worth showing as damage; on any other type it is normal.
const SHOULD_READ: [&str; 4] = [
    "0fc63daf-8483-4772-8e79-3d69d8477de4", "0x83", "4f68bce3-e8cd-4db1-96e7-fbcaf984b709", "6a898cc3-1dd2-11b2-99a6-080020736631",
];

fn valid(dev: &str) -> bool {
    dev.strip_prefix("/dev/").is_some_and(|d| {
        !d.starts_with("loop") && !d.contains("..") && d.bytes().all(|b| b.is_ascii_alphanumeric() || b"/_-".contains(&b))
    })
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Partition {
    pub device: String,
    /// Empty when nothing could be recognised.
    pub filesystem: String,
    pub label: String,
    pub size: u64,
    /// Tells a swapped disk from the one before it, which had the same device name.
    #[serde(skip)]
    pub uuid: String,
}

fn parse(json: &[u8], wanted: fn(&str, &str) -> bool) -> Result<Vec<Partition>> {
    #[derive(Deserialize)]
    struct Listing {
        blockdevices: Vec<Row>,
    }
    #[derive(Deserialize)]
    struct Row {
        path: String,
        fstype: Option<String>,
        label: Option<String>,
        size: Option<u64>,
        parttype: Option<String>,
        uuid: Option<String>,
    }
    let mut out: Vec<Partition> = vec![];
    for r in serde_json::from_slice::<Listing>(json)?.blockdevices {
        let filesystem = r.fstype.unwrap_or_default();
        let kind = r.parttype.unwrap_or_default();
        if !valid(&r.path) || !wanted(&filesystem, &kind) || out.iter().any(|p| p.device == r.path) {
            continue;
        }
        let label = text::label(&r.label.unwrap_or_default());
        out.push(Partition { device: r.path, filesystem, label, size: r.size.unwrap_or(0), uuid: r.uuid.unwrap_or_default() });
    }
    Ok(out)
}

fn has_files(filesystem: &str, kind: &str) -> bool {
    let named = !filesystem.is_empty() && filesystem.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_');
    if named { !is_container(filesystem) && !NOT_SYSTEMS.contains(&kind) } else { filesystem.is_empty() && SHOULD_READ.contains(&kind) }
}

/// Every partition with files on it, or that should have. Mounts nothing: that
/// would expose kernel code to filesystems the user has not chosen.
pub fn list() -> Result<Vec<Partition>> {
    parse(&snapshot()?, has_files)
}

/// Every partition encrypted with LUKS.
pub fn encrypted() -> Result<Vec<Partition>> {
    parse(&snapshot()?, |filesystem, _| filesystem == "crypto_LUKS")
}

pub fn is_volume_group(device: &str) -> Result<bool> {
    Ok(parse(&snapshot()?, |filesystem, _| filesystem == "LVM2_member")?.iter().any(|p| p.device == device))
}

/// What is plugged in. The menu compares this every few seconds to notice disks
/// that come and go, so it uses udev's records and reads no disk.
pub fn snapshot() -> Result<Vec<u8>> {
    let out = Command::new("lsblk").args(["--json", "--bytes", "--list", "-o", "PATH,FSTYPE,LABEL,SIZE,PARTTYPE,UUID"]).stdin(Stdio::null()).output()?;
    ensure!(out.status.success(), "lsblk failed");
    Ok(out.stdout)
}

/// The partition itself is at fault, and trying again will not help. A type of
/// its own, so that the caller can mark it in the list.
#[derive(Debug)]
pub struct Damaged;

impl std::fmt::Display for Damaged {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("Its filesystem is damaged and could not be read.")
    }
}
impl std::error::Error for Damaged {}

pub fn is_damage(e: &io::Error) -> bool {
    // EUCLEAN and EBADMSG are how filesystems report corruption.
    [libc::EUCLEAN, libc::EBADMSG, libc::EIO, libc::EINVAL].contains(&e.raw_os_error().unwrap_or(0))
}

fn set_writable(dev: &str, yes: bool) -> Result<()> {
    let ok = Command::new("blockdev").args([if yes { "--setrw" } else { "--setro" }, dev]).stdin(Stdio::null()).status()?;
    ensure!(ok.success(), "{dev} could not be made {}", if yes { "writable again" } else { "read-only" });
    Ok(())
}

pub fn mount(dev: &str, at: &Path) -> Result<()> {
    let Some(Partition { filesystem, .. }) = list()?.into_iter().find(|p| p.device == dev) else { bail!("{dev} is gone") };
    let (fs, options) = driver(&filesystem);
    fs::create_dir_all(at)?;
    let _ = Command::new("modprobe").args(["-q", "--", &format!("fs-{fs}")]).stdin(Stdio::null()).status();
    let known = fs::read_to_string("/proc/filesystems")?;
    ensure!(known.lines().any(|l| l.split_whitespace().last() == Some(fs)), "There is no driver here for {filesystem}.");
    set_writable(dev, false)?;
    let r = attach(dev, at, fs, options);
    if r.is_err() {
        release(dev);
    }
    r
}

fn attach(dev: &str, at: &Path, fs: &str, options: &CStr) -> Result<()> {
    let flags = MountFlags::RDONLY | MountFlags::NOSUID | MountFlags::NODEV | MountFlags::NOEXEC;
    let Err(e) = rustix::mount::mount(dev, at, fs, flags, options).map_err(io::Error::from) else { return Ok(()) };
    eprintln!("{dev}: {e}");
    if is_damage(&e) {
        return Err(Damaged.into());
    }
    if e.raw_os_error() == Some(libc::EROFS) {
        bail!("{dev} was not shut down cleanly. Start its own system once, or repair it.");
    }
    Err(e).with_context(|| format!("{dev} could not be opened"))
}

/// If this fails, the device stays read-only, because it is still mounted.
pub fn umount(dev: &str, at: &Path) -> Result<()> {
    files::umount(at)?;
    release(dev);
    Ok(())
}

/// Makes the device writable again for the recovery terminal. Nothing else needs
/// that, so a failure is only logged.
fn release(dev: &str) {
    if let Err(e) = set_writable(dev, true) {
        eprintln!("{e:#}");
    }
}

#[test]
fn picks_partitions_with_files() {
    let linux = SHOULD_READ[0];
    let rows = [
        ("/dev/loop0", "ext4", "x", ""), ("/dev/vda1", "vfat", "ESP", NOT_SYSTEMS[0]), ("/dev/vda2", "ext4", "ni\u{1b}xos", linux),
        ("/dev/mapper/x-y", "btrfs", "", ""), ("/dev/mapper/x-y", "btrfs", "", ""), ("/dev/../etc", "ext4", "", ""),
        ("/dev/sdb1", "zfs_member", "rpool", linux), ("/dev/sdb2", "crypto_LUKS", "", linux), ("/dev/sdb3", "swap", "", ""),
        ("/dev/sdb4", "f2fs", "", ""), ("/dev/sdb5", "", "", linux), ("/dev/sdb6", "", "", ""), ("/dev/sdb7", "a,b", "", linux),
    ];
    let rows: Vec<_> = rows.iter().map(|(p, f, l, t)| serde_json::json!({"path": p, "fstype": f, "label": l, "size": 5, "parttype": t})).collect();
    let json = serde_json::json!({"blockdevices": rows}).to_string();
    let found: Vec<_> = parse(json.as_bytes(), has_files).unwrap().into_iter().map(|p| (p.device, p.filesystem, p.label)).collect();
    let row = |d: &str, f: &str, l: &str| (d.to_string(), f.to_string(), l.to_string());
    assert_eq!(found, [row("/dev/vda2", "ext4", "ni xos"), row("/dev/mapper/x-y", "btrfs", ""), row("/dev/sdb4", "f2fs", ""), row("/dev/sdb5", "", "")]);
    let locked = parse(json.as_bytes(), |f, _| f == "crypto_LUKS").unwrap();
    assert_eq!(locked.iter().map(|p| &*p.device).collect::<Vec<_>>(), ["/dev/sdb2"]);
    assert!(parse(br#"{"blockdevices":[{"path":"/dev/vda","fstype":null,"label":null,"size":null,"parttype":null}]}"#, has_files).unwrap().is_empty());
}
