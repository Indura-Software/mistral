//! Loads exactly the bytes that were hashed.
//!
//! A disk can answer differently the second time it is read. So files are copied
//! to memory while they are hashed, and the kernel loads that copy.
//!
//! The passphrase for the next system goes along in its initrd, not on the command
//! line, which every program there could read.

use anyhow::{bail, ensure, Result};
use rustix::fs::{memfd_create, MemfdFlags};
use sha2::{Digest, Sha256};
use std::{
    ffi::CString,
    fs::File,
    io::{Read, Write},
    os::fd::AsRawFd,
    path::Path,
};
use zeroize::Zeroizing;

use crate::{files, manifest::{hex, Blob}};

/// Keeps a disk from filling the memory. A file that is cut off here fails its hash.
const MAX_IMAGE: u64 = 2 << 30;

pub fn verified_copy(root: &Path, path: &str, want: &Blob) -> Result<File> {
    let mut src = files::open_in(root, path)?.take(MAX_IMAGE);
    let mut dst = File::from(memfd_create("mistral", MemfdFlags::CLOEXEC)?);
    let mut hash = Sha256::new();
    let mut buf = vec![0u8; 1 << 20];
    loop {
        let n = src.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hash.update(&buf[..n]);
        dst.write_all(&buf[..n])?;
    }
    ensure!(hex(&hash.finalize()) == want.sha256, "{path} does not match its signed hash");
    Ok(dst)
}

pub fn load(kernel: &File, initrd: &mut File, extra: Option<Zeroizing<Vec<u8>>>, cmdline: &str) -> Result<()> {
    if let Some(extra) = extra {
        // Linux only finds an archive after another one on a 4-byte boundary.
        while initrd.metadata()?.len() % 4 != 0 {
            initrd.write_all(&[0])?;
        }
        initrd.write_all(&extra)?;
    }
    let cmd = CString::new(cmdline)?;
    let bytes = cmd.as_bytes_with_nul();
    // SAFETY: both fds are open for the call and the pointer/length describe `bytes`.
    let r = unsafe {
        libc::syscall(
            libc::SYS_kexec_file_load,
            kernel.as_raw_fd(),
            initrd.as_raw_fd(),
            bytes.len(),
            bytes.as_ptr(),
            0usize,
        )
    };
    if r != 0 {
        bail!("kexec_file_load: {}", std::io::Error::last_os_error());
    }
    Ok(())
}

/// Jumps to the loaded kernel. Returns only on failure.
pub fn exec() -> anyhow::Error {
    // SAFETY: no memory is passed; the call replaces the running kernel.
    unsafe {
        libc::sync();
        libc::reboot(libc::LINUX_REBOOT_CMD_KEXEC);
    }
    anyhow::anyhow!("kexec: {}", std::io::Error::last_os_error())
}

/// Adds a file or folder to an archive in the "newc" cpio format, which is what
/// an initrd is. Written by hand so that the key never passes through a cpio
/// program or a temporary file.
fn entry(out: &mut Vec<u8>, ino: u32, name: &str, mode: u32, data: &[u8]) {
    let nlink = if mode & 0o040000 != 0 { 2 } else { 1 };
    let (owner, group, mtime, checksum) = (0, 0, 0, 0);
    let devices = [0; 4];
    let fields = [
        ino, mode, owner, group, nlink, mtime, data.len() as u32,
        devices[0], devices[1], devices[2], devices[3], name.len() as u32 + 1, checksum,
    ];
    out.extend_from_slice(b"070701");
    for f in fields {
        out.extend_from_slice(format!("{f:08X}").as_bytes());
    }
    out.extend_from_slice(name.as_bytes());
    out.push(0);
    pad(out);
    out.extend_from_slice(data);
    pad(out);
}

fn pad(out: &mut Vec<u8>) {
    out.resize(out.len().next_multiple_of(4), 0);
}

/// The passphrase, to go after the next system's initrd. nix/host/default.nix
/// picks it up there. `kind` is what `name` names, "dataset" or "luks".
pub fn key_archive(kind: &str, name: &str, key: &[u8]) -> Vec<u8> {
    // Sized up front so a reallocation cannot leave a stray copy of the key.
    let mut out = Vec::with_capacity(4096 + key.len());
    entry(&mut out, 1, ".mistral", 0o040700, b"");
    entry(&mut out, 2, &format!(".mistral/{kind}"), 0o100400, name.as_bytes());
    entry(&mut out, 3, ".mistral/key", 0o100400, key);
    entry(&mut out, 0, "TRAILER!!!", 0, b"");
    out
}

#[cfg(test)]
mod tests {
    #[test]
    fn layout() {
        let a = super::key_archive("dataset", "rpool", b"hunter22");
        assert!(a.starts_with(b"070701"));
        assert_eq!(a.len() % 4, 0);
        assert!(a.windows(8).any(|w| w == b"hunter22"));
    }
}
