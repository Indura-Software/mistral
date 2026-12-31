//! Encrypted partitions (LUKS).
//!
//! What a LUKS header says is not authenticated, and its UUID is easily copied.
//! So a boot entry names its volume by the header's digest of the volume key.
//! cryptsetup opens nothing whose key does not match that digest, and only
//! someone who has the key can make a disk that does.

use crate::{files, manifest::hex_sha256};
use anyhow::{bail, ensure, Context, Result};
use serde_json::Value;
use std::{
    fs::{self, File},
    io::{Read, Write},
    os::unix::fs::MetadataExt,
    path::{Path, PathBuf},
    process::{Command, Stdio},
};

/// Marks the volumes this menu opened. The interface looks for it too.
const PREFIX: &str = "mistral-";
/// The size of a LUKS1 header, without its key slots.
const HEADER: usize = 208;
/// An allowlist, because one of the kernel's ciphers does not encrypt at all.
/// With that one, the right key would prove nothing about what is on the disk.
const CIPHERS: [&str; 6] = [
    "aes-xts-plain64", "serpent-xts-plain64", "twofish-xts-plain64", "camellia-xts-plain64", "aes-cbc-essiv:sha256",
    "xchacha12,aes-adiantum-plain64",
];

fn check_cipher(name: &str) -> Result<()> {
    ensure!(CIPHERS.contains(&name), "Its encryption ({}) is not supported.", name.escape_default());
    Ok(())
}

/// Names the volume on `device` by its key. Refuses unusual headers instead of
/// interpreting them, because each feature is another way to mix in plain data.
pub fn identity(device: &str) -> Result<String> {
    let mut head = [0; HEADER];
    File::open(device)?.read_exact(&mut head)?;
    ensure!(head.starts_with(b"LUKS\xba\xbe"), "{device} is not a LUKS volume");
    match head[7] {
        1 => luks1(&head),
        2 => {
            let out = Command::new("cryptsetup").args(["luksDump", "--dump-json-metadata", "--", device]).stdin(Stdio::null()).output()?;
            ensure!(out.status.success(), "The LUKS header of {device} is damaged.");
            luks2(&serde_json::from_slice(&out.stdout)?)
        }
        _ => bail!("{device} has an unknown kind of LUKS header"),
    }
}

fn luks1(head: &[u8; HEADER]) -> Result<String> {
    let text = |at: usize| {
        let field = &head[at..at + 32];
        String::from_utf8_lossy(&field[..field.iter().position(|b| *b == 0).unwrap_or(32)]).into_owned()
    };
    check_cipher(&format!("{}-{}", text(8), text(40)))?;
    // The hash function, then the volume key's digest, salt and iterations. Left out
    // are the UUID, which can be copied, and the key slots, which change with the
    // passphrase.
    Ok(hex_sha256(&[b"luks1\0", &head[72..104], &head[112..168]].concat()))
}

fn luks2(header: &Value) -> Result<String> {
    let only = |what: &str| {
        let all = header[what].as_object().filter(|a| a.len() == 1).with_context(|| format!("Its LUKS header has more or less than one of: {what}."))?;
        Ok::<_, anyhow::Error>(all.iter().next().expect("one"))
    };
    let (at, segment) = only("segments")?;
    let (_, digest) = only("digests")?;
    ensure!(segment["type"] == "crypt" && segment["integrity"].is_null() && segment["flags"].is_null(), "It uses a LUKS feature that is not supported.");
    ensure!(header["config"]["requirements"].is_null(), "It is being changed by cryptsetup. Finish that first.");
    check_cipher(segment["encryption"].as_str().unwrap_or_default())?;
    ensure!(digest["type"] == "pbkdf2" && digest["segments"].as_array().is_some_and(|s| s.iter().any(|s| s == at.as_str())), "Its LUKS header is damaged.");
    let mut all = String::from("luks2");
    for field in ["hash", "salt", "digest"] {
        all += &format!("\0{}", digest[field].as_str().context("Its LUKS header is damaged.")?);
    }
    Ok(hex_sha256(format!("{all}\0{}", digest["iterations"].as_u64().context("Its LUKS header is damaged.")?).as_bytes()))
}

