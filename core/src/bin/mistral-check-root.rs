//! Runs in the initrd of a system the menu started, after its disks are mounted
//! and before anything on them is used.
//!
//! The menu checked the encrypted volume, but this system finds its disks again by
//! name. Someone could have exchanged them in between. So this makes sure that what
//! is mounted is on the volume the entry was signed for.

use anyhow::{ensure, Context, Result};
use mistral::luks;
use std::path::Path;

fn main() -> Result<()> {
    let expected = std::fs::read_to_string("/.mistral/luks")?;
    for at in ["/sysroot", "/sysroot/nix/store"] {
        let found = luks::under(Path::new(at)).with_context(|| format!("checking {at}"))?;
        ensure!(found.as_deref() == Some(&expected), "{at} is not on the encrypted volume this system was signed for");
    }
    Ok(())
}
