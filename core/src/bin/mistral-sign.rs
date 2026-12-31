//! Runs on the installed NixOS system: makes keys, and signs boot entries
//! each time a generation is installed.

use anyhow::{bail, ensure, Context, Result};
use argon2::{password_hash::{PasswordHasher, SaltString}, Algorithm, Argon2, Params, Version};
use mistral::{efi, files, luks, manifest::{self, hex_sha256, Blob, Manifest, Root, SigningKey}, zfs};
use serde_json::Value;
use std::{
    collections::HashSet,
    fs,
    io::{Read, Write},
    os::unix::fs::{MetadataExt, OpenOptionsExt},
    path::{Path, PathBuf},
    process::Command,
};
use zeroize::Zeroizing;

const USAGE: &str = "usage:
  mistral-sign keygen KEYFILE           create a signing key, print its fingerprint for trustedKeys
  mistral-sign pubkey KEYFILE           print the fingerprint
  mistral-sign hash-password            read a password on stdin, print its hash
  mistral-sign install [--newest N] KEYFILE TRUSTED...
                                        sign an entry for each system generation, if the menu trusts the key
  mistral-sign ssh-host-key             print the key the menu proves itself with over SSH";

const ENTRIES: &str = "/nix/var/mistral/entries";
const PROFILES: &str = "/nix/var/nix/profiles";

fn main() -> Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.iter().map(String::as_str).collect::<Vec<_>>()[..] {
        ["keygen", path] => keygen(Path::new(path)),
        ["pubkey", path] => {
            println!("{}", load_key(Path::new(path))?.fingerprint());
            Ok(())
        }
        ["hash-password"] => hash_password(),
        ["install", "--newest", n, path, ref trusted @ ..] if !trusted.is_empty() => install(Path::new(path), trusted, n.parse().context("--newest")?),
        ["install", path, ref trusted @ ..] if !trusted.is_empty() => install(Path::new(path), trusted, usize::MAX),
        ["ssh-host-key"] => {
            println!("{}", efi::ssh_host_key()?);
            Ok(())
        }
        _ => bail!("{USAGE}"),
    }
}

fn random<const N: usize>() -> Result<[u8; N]> {
    let mut b = [0; N];
    getrandom::fill(&mut b).map_err(|e| anyhow::anyhow!("random: {e}"))?;
    Ok(b)
}

fn keygen(path: &Path) -> Result<()> {
    if let Some(d) = path.parent() {
        fs::create_dir_all(d)?;
    }
    let secret = Zeroizing::new(random::<64>()?);
    // Never replaces a key: installed menus trust only the old one.
    let mut f = fs::OpenOptions::new().write(true).create_new(true).mode(0o600).open(path)
        .with_context(|| format!("create {}", path.display()))?;
    writeln!(f, "{}", *manifest::encode_seeds(&secret))?;
    println!("{}", SigningKey::from_seeds(&secret)?.fingerprint());
    Ok(())
}

fn load_key(path: &Path) -> Result<SigningKey> {
    let mode = fs::metadata(path).with_context(|| path.display().to_string())?.mode();
    ensure!(mode & 0o077 == 0, "{} must not be readable by other users", path.display());
    SigningKey::parse(&Zeroizing::new(fs::read_to_string(path)?)).with_context(|| path.display().to_string())
}

fn hash_password() -> Result<()> {
    let mut pw = Zeroizing::new(String::new());
    std::io::stdin().read_to_string(&mut pw)?;
    let pw = pw.trim_end_matches('\n');
    ensure!(pw.len() >= 10, "use at least 10 characters: the hash sits on the unencrypted ESP");
    let salt = SaltString::encode_b64(&random::<16>()?).map_err(|e| anyhow::anyhow!("{e}"))?;
    // 256 MiB, 3 passes: slow enough to matter offline, about a second here.
    let params = Params::new(256 * 1024, 3, 1, None).map_err(|e| anyhow::anyhow!("{e}"))?;
    let hash = Argon2::new(Algorithm::Argon2id, Version::V0x13, params)
        .hash_password(pw.as_bytes(), &salt).map_err(|e| anyhow::anyhow!("{e}"))?;
    println!("{hash}");
    Ok(())
}