/// Opens a volume read-only, and returns its device.
pub fn open(device: &str, identity: &str, passphrase: &[u8]) -> Result<String> {
    let name = format!("{PREFIX}{}", identity.get(..16).context("identity")?);
    let mut child = Command::new("cryptsetup")
        .args(["open", "--type", "luks", "--readonly", "--tries", "1", "--key-file", "-", "--", device, &name])
        .stdin(Stdio::piped()).stdout(Stdio::null()).stderr(Stdio::piped()).spawn()?;
    child.stdin.take().context("stdin")?.write_all(passphrase)?;
    let out = child.wait_with_output()?;
    match out.status.code() {
        Some(0) => Ok(format!("/dev/mapper/{name}")),
        // cryptsetup's code for a key that opens no slot.
        Some(2) => bail!("Wrong passphrase"),
        _ => {
            eprintln!("{device}: {}", String::from_utf8_lossy(&out.stderr).trim().escape_debug());
            bail!("{device} could not be opened")
        }
    }
}

/// Starts the volume group in an open volume, read-only, and returns its
/// logical volumes. LVM is shown no other disk, so none can add to the group.
pub fn start_group(mapping: &str) -> Result<Vec<String>> {
    let lvm = |args: &[&str]| -> Result<(bool, String)> {
        let out = Command::new("lvm").args(args).args(["--devices", mapping]).stdin(Stdio::null()).output()?;
        if !out.status.success() {
            eprintln!("{mapping}: {}", String::from_utf8_lossy(&out.stderr).trim().escape_debug());
        }
        Ok((out.status.success(), String::from_utf8_lossy(&out.stdout).into_owned()))
    };
    let (_, names) = lvm(&["vgs", "--noheadings", "-o", "vg_name"])?;
    let group = names.trim();
    ensure!(!group.is_empty() && group.bytes().all(|b| b.is_ascii_alphanumeric() || b"_.+-".contains(&b)), "Its volume group could not be read.");
    let config = format!("global{{metadata_read_only=1}} activation{{read_only_volume_list=[\"{group}\"] monitoring=0}}");
    // The result is ignored: this fails as a whole if one volume could not be
    // started, such as a thin one, and the others are still of use.
    lvm(&["vgchange", "-ay", "--config", &config])?;
    let (_, paths) = lvm(&["lvs", "--noheadings", "-o", "lv_dm_path"])?;
    Ok(paths.lines().map(|l| l.trim().to_string()).filter(|p| Path::new(p).exists()).collect())
}

/// Closes a volume and what was started inside it.
pub fn close(mapping: &str, inside: &[String]) -> Result<()> {
    for lv in inside.iter().filter(|p| *p != mapping) {
        remove(lv)?;
    }
    remove(mapping)
}

/// Closes every volume, whatever its name: the recovery terminal can have opened
/// some, and the next system needs the disks free.
pub fn close_all() -> Result<()> {
    for kind in ["LVM-", "CRYPT-"] {
        // Volumes can be stacked, and only one with nothing on top can be removed.
        // Each round finds the next.
        loop {
            let mut left = vec![];
            for dm in fs::read_dir("/sys/class/block")?.flatten() {
                let about = |what: &str| fs::read_to_string(dm.path().join(what)).unwrap_or_default();
                if about("dm/uuid").starts_with(kind) {
                    let below_another = fs::read_dir(dm.path().join("holders")).is_ok_and(|mut d| d.next().is_some());
                    left.push((about("dm/name").trim().to_string(), below_another));
                }
            }
            if left.is_empty() {
                break;
            }
            let Some((name, _)) = left.iter().find(|(_, below_another)| !below_another) else { bail!("{} is still in use", left[0].0) };
            remove(name)?;
        }
    }
    Ok(())
}

fn remove(mapping: &str) -> Result<()> {
    let name = mapping.strip_prefix("/dev/mapper/").unwrap_or(mapping);
    let ok = Command::new("dmsetup").args(["remove", "--retry", "--", name]).stdin(Stdio::null()).status()?;
    ensure!(ok.success(), "{name} is still in use");
    Ok(())
}

