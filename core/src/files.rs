//! Reading files from filesystems an attacker may have written.
//!
//! A symlink there could point at the menu's own files. The kernel resolves every
//! path with the disk as `/`, because checking a path first and opening it after
//! would leave time for the answer to change.

use anyhow::{ensure, Context, Result};
use rustix::fs::{openat2, Dir, Mode, OFlags, ResolveFlags, CWD};
use std::{fs::{self, File}, io::Read, os::fd::OwnedFd, path::Path, process::{Command, Stdio}};

fn resolve(root: &Path, path: &str, flags: OFlags) -> Result<OwnedFd> {
    let dir = openat2(CWD, root, OFlags::PATH | OFlags::DIRECTORY | OFlags::CLOEXEC, Mode::empty(), ResolveFlags::empty())?;
    let inside = ResolveFlags::IN_ROOT | ResolveFlags::NO_MAGICLINKS | ResolveFlags::NO_XDEV;
    openat2(&dir, path, OFlags::RDONLY | OFlags::CLOEXEC | flags, Mode::empty(), inside).with_context(|| format!("open {path}"))
}

pub fn open_in(root: &Path, path: &str) -> Result<File> {
    // Until the check below, this may be a pipe, which would block until someone
    // writes to it, or a terminal, which would become ours.
    let f = File::from(resolve(root, path, OFlags::NONBLOCK | OFlags::NOCTTY)?);
    ensure!(f.metadata()?.is_file(), "{path} is not a regular file");
    Ok(f)
}

pub fn open_dir_in(root: &Path, path: &str) -> Result<OwnedFd> {
    resolve(root, path, OFlags::DIRECTORY)
}

/// At most `max` names, so that a huge directory cannot use up the memory.
pub fn list_in(root: &Path, path: &str, max: usize) -> Result<Vec<String>> {
    let mut names = Vec::new();
    for e in Dir::read_from(open_dir_in(root, path)?)?.take(max) {
        if let Ok(n) = e?.file_name().to_str() {
            names.push(n.to_string());
        }
    }
    Ok(names)
}

pub fn read_limited(root: &Path, path: &str, max: u64) -> Result<Vec<u8>> {
    let mut buf = Vec::new();
    open_in(root, path)?.take(max + 1).read_to_end(&mut buf)?;
    ensure!(buf.len() as u64 <= max, "{path} is too large");
    Ok(buf)
}

/// (source, type) of the filesystem holding `path`.
pub fn filesystem_of(path: &Path) -> Result<(String, String)> {
    let mounts = fs::read_to_string("/proc/self/mounts")?;
    let best = mounts
        .lines()
        .filter_map(|l| {
            let f: Vec<&str> = l.split(' ').collect();
            path.starts_with(f.get(1)?).then(|| (f[1].len(), f[0].to_string(), f[2].to_string()))
        })
        .max_by_key(|m| m.0)
        .context("no filesystem there")?;
    Ok((best.1, best.2))
}

pub fn is_mounted(at: &Path) -> Result<bool> {
    let mounts = fs::read_to_string("/proc/self/mounts")?;
    Ok(mounts.lines().any(|l| l.split(' ').nth(1).is_some_and(|m| Path::new(m) == at)))
}

pub fn umount(at: &Path) -> Result<()> {
    let out = Command::new("umount").arg("--").arg(at).stdin(Stdio::null()).output()?;
    ensure!(out.status.success(), "{}", String::from_utf8_lossy(&out.stderr).trim());
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::symlink;

    #[test]
    fn symlinks_cannot_escape() {
        let d = std::env::temp_dir().join(format!("mistral-files-{}", std::process::id()));
        std::fs::create_dir_all(d.join("a")).unwrap();
        std::fs::write(d.join("a/real"), b"inside").unwrap();
        symlink("/a/real", d.join("abs")).unwrap();
        symlink("../../../../../../etc/passwd", d.join("up")).unwrap();
        symlink("/etc/passwd", d.join("etc")).unwrap();
        assert_eq!(read_limited(&d, "abs", 100).unwrap(), b"inside");
        symlink("/etc", d.join("etcdir")).unwrap();
        assert!(open_dir_in(&d, "etcdir").is_err());
        assert_eq!(list_in(&d, "a", 10).unwrap().iter().filter(|n| *n == "real").count(), 1);
        assert!(read_limited(&d, "up", 1 << 20).is_err());
        assert!(read_limited(&d, "etc", 1 << 20).is_err());
        assert!(read_limited(&d, "a/real", 3).is_err());
        assert!(read_limited(&d, "a", 100).is_err());
        std::fs::remove_dir_all(d).unwrap();
    }
}
