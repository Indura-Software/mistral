//! Thin wrapper over the zpool and zfs commands. Pools are only ever imported
//! read-only here: a pool may be damaged, or suspended by a hibernated system,
//! and looking at it must not make things worse.

use anyhow::{bail, ensure, Context, Result};
use std::{
    collections::HashSet,
    io::Write,
    path::Path,
    process::{Command, Stdio},
};

/// User property marking the dataset that holds boot entries. Only a hint for
/// where to look: what is found there still has to be signed.
pub const HINT: &str = "org.mistral:entries";

#[derive(Debug, Clone)]
pub struct Dataset {
    pub name: String,
    pub encryption_root: Option<String>,
    pub key_loaded: bool,
    pub passphrase: bool,
    pub hinted: bool,
}

fn run(cmd: &str, args: &[&str]) -> Result<String> {
    let out = Command::new(cmd).args(args).stdin(Stdio::null()).output().with_context(|| cmd.to_string())?;
    if !out.status.success() {
        bail!("{cmd}: {}", String::from_utf8_lossy(&out.stderr).trim());
    }
    Ok(String::from_utf8_lossy(&out.stdout).into_owned())
}

pub fn valid_name(s: &str) -> bool {
    s.len() < 256
        && s.starts_with(|c: char| c.is_ascii_alphanumeric())
        && s.bytes().all(|b| b.is_ascii_alphanumeric() || b"/_-.: ".contains(&b))
}

/// Importable pools as (name, guid). They are imported by guid, because two can
/// have the same name.
fn importable() -> Result<Vec<(String, String)>> {
    let out = Command::new("zpool").args(["import", "-d", "/dev"]).stdin(Stdio::null()).output()?;
    let (found, said) = (parse_importable(&String::from_utf8_lossy(&out.stdout)), String::from_utf8_lossy(&out.stderr));
    // zpool can fail because of one broken pool. That must not hide the others.
    ensure!(out.status.success() || !found.is_empty() || said.contains("no pools available"), "zpool: {}", said.trim());
    Ok(found)
}

fn parse_importable(text: &str) -> Vec<(String, String)> {
    let mut pools = Vec::new();
    let mut name = None;
    for line in text.lines().map(str::trim) {
        if let Some(n) = line.strip_prefix("pool: ") {
            name = Some(n.trim().to_string());
        } else if let Some(id) = line.strip_prefix("id: ") {
            if let Some(n) = name.take() {
                let id = id.trim();
                if valid_name(&n) && id.bytes().all(|b| b.is_ascii_digit()) {
                    pools.push((n, id.to_string()));
                }
            }
        }
    }
    pools
}

/// A pool that is there but would not import. Listed, so that nobody wonders
/// where it went.
#[derive(serde::Serialize)]
pub struct Failed {
    name: String,
    reason: String,
}

/// Imports every pool read-only. Returns notes for the user, and the pools that
/// would not import. Pools sharing a name are refused: the next system imports
/// by name, and could pick the one that was not checked here.
pub fn import_all() -> Result<(Vec<String>, Vec<Failed>)> {
    let mut notes = Vec::new();
    let mut failed = Vec::new();
    // Not fatal: systems on other filesystems can still be started.
    let found = importable().unwrap_or_else(|e| {
        eprintln!("looking for pools: {e:#}");
        notes.push("The search for ZFS pools failed. Restart, or look for them in the recovery terminal.".into());
        vec![]
    });
    let mut seen: HashSet<String> = pools()?.into_iter().collect();
    for (name, guid) in &found {
        let twins = found.iter().filter(|(n, _)| n == name).count();
        if twins > 1 || seen.contains(name) {
            notes.push(format!("More than one pool is named {name}. Disconnect the other disk."));
            continue;
        }
        // Forced, because systems do not export their root pool when they shut down,
        // so it always looks as if another computer were using it.
        let r = run(
            "zpool",
            &["import", "-d", "/dev", "-f", "-N", "-o", "readonly=on", "-o", "cachefile=none", "-R", "/run/mistral/altroot", guid],
        );
        match r {
            Ok(_) => { seen.insert(name.clone()); }
            Err(e) => {
                eprintln!("pool {name} failed: {e:#}");
                let mut reason = format!("{e:#}");
                if reason.contains("one or more devices is currently unavailable") {
                    reason = "One or more devices missing".into();
                }
                failed.push(Failed { name: name.clone(), reason });
            }
        }
    }
    notes.sort();
    notes.dedup();
    Ok((notes, failed))
}