/// The volume that the filesystem at `at` is on. None if it is on none.
pub fn under(at: &Path) -> Result<Option<String>> {
    // By the kernel's device number, because a name could lead elsewhere. Btrfs
    // reports no real device there, so for that the mount table has to do.
    match fs::metadata(at)?.dev() {
        device if libc::major(device) != 0 => beneath(device),
        _ => match files::filesystem_of(at)?.0 {
            source if source.starts_with("/dev/") => beneath(fs::metadata(&source).with_context(|| source.clone())?.rdev()),
            _ => Ok(None),
        },
    }
}

/// The volume that a block device is on, by its number. A logical volume counts
/// only if it is on that one device: any other part of it could be plain.
pub fn beneath(device: u64) -> Result<Option<String>> {
    let mut sys = PathBuf::from(format!("/sys/dev/block/{}:{}", libc::major(device), libc::minor(device)));
    loop {
        let kind = fs::read_to_string(sys.join("dm/uuid")).unwrap_or_default();
        if !kind.starts_with("CRYPT-LUKS") && !kind.starts_with("LVM-") {
            return Ok(None);
        }
        let below: Vec<_> = fs::read_dir(sys.join("slaves"))?.collect::<Result<_, _>>()?;
        let [one] = &below[..] else { return Ok(None) };
        if kind.starts_with("CRYPT-") {
            let name = one.file_name().to_str().context("device name")?.replace('!', "/");
            return identity(&format!("/dev/{name}")).map(Some);
        }
        sys = one.path();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn header() -> Value {
        json!({
            "keyslots": {"0": {}, "1": {}}, "config": {},
            "segments": {"0": {"type": "crypt", "encryption": "aes-xts-plain64"}},
            "digests": {"0": {"type": "pbkdf2", "segments": ["0"], "hash": "sha256", "iterations": 1000, "salt": "c2FsdA==", "digest": "ZGlnZXN0"}},
        })
    }

    #[test]
    fn names_a_volume_by_its_key_alone() {
        let mut changed = header();
        changed["keyslots"] = json!({});
        assert_eq!(luks2(&header()).unwrap(), luks2(&changed).unwrap(), "a new passphrase made it another volume");
        for (field, value) in [("salt", json!("eA==")), ("digest", json!("eA==")), ("hash", json!("sha1")), ("iterations", json!(1))] {
            let mut other = header();
            other["digests"]["0"][field] = value;
            assert_ne!(luks2(&header()).unwrap(), luks2(&other).unwrap(), "{field}");
        }
    }

    #[test]
    fn refuses_headers_that_would_not_encrypt() {
        let refused = |change: &dyn Fn(&mut Value)| {
            let mut h = header();
            change(&mut h);
            assert!(luks2(&h).is_err(), "{h}");
        };
        refused(&|h| h["segments"]["0"]["encryption"] = json!("cipher_null-ecb"));
        refused(&|h| h["segments"]["0"]["type"] = json!("linear"));
        refused(&|h| h["segments"]["0"]["integrity"] = json!({}));
        refused(&|h| h["segments"]["1"] = json!({"type": "linear"}));
        refused(&|h| h["digests"]["1"] = h["digests"]["0"].clone());
        refused(&|h| h["digests"]["0"]["segments"] = json!([]));
        refused(&|h| h["config"]["requirements"] = json!({"mandatory": ["online-reencrypt"]}));
        let mut old = [0; HEADER];
        old[8..19].copy_from_slice(b"cipher_null");
        old[40..43].copy_from_slice(b"ecb");
        assert!(luks1(&old).is_err());
        old[8..40].fill(0);
        old[40..72].fill(0);
        old[8..11].copy_from_slice(b"aes");
        old[40..51].copy_from_slice(b"xts-plain64");
        let id = luks1(&old).unwrap();
        old[112] ^= 1;
        assert_ne!(id, luks1(&old).unwrap());
    }
}