fn install(path: &Path, trusted: &[&str], newest: usize) -> Result<()> {
    let key = load_key(path)?;
    // Otherwise the menu would hide everything signed here, and nothing would start.
    ensure!(trusted.contains(&key.fingerprint().as_str()), "trustedKeys does not list {}, the key in {}. Nothing was changed.", key.fingerprint(), path.display());
    let mut generations = vec![];
    for f in fs::read_dir(PROFILES)? {
        let f = f?;
        let name = f.file_name().into_string().unwrap_or_default();
        if let Some(n) = name.strip_prefix("system-").and_then(|n| n.strip_suffix("-link")).and_then(|n| n.parse().ok()) {
            generations.push((n, f.path()));
        }
    }
    ensure!(!generations.is_empty(), "no system generations in {PROFILES}");
    generations.sort();
    // Two stay listed whatever their age: the one that is set, because someone may
    // have gone back to it, and the one that is running, because it is known to work.
    let is = |link: &Path, other: &Path| fs::canonicalize(link).is_ok_and(|l| fs::canonicalize(other).is_ok_and(|o| l == o));
    let chosen = fs::read_link(Path::new(PROFILES).join("system")).ok().and_then(|l| Some(l.file_name()?.to_owned()));
    let running = generations.iter().rev().find(|(_, l)| is(l, Path::new("/run/booted-system"))).map(|g| g.0);
    let cut = generations.len().saturating_sub(newest);
    let generations: Vec<_> = generations.into_iter().enumerate()
        .filter(|(i, (n, link))| *i >= cut || Some(*n) == running || link.file_name() == chosen.as_deref())
        .map(|(_, g)| g).collect();

    let dir = Path::new(ENTRIES);
    fs::create_dir_all(dir)?;
    let mut keep = HashSet::new();
    for (n, link) in &generations {
        match entries(*n, link) {
            Ok(list) => {
                for m in list {
                    let (body, sig) = manifest::seal(&key, &m)?;
                    let id = m.id();
                    // If the power fails between the two, they do not match, and the
                    // menu hides this entry. The others can still be started.
                    write_atomic(&dir.join(format!("{id}.sig")), &sig)?;
                    write_atomic(&dir.join(format!("{id}.json")), &body)?;
                    keep.insert(format!("{id}.sig"));
                    keep.insert(format!("{id}.json"));
                }
            }
            // Such as one from before Mistral was installed.
            Err(e) => eprintln!("mistral: skipping generation {n}: {e:#}"),
        }
    }
    ensure!(!keep.is_empty(), "no generation could be signed");
    for f in fs::read_dir(dir)? {
        let f = f?;
        if !keep.contains(&*f.file_name().to_string_lossy()) {
            fs::remove_file(f.path())?;
        }
    }
    let (source, fs) = files::filesystem_of(dir)?;
    if fs == "zfs" {
        let st = Command::new("zfs").args(["set", &format!("{}=on", zfs::HINT), &source]).status()?;
        ensure!(st.success(), "could not mark {source}");
    }
    println!("mistral: signed {} entries on {source}", keep.len() / 2);
    Ok(())
}

fn entries(generation: u64, link: &Path) -> Result<Vec<Manifest>> {
    let created = fs::symlink_metadata(link)?.mtime().max(0) as u64;
    let doc: Value = serde_json::from_slice(&fs::read(link.join("boot.json"))?)?;
    let mut out = vec![entry(&doc, generation, None, created)?];
    if let Some(specs) = doc["org.nixos.specialisation.v1"].as_object() {
        for (name, spec) in specs {
            out.push(entry(spec, generation, Some(name.clone()), created)?);
        }
    }
    Ok(out)
}

fn entry(doc: &Value, generation: u64, specialisation: Option<String>, created: u64) -> Result<Manifest> {
    let spec = &doc["org.nixos.bootspec.v1"];
    let text = |k: &str| spec[k].as_str().map(String::from).with_context(|| format!("bootspec has no {k}"));
    let blob = |k: &str| -> Result<Blob> {
        let path = fs::canonicalize(text(k)?)?;
        Ok(Blob { sha256: hex_sha256(&fs::read(&path)?), path: path.to_str().context("path")?.into() })
    };
    let ours = &doc["org.mistral.v1"];
    let dataset = ours["rootDevice"].as_str().context("built without boot.loader.mistral")?.to_string();
    let (encryption_root, luks) = if ours["rootType"] == "zfs" { (encryption_root(&dataset)?, None) } else { (None, volume(&dataset)?) };
    let params: Vec<&str> = spec["kernelParams"].as_array().context("kernelParams")?.iter().filter_map(Value::as_str).collect();
    Ok(Manifest {
        generation,
        specialisation,
        label: text("label")?,
        created,
        kernel: blob("kernel")?,
        initrd: blob("initrd")?,
        cmdline: format!("init={} {}", text("init")?, params.join(" ")),
        root: Root { dataset, encryption_root, luks },
    })
}

/// The encrypted volume that holds both the root filesystem and /nix. If they are
/// not on the same one, checking one says nothing about the other. The passphrase is
/// then not passed on, and the system asks for it itself.
fn volume(root: &str) -> Result<Option<String>> {
    // While installing, the root may be open under another name than it will have.
    let root = match fs::metadata(root) {
        Ok(device) if device.rdev() != 0 => luks::beneath(device.rdev())?,
        _ => luks::under(Path::new("/"))?,
    };
    if root.is_some() && root != luks::under(Path::new("/nix/store"))? {
        eprintln!("mistral: / and /nix are not on the same encrypted volume, so this system will ask for its passphrase again");
        return Ok(None);
    }
    Ok(root)
}

fn encryption_root(dataset: &str) -> Result<Option<String>> {
    let out = Command::new("zfs").args(["get", "-H", "-o", "value", "encryptionroot", dataset]).output()?;
    ensure!(out.status.success(), "dataset {dataset} not found");
    let root = String::from_utf8(out.stdout)?.trim().to_string();
    Ok((root != "-").then_some(root))
}

/// So that a power cut leaves the old file or the new one, never half of one.
fn write_atomic(path: &Path, data: &[u8]) -> Result<()> {
    let tmp = PathBuf::from(format!("{}.tmp", path.display()));
    let mut f = fs::File::create(&tmp)?;
    f.write_all(data)?;
    f.sync_all()?;
    fs::rename(tmp, path)?;
    Ok(())
}
