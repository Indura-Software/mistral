//! Signed boot entries.
//!
//! That something was on the encrypted pool proves nothing: ZFS does not
//! authenticate dataset names, properties or the pool layout, and many systems
//! keep /nix unencrypted. So each generation has a signed manifest, and the
//! fingerprint of the key is built into the menu.
//!
//! Each manifest has two signatures, and both have to be right. ML-DSA-65 is made
//! to withstand quantum computers, but it is young. If it or its library turns out
//! to be broken, forging an entry still takes breaking Ed25519 too.

use anyhow::{ensure, Context, Result};
use aws_lc_rs::signature::{KeyPair, PqdsaKeyPair, UnparsedPublicKey, ML_DSA_65, ML_DSA_65_SIGNING};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use ed25519_dalek::{Signature, Signer, VerifyingKey};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use zeroize::Zeroizing;

pub const MAX_BYTES: u64 = 64 * 1024;
/// Signed along with each entry, so that a signature made with this key for
/// anything else is never a valid entry.
const DOMAIN: &[u8] = b"mistral-boot-entry-v2\0";
/// Before a fingerprint. `trustedKeys` once held plain Ed25519 keys, which look
/// the same without it.
const VERSION: &str = "v2-";

// A signature file is both public keys, then both signatures, with Ed25519 first
// each time. The public keys are in it because the menu knows only their hash.
const ED25519_PUBLIC: usize = 32;
const ED25519_SIGNATURE: usize = 64;
const ML_DSA_PUBLIC: usize = 1952;
const ML_DSA_SIGNATURE: usize = 3309;
const PUBLIC: usize = ED25519_PUBLIC + ML_DSA_PUBLIC;
const SIGNATURE: usize = PUBLIC + ED25519_SIGNATURE + ML_DSA_SIGNATURE;
pub const MAX_SIGNATURE: u64 = SIGNATURE as u64;
/// COMMAND_LINE_SIZE on x86, including the terminating NUL.
const MAX_CMDLINE: usize = 2048;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Blob {
    pub path: String,
    pub sha256: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Root {
    /// A ZFS dataset, or the device of any other kind of root.
    pub dataset: String,
    /// Encryption root of `dataset`; None when it is not encrypted.
    pub encryption_root: Option<String>,
    /// The LUKS volume it is on, as `luks::identity` names it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub luks: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Manifest {
    pub generation: u64,
    pub specialisation: Option<String>,
    pub label: String,
    /// Unix time the generation was created.
    pub created: u64,
    pub kernel: Blob,
    pub initrd: Blob,
    pub cmdline: String,
    pub root: Root,
}

impl Root {
    /// What its passphrase is kept under, if it takes one.
    pub fn lock(&self) -> Option<&String> {
        self.encryption_root.as_ref().or(self.luks.as_ref())
    }
}

impl Manifest {
    pub fn id(&self) -> String {
        match &self.specialisation {
            Some(s) => format!("{}-{}", self.generation, s),
            None => self.generation.to_string(),
        }
    }

    fn check(&self) -> Result<()> {
        for b in [&self.kernel, &self.initrd] {
            ensure!(b.path.starts_with("/nix/store/"), "boot file outside /nix/store");
        }
        check_cmdline(&self.cmdline)
    }
}

pub fn check_cmdline(line: &str) -> Result<()> {
    ensure!(line.len() < MAX_CMDLINE, "The kernel parameters are too long");
    ensure!(!line.contains('\0'), "NUL in the kernel parameters");
    Ok(())
}

/// Two private keys that are used together.
pub struct SigningKey {
    ed25519: ed25519_dalek::SigningKey,
    ml_dsa: PqdsaKeyPair,
}

impl SigningKey {
    /// The seed of each. They have to be independent: otherwise, breaking one key
    /// would give away the other.
    pub fn from_seeds(seeds: &[u8; 64]) -> Result<Self> {
        let (first, second) = seeds.split_at(32);
        Ok(Self {
            ed25519: ed25519_dalek::SigningKey::try_from(first)?,
            ml_dsa: PqdsaKeyPair::from_seed(&ML_DSA_65_SIGNING, second).context("ML-DSA key")?,
        })
    }

    pub fn parse(text: &str) -> Result<Self> {
        let raw = Zeroizing::new(B64.decode(text.trim()).context("not a signing key")?);
        ensure!(raw.len() != 32, "this signing key has no ML-DSA half: make a new one with `mistral-sign keygen` and list what it prints in trustedKeys");
        Self::from_seeds(raw.as_slice().try_into().context("not a signing key")?)
    }

    fn public(&self) -> Vec<u8> {
        [self.ed25519.verifying_key().as_bytes(), self.ml_dsa.public_key().as_ref()].concat()
    }

    /// What goes in `trustedKeys`.
    pub fn fingerprint(&self) -> String {
        format!("{VERSION}{}", B64.encode(Sha256::digest(self.public())))
    }

    fn sign(&self, message: &[u8]) -> Result<Vec<u8>> {
        let mut out = self.public();
        out.extend(self.ed25519.sign(message).to_bytes());
        out.resize(SIGNATURE, 0);
        let written = self.ml_dsa.sign(message, &mut out[PUBLIC + ED25519_SIGNATURE..]).context("ML-DSA")?;
        ensure!(written == ML_DSA_SIGNATURE, "an ML-DSA signature of {written} bytes");
        Ok(out)
    }
}

pub fn encode_seeds(seeds: &[u8; 64]) -> Zeroizing<String> {
    Zeroizing::new(B64.encode(seeds))
}

/// Fingerprints. One hash covers both public keys, so that nobody can keep one of
/// ours and exchange the other.
pub struct TrustedKeys(Vec<[u8; 32]>);

impl TrustedKeys {
    /// One per line.
    pub fn parse(text: &str) -> Result<Self> {
        let mut keys = Vec::new();
        for line in text.lines().map(str::trim).filter(|l| !l.is_empty()) {
            let encoded = line.strip_prefix(VERSION).context("a trusted key does not begin with v2-")?;
            keys.push(B64.decode(encoded)?.try_into().ok().context("a trusted key is not 32 bytes")?);
        }
        ensure!(!keys.is_empty(), "no trusted keys in this image");
        Ok(Self(keys))
    }

    /// Verifies before it parses, so that whoever wrote the disk cannot attack the
    /// JSON parser.
    pub fn open(&self, body: &[u8], sig: &[u8]) -> Result<Manifest> {
        ensure!(sig.len() == SIGNATURE, "malformed signature");
        ensure!(self.0.contains(&Sha256::digest(&sig[..PUBLIC]).into()) && verify(&message(body), sig).is_some(), "signature is not from a trusted key");
        let m: Manifest = serde_json::from_slice(body)?;
        m.check()?;
        Ok(m)
    }
}

/// Some if both are right. The caller has to check first that it trusts the public
/// keys in `sig`: anyone can sign with keys of their own.
fn verify(message: &[u8], sig: &[u8]) -> Option<()> {
    let (public, sigs) = sig.split_at_checked(PUBLIC)?;
    let ((ed_key, ml_key), (ed_sig, ml_sig)) = (public.split_at_checked(ED25519_PUBLIC)?, sigs.split_at_checked(ED25519_SIGNATURE)?);
    VerifyingKey::try_from(ed_key).ok()?.verify_strict(message, &Signature::from_slice(ed_sig).ok()?).ok()?;
    UnparsedPublicKey::new(&ML_DSA_65, ml_key).verify(message, ml_sig).ok()
}

fn message(body: &[u8]) -> Vec<u8> {
    [DOMAIN, body].concat()
}

pub fn seal(key: &SigningKey, m: &Manifest) -> Result<(Vec<u8>, Vec<u8>)> {
    m.check()?;
    let body = serde_json::to_vec_pretty(m)?;
    let sig = key.sign(&message(&body))?;
    Ok((body, sig))
}

pub fn hex_sha256(data: &[u8]) -> String {
    hex(&Sha256::digest(data))
}

pub fn hex(d: &[u8]) -> String {
    d.iter().map(|b| format!("{b:02x}")).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample() -> Manifest {
        let blob = |p: &str| Blob { path: format!("/nix/store/{p}"), sha256: hex_sha256(p.as_bytes()) };
        Manifest {
            generation: 7,
            specialisation: None,
            label: "NixOS".into(),
            created: 0,
            kernel: blob("k"),
            initrd: blob("i"),
            cmdline: "init=/nix/store/x/init".into(),
            root: Root { dataset: "rpool/root".into(), encryption_root: Some("rpool".into()), luks: None },
        }
    }

    fn key(n: u8) -> SigningKey {
        SigningKey::from_seeds(&[n; 64]).unwrap()
    }

    fn trust(k: &SigningKey) -> TrustedKeys {
        TrustedKeys::parse(&k.fingerprint()).unwrap()
    }

    #[test]
    fn round_trip_and_tamper() {
        let k = key(1);
        let (body, sig) = seal(&k, &sample()).unwrap();
        assert_eq!(sig.len(), SIGNATURE);
        assert_eq!(trust(&k).open(&body, &sig).unwrap().id(), "7");
        for i in 0..body.len() {
            let mut b = body.clone();
            b[i] ^= 1;
            assert!(trust(&k).open(&b, &sig).is_err());
        }
        for i in (0..sig.len()).step_by(7).chain([sig.len() - 1]) {
            let mut s = sig.clone();
            s[i] ^= 1;
            assert!(trust(&k).open(&body, &s).is_err(), "byte {i}");
        }
        assert!(trust(&key(2)).open(&body, &sig).is_err());
        for wrong in [&sig[..SIGNATURE - 1], &sig[..64], &[&sig[..], &[0]].concat(), &[]] {
            assert!(trust(&k).open(&body, wrong).is_err());
        }
    }

    #[test]
    fn one_right_signature_is_not_enough() {
        let k = key(1);
        let (body, sig) = seal(&k, &sample()).unwrap();
        let mut other = sample();
        other.cmdline = "init=/bin/sh".into();
        let (body2, sig2) = seal(&k, &other).unwrap();
        let ml_dsa = PUBLIC + ED25519_SIGNATURE;
        for foreign in [PUBLIC..ml_dsa, ml_dsa..SIGNATURE] {
            // One of the two signatures is right, but for the other body.
            let mut mixed = sig.clone();
            mixed[foreign.clone()].copy_from_slice(&sig2[foreign]);
            assert!(trust(&k).open(&body, &mixed).is_err());
            assert!(trust(&k).open(&body2, &mixed).is_err());
        }
    }

    #[test]
    fn halves_of_two_keys_are_another_key() {
        // Whoever broke Ed25519 could add an ML-DSA key of their own.
        let mut seeds = [1; 64];
        seeds[32..].fill(2);
        let mixed = SigningKey::from_seeds(&seeds).unwrap();
        let (body, sig) = seal(&mixed, &sample()).unwrap();
        assert!(trust(&mixed).open(&body, &sig).is_ok());
        assert!(trust(&key(1)).open(&body, &sig).is_err() && trust(&key(2)).open(&body, &sig).is_err());
    }

    #[test]
    fn signature_is_domain_separated() {
        let k = key(1);
        let (body, _) = seal(&k, &sample()).unwrap();
        assert!(trust(&k).open(&body, &k.sign(&body).unwrap()).is_err());
    }

    #[test]
    fn keys_survive_their_file_and_old_ones_are_named() {
        let seeds: [u8; 64] = std::array::from_fn(|i| i as u8);
        let k = SigningKey::parse(&format!("{}\n", *encode_seeds(&seeds))).unwrap();
        assert_eq!(k.fingerprint(), SigningKey::from_seeds(&seeds).unwrap().fingerprint());
        let old = SigningKey::parse(&B64.encode([1; 32])).err().unwrap().to_string();
        assert!(old.contains("no ML-DSA half"), "{old}");
        assert!(TrustedKeys::parse(&B64.encode([1; 32])).is_err());
    }

    #[test]
    fn refuses_bad_contents_and_empty_trust() {
        let k = key(1);
        let mut m = sample();
        m.kernel.path = "/etc/shadow".into();
        assert!(seal(&k, &m).is_err());
        let mut m = sample();
        m.cmdline = "x".repeat(5000);
        assert!(seal(&k, &m).is_err());
        assert!(TrustedKeys::parse("\n").is_err());
    }
}
