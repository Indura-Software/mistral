//! Other operating systems, started by the firmware rather than by us.
//!
//! We only set BootNext and restart. The firmware applies Secure Boot to
//! whatever that entry names, so this grants nothing an attacker who can edit
//! the entries does not already have.

use anyhow::{ensure, Context, Result};
use serde::Serialize;
use std::fs;

const VARS: &str = "/sys/firmware/efi/efivars";
// Whose variable it is: the UEFI specification's, systemd's boot loader
// interface, and our own.
const GLOBAL: &str = "8be4df61-93ca-11d2-aa0d-00e098032b8c";
const LOADER: &str = "4a67b082-0a4c-41cf-b6c7-440b29bb8c4f";
const MISTRAL: &str = "6d697374-7261-6c00-0000-000000000000";

/// LOAD_OPTION_ACTIVE
const ACTIVE: u32 = 1;
// Kinds of device path nodes, as (type, subtype) in the UEFI specification.
const MAC_ADDRESS: (u8, u8) = (3, 11);
const FILE: (u8, u8) = (4, 4);
const FIRMWARE_FILE: (u8, u8) = (4, 6);
const FIRMWARE_VOLUME: (u8, u8) = (4, 7);
/// Type of every "any CD" or "any USB disk".
const LEGACY_BOOT: u8 = 5;

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Other {
    pub id: u16,
    pub label: String,
}

fn read(name: &str, owner: &str) -> Option<Vec<u8>> {
    // efivarfs puts the variable's attributes in four bytes before its value.
    fs::read(format!("{VARS}/{name}-{owner}")).ok()?.get(4..).map(<[u8]>::to_vec)
}

fn u16s(raw: &[u8]) -> Vec<u16> {
    raw.as_chunks().0.iter().map(|c| u16::from_le_bytes(*c)).collect()
}

fn text(raw: &[u8]) -> String {
    String::from_utf16_lossy(&u16s(raw))
}

pub fn secure_boot() -> &'static str {
    let get = |n: &str| read(n, GLOBAL).and_then(|v| v.first().copied());
    match (get("SecureBoot"), get("SetupMode")) {
        (Some(1), Some(0)) => "on",
        (_, Some(1)) => "setup",
        _ => "off",
    }
}

/// Whether this menu is the one the installer keeps from before the last update.
pub fn started_from_previous() -> bool {
    read("LoaderImageIdentifier", LOADER).is_some_and(|v| is_previous(&text(&v)))
}

fn is_previous(file: &str) -> bool {
    file.trim_end_matches('\0').to_lowercase().ends_with(r"\mistral-previous.efi")
}

/// The public half, which nix/image/unlock-keys.nix writes on the first line.
/// The private half after it is sealed by the TPM.
pub fn ssh_host_key() -> Result<String> {
    let raw = read("MistralSshHostKey", MISTRAL).context("the menu has not made one yet: start it once with ssh.authorizedKeys set")?;
    Ok(String::from_utf8_lossy(&raw).lines().next().unwrap_or_default().trim().into())
}

/// Boot entries for other systems, in the order the user set in the firmware.
pub fn others() -> Vec<Other> {
    let current = read("BootCurrent", GLOBAL).and_then(|v| u16s(&v).first().copied());
    u16s(&read("BootOrder", GLOBAL).unwrap_or_default())
        .into_iter()
        .filter(|id| Some(*id) != current)
        .filter_map(|id| Some(Other { id, label: parse(&read(&format!("Boot{id:04X}"), GLOBAL)?)? }))
        .collect()
}