pub fn pools() -> Result<Vec<String>> {
    Ok(run("zpool", &["list", "-H", "-o", "name"])?.lines().map(String::from).collect())
}

pub fn datasets() -> Result<Vec<Dataset>> {
    if pools()?.is_empty() {
        return Ok(vec![]);
    }
    let cols = format!("name,encryptionroot,keystatus,keyformat,{HINT}");
    let text = run("zfs", &["list", "-H", "-t", "filesystem", "-o", &cols])?;
    Ok(text
        .lines()
        .filter_map(|l| {
            let f: Vec<&str> = l.split('\t').collect();
            let [name, root, status, format, hint] = f[..] else { return None };
            valid_name(name).then(|| Dataset {
                name: name.into(),
                encryption_root: (root != "-").then(|| root.to_string()),
                key_loaded: status == "available",
                passphrase: format == "passphrase",
                hinted: hint == "on",
            })
        })
        .collect())
}

/// Always with `-L prompt`: the stored `keylocation` is not authenticated, and can
/// name a file or URL to read the key from.
pub fn load_key(encryption_root: &str, passphrase: &[u8]) -> Result<()> {
    ensure!(valid_name(encryption_root), "bad dataset name");
    ensure!(!passphrase.contains(&b'\n'), "passphrase contains a newline");
    let mut child = Command::new("zfs")
        .args(["load-key", "-L", "prompt", encryption_root])
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .spawn()?;
    // Writing fails if zfs has already given up. What it printed says why, which
    // is more useful than "broken pipe".
    let mut stdin = child.stdin.take().context("stdin")?;
    let _ = stdin.write_all(passphrase).and_then(|()| stdin.write_all(b"\n"));
    drop(stdin);
    let out = child.wait_with_output()?;
    if out.status.success() {
        return Ok(());
    }
    let said = String::from_utf8_lossy(&out.stderr);
    ensure!(!is_wrong_passphrase(&said), "Wrong passphrase");
    eprintln!("{encryption_root}: {}", said.trim().escape_debug());
    bail!("{encryption_root} could not be unlocked, though not because of the passphrase")
}

/// The exit code is the same for every failure, so this goes by the messages in
/// libzfs_crypto.c. A bad length is reported before the key is even tried.
fn is_wrong_passphrase(said: &str) -> bool {
    ["Incorrect key provided", "Passphrase too short", "Passphrase too long"].iter().any(|s| said.contains(s))
}

pub fn mount(dataset: &str, at: &Path) -> Result<()> {
    ensure!(valid_name(dataset), "bad dataset name");
    std::fs::create_dir_all(at)?;
    let at = at.to_str().context("path")?;
    // `mount` refuses a dataset with a mountpoint of its own unless given `zfsutil`,
    // and refuses that option for the others.
    let legacy = run("zfs", &["get", "-H", "-o", "value", "mountpoint", dataset])?.trim() == "legacy";
    let opts = if legacy { "ro,nosuid,nodev,noexec" } else { "ro,nosuid,nodev,noexec,zfsutil" };
    run("mount", &["-t", "zfs", "-o", opts, dataset, at]).map(drop)
}

pub fn export_all() -> Result<()> {
    run("zpool", &["export", "-a"]).map(drop)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_import_listing() {
        let t = "   pool: rpool\n     id: 123\n  state: ONLINE\n\n   pool: rpool\n     id: 9\n   pool: -o\n     id: 5\n";
        assert_eq!(parse_importable(t), vec![("rpool".into(), "123".into()), ("rpool".into(), "9".into())]);
    }

    #[test]
    fn tells_a_wrong_passphrase_from_a_failure() {
        assert!(is_wrong_passphrase("Key load error: Incorrect key provided for 'rpool/crypt'.\n"));
        assert!(is_wrong_passphrase("Key load error: Passphrase too short (min 8).\n"));
        for other in ["", "Key load error: 'rpool/crypt' is busy.", "Key load error: Key already loaded for 'rpool/crypt'."] {
            assert!(!is_wrong_passphrase(other), "{other}");
        }
    }

    #[test]
    fn names_cannot_be_flags_or_control() {
        assert!(valid_name("rpool/nix-1.0"));
        for n in ["-f", "", "a\nb", "a\tb", "a;b\u{1b}"] {
            assert!(!valid_name(n));
        }
    }
}
