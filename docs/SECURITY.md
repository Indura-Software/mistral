# Security

## In short

Someone who has your disk, or a few minutes alone with your switched-off computer, should not be
able to:

- run their own code in the menu,
- start a system you did not sign, or
- collect your passphrase.

## What it relies on

- **Secure Boot is on, with your own keys and without Microsoft's.** With Microsoft's keys
  enrolled, an attacker can start any loader that Microsoft signed, and show an imitation of this
  menu. But some graphics cards and laptops need Microsoft's key to start at all, so check before
  you remove it.
- **`/` and `/nix` are encrypted.** Otherwise the kernel and initrd are checked, but nothing else
  on the system is.
- **The computer was off when you came to it.** If it was already on, switch it off and on first.

## What it does not protect against

- **A computer left running.** Someone could open the recovery terminal and leave a fake menu on
  the screen that records your passphrase. A recovery password makes this harder.
- **Changed hardware:** a keylogger, replaced firmware, another computer in place of yours.
  Nothing on the screen proves that the menu is genuine. Over SSH, the host key does.
- **Older files that you signed.** An attacker can put back an earlier menu, or roll the pool back
  to an earlier generation. `mistral-revoke` forbids old menus, and
  [a new signing key](GUIDE.md#changing-the-signing-key) invalidates old generations.
- **The previous menu**, which stays on the ESP with the passwords, SSH keys and faults it had. If
  you changed one because someone else knows it, set `keepPrevious = false` for one update. A menu
  that trusts other signing keys is never kept.
- **Root on the installed system**, which can sign anything.
- **Kernel bugs** in reading FAT, GPT, USB or ZFS data.

## From power-on to your system

1. The firmware checks `mistral.efi`. It holds the kernel and the hash of a second file, which has
   everything else, including the fingerprints of the keys it trusts.
2. The second file is copied to memory, and the copy is checked. Changing the file on the disk
   during or after that has no effect.
3. Pools are opened read-only. Only entries signed with a trusted key are listed. An entry fixes the
   kernel, initrd, kernel parameters and root dataset.
4. The chosen kernel and initrd are also copied to memory, checked, and started from there.
5. The passphrase is passed on only if the root really is on the encrypted dataset or
   [LUKS volume](#luks) that it opened.

**Why encryption alone is not enough:** ZFS does not authenticate dataset names, properties or the
pool's layout. A disk can hold an unencrypted dataset with the same name as your encrypted root.
Steps 3 and 5 are there for that.

**No settings are read from the ESP**, because anyone with the disk can edit it. Theme, keyboard and
the rest are NixOS options, built into the two files. That includes your own React components, which
run in the page where you type the passphrase. The page cannot load or send anything over the
network, but review them like anything you run as root.

### Unsigned inputs that are closed

| Input | What it could do | Closed by |
|---|---|---|
| SMBIOS string `io.systemd.stub.kernel-cmdline-extra` | Add kernel parameters, even with Secure Boot on | Patched stub |
| `*.cred`, `*.raw` and addons beside the EFI file | Put files and settings in the initrd | Patched stub |
| Initrd from an earlier boot loader | Add files to the initrd | Patched stub |
| systemd credentials from SMBIOS or fw_cfg | Units, passwords, tmpfiles rules | `systemd.import_credentials=no` |
| GPT partition types | Mount an attacker's `/var` or `/usr` | `systemd.gpt_auto=0`. The first stage mounts only FAT, read-only, for its one file |
| `HibernateLocation` EFI variable | Resume an attacker's memory image | `noresume`, `nohibernate` |
| ZFS `keylocation` property | Read a key from a file or URL | Always `-L prompt` |
| Two pools with one name | Swap the pool after the check | Refused |
| PCIe devices | Read memory | IOMMU on, strict |

## Signatures

Every entry has two, and both have to be right: Ed25519, and ML-DSA-65 (FIPS 204), which is made to
withstand quantum computers. ML-DSA is young. If it or its library fails, Ed25519 still has to be
broken too. They come from separate libraries, `ed25519-dalek` and AWS-LC.

`trustedKeys` holds one SHA-256 over both public keys, so neither can be exchanged alone.

This does not make the whole start safe from quantum computers: the firmware checks `mistral.efi`
with RSA, and whoever can forge that replaces the menu. Disk encryption does not depend on any of
this.

## Inside the menu

**The interface** is a web page, treated as if it could be taken over. It runs as its own user and
can only send the root service a short list of requests. It cannot open a network connection. It can
see the names and addresses of the network interfaces, because displays and keyboards plugged in
later are announced the same way.

**The browser** runs as another user. It cannot reach the root service or the other windows, and
cannot type into them or capture the screen. Where the graphics card draws, the browser can use the
part that draws, and so its kernel driver. WebGL is off, so a page cannot send the card its own
programs.

**Recovery and passphrases are kept apart.** Opening the terminal, browser or network first lets go
of every pool and key, and the menu takes no passphrase until recovery is closed. Closing it stops
all three and unmounts the disks.

**The recovery terminal is a root shell**, open to anyone at the keyboard unless you set
`rescuePasswordHash`.

- Disks stay encrypted, and what it writes to the ESP still has to pass Secure Boot.
- It can leave a program running that closing recovery does not find, and that records the next
  passphrase. **If someone else may have used it, turn the computer off and on first.** Nothing
  survives that.
- It may find traces of a passphrase typed since the computer was turned on, because freed memory is
  cleared only when it is next used. `init_on_free=1` in `nix/image/hardening.nix` clears it at once,
  but in a VM made every start slower by about a quarter of a second per gigabyte.

**Wi-Fi drivers** parse whatever is in the air, so they are not loaded until you choose Network. The
Wi-Fi password is never written to a disk. An open network that copies the name of a protected one is
listed separately and marked.

**Kernel parameters** can open a root shell. Editing them needs the passphrase of an encrypted
system, or for any other the recovery password, if there is one. The signed entry does not change.

**The lock screen** is enforced by the root service: until the password is right, it answers the
screen nothing else and looks at no disk. It does not protect the disk, or stop the firmware from
starting something else.

**Use long passwords for both.** Their hashes are in the menu's files, which anyone with the disk can
read.

## Unlocking over SSH

Off unless `ssh.authorizedKeys` is set. With it, the network is up while the menu takes passphrases,
which otherwise never happens.

- **Little can be asked.** sshd runs without root and takes only the keys built into the menu. It
  runs one program, which can look at the disks, unlock one, and start a signed system with its own
  parameters.
- **The host key is sealed by the TPM**, for this Secure Boot state (PCR 7) and only for the first
  moments of a start (PCR 13). Another system cannot open it, and neither can the recovery terminal
  or the installed system. **With Secure Boot off, any system can.** Without a working TPM, SSH stays
  off.
- **Someone who can write EFI variables** can remove or replace the key. SSH then warns you.
- **Opening recovery** stops sshd and deletes the key until the next start.
- **After an unlock over SSH**, kernel parameters cannot be edited at the keyboard, because whoever is
  there did not type the passphrase. They can still start the system.

## Unlocking by itself on your network

Off unless `networkUnlock` is set. **Whoever starts this computer on your network then gets a running
system**, with only its login screen in the way. The same goes for whoever takes the server as well.

- **Two keys are needed.** The passphrase is encrypted for the Tang server and for a key of the menu's
  own, and kept in an EFI variable. The menu's key is sealed by the TPM like the SSH host key, with
  the same limit: **with Secure Boot off, any system on this computer can open it.**
- **The server** learns neither the passphrase nor which computer asks. A false one cannot make the
  menu reveal anything.
- **Someone who can write EFI variables** can put another address or passphrase there, which gains
  them nothing. But if they replace the menu's public key before you run `mistral-network-unlock`, the
  passphrase is encrypted for theirs.
- **The program that asks the server** runs without root, and can only look at the disks and unlock
  one.
- Opening recovery and editing parameters work as with SSH.

## LUKS

A LUKS header is not authenticated. A copy can have the same UUID, and can claim that nothing is
encrypted. So an entry names its volume by the header's digest of the volume key, which only a disk
with that key can match.

- The passphrase goes only to an entry inside the volume that it opened, if the entry was signed for
  that volume.
- The next system checks, before it uses anything on the disk, that `/` and `/nix` really are on the
  signed volume. If not, it turns the computer off.
- With LVM inside, only the unlocked partition is shown to LVM, read-only. A root volume with a part
  elsewhere is refused.
- Headers with unusual ciphers, more than one segment or digest, or an unfinished re-encryption are
  refused.
- LUKS does not notice old or damaged contents. An attacker can put back an earlier copy of your own
  encrypted data, as with a ZFS pool.

## Other systems

- **NixOS on other filesystems** goes through the same checks. Mounting a filesystem that someone else
  wrote exposes kernel code to it, so each partition is mounted, read-only, only when you choose it or
  set it to start by itself.
- **Everything else**, such as Windows, is started by the firmware after a restart. Secure Boot decides
  whether it may run, and it gets no key or passphrase. Its name comes from an unsigned firmware
  variable, so it is cut to 48 plain characters.