/// The label of a load option, or None if there is no point in listing it: it is
/// inactive, malformed, this menu, or something the firmware always offers.
fn parse(raw: &[u8]) -> Option<String> {
    let attributes = u32::from_le_bytes(raw.get(..4)?.try_into().ok()?);
    let path_len = u16::from_le_bytes(raw.get(4..6)?.try_into().ok()?) as usize;
    let name = u16s(raw.get(6..)?);
    let end = name.iter().position(|c| *c == 0)?;
    let start = 6 + (end + 1) * 2;
    let mut path = raw.get(start..start.checked_add(path_len)?)?;
    while path.len() >= 4 {
        let (kind, sub, len) = (path[0], path[1], u16::from_le_bytes([path[2], path[3]]) as usize);
        // Setup, the firmware's shell, network boot, and drives that are listed
        // whether or not there is one.
        if matches!((kind, sub), FIRMWARE_FILE | FIRMWARE_VOLUME | MAC_ADDRESS | (LEGACY_BOOT, _)) {
            return None;
        }
        // On a mirror, each disk has a copy of this menu with an entry of its own.
        if (kind, sub) == FILE {
            let file = text(path.get(4..len.max(4))?).to_lowercase();
            if file.trim_end_matches('\0') == r"\efi\mistral\mistral.efi" || is_previous(&file) {
                return None;
            }
        }
        // A node that says it is shorter than its header would keep us here forever.
        path = path.get(len.max(4)..)?;
    }
    if attributes & ACTIVE == 0 {
        return None;
    }
    let label = crate::text::label(&String::from_utf16_lossy(&name[..end]));
    Some(if label.is_empty() { "Unnamed".into() } else { label })
}

pub fn set_next(id: u16) -> Result<()> {
    ensure!(others().iter().any(|o| o.id == id), "That system is no longer listed");
    // The attributes the specification requires for BootNext: kept without power,
    // and accessible both to the firmware and to a running system.
    const ATTRIBUTES: u32 = 7;
    let mut data = ATTRIBUTES.to_le_bytes().to_vec();
    data.extend(id.to_le_bytes());
    fs::write(format!("{VARS}/BootNext-{GLOBAL}"), data).context("The firmware refused the choice")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn option(attributes: u32, label: &str, path: &[u8]) -> Vec<u8> {
        let mut v = attributes.to_le_bytes().to_vec();
        v.extend((path.len() as u16).to_le_bytes());
        label.encode_utf16().chain([0]).for_each(|c| v.extend(c.to_le_bytes()));
        v.extend(path);
        v
    }
    const DISK: &[u8] = &[4, 1, 4, 0, 0x7f, 0xff, 4, 0];

    #[test]
    fn labels() {
        assert_eq!(parse(&option(1, "Windows Boot Manager", DISK)).unwrap(), "Windows Boot Manager");
        assert_eq!(parse(&option(1, "a<b>\u{202e}\n", DISK)).unwrap(), "a b");
        assert_eq!(parse(&option(1, "\u{202e}", DISK)).unwrap(), "Unnamed");
    }

    #[test]
    fn skips_firmware_network_inactive_and_garbage() {
        assert!(parse(&option(0, "off", DISK)).is_none());
        assert!(parse(&option(1, "setup", &[4, 6, 4, 0])).is_none());
        assert!(parse(&option(1, "pxe", &[3, 11, 4, 0])).is_none());
        assert!(parse(&option(1, "UEFI:CD/DVD Drive", &[5, 1, 9, 0, 0x81, 0, 0, 0, 0])).is_none());
        let file = |name: &str| {
            let mut v = vec![4, 4, (name.len() * 2 + 6) as u8, 0];
            name.encode_utf16().chain([0]).for_each(|c| v.extend(c.to_le_bytes()));
            option(1, "file", &v)
        };
        assert!(parse(&file(r"\EFI\mistral\mistral.efi")).is_none());
        assert!(parse(&file(r"\EFI\mistral\mistral-previous.efi")).is_none());
        assert!(parse(&file(r"\EFI\BOOT\mistral-previous.efi")).is_none());
        assert!(parse(&file(r"\EFI\Microsoft\Boot\bootmgfw.efi")).is_some());
        let good = option(1, "ok", DISK);
        for n in 0..good.len() {
            let _ = parse(&good[..n]); // must not panic
        }
        assert!(parse(&option(1, "zero", &[4, 1, 0, 0, 4, 1, 0, 0])).is_some());
    }
}
