# Mistral

**A boot menu for NixOS that can also rescue it.**

Mistral replaces systemd-boot or GRUB. It unlocks your encrypted disk and starts
the NixOS generation you pick. When nothing starts any more, it gives you a root
terminal, Wi-Fi and a real browser. It is signed for Secure Boot and runs from memory.

![The menu, with the generations of an unlocked system on the left and every system it found on the right](docs/images/original.webp)

> **Early days.** Mistral has run in virtual machines and on one real computer, an
> AMD laptop. Keep your current boot loader until you have started from Mistral, and
> have a USB stick ready.

## What it does

- **One passphrase.** You type it in the menu, which hands it to NixOS.
- **Starts almost anything.** NixOS on ZFS, LUKS, ext4, btrfs, xfs or f2fs, and other
  systems, such as Windows, through their own boot loader.
- **Hard to tamper with.** Someone with your disk cannot add a program or collect your
  passphrase. [How that works](docs/SECURITY.md)
- **Works with nobody there.** Unlock [over SSH](docs/GUIDE.md#unlocking-over-ssh) or
  [automatically on your own network](docs/GUIDE.md#unlocking-by-itself-on-your-network).
- **Installs with `nixos-rebuild`**, also onto
  [a computer you already have](docs/GUIDE.md#on-a-computer-that-already-has-zfs), or with
  [disko, nixos-anywhere and Colmena](docs/GUIDE.md#fleets-disko-nixos-anywhere-and-colmena).

## Try it

This opens the menu in your browser, with sample data. The passphrase is `demo`, and
`?theme=noir` in the address changes the theme.

```sh
cd ui && npm install && npm run dev
```

To try it on a real computer without installing anything, make
[a USB stick](docs/HARDWARE.md).

## Install

You need NixOS 26.11, a 64-bit PC with UEFI, and 1.5 GB free on the EFI partition.

```nix
{
  inputs.mistral.url = "github:Indura-Software/mistral";
  # in your system's modules:
  #   mistral.nixosModules.default
  boot.loader.mistral = {
    enable = true;
    gpu = "amd";                       # or "intel", "nvidia", "none"
    trustedKeys = [ "FINGERPRINT" ];    # from `mistral-sign keygen`
  };
}
```

The [guide](docs/GUIDE.md#install) has every step, including the keys and Secure Boot.

## Themes

| | |
|---|---|
| ![](docs/images/glass.webp) `glass` | ![](docs/images/noir.webp) `noir` |
| ![](docs/images/arles.webp) `arles` | ![](docs/images/red.webp) `red` |
| ![](docs/images/modern.webp) `modern` | ![](docs/images/mono.webp) `mono` |

`original` is the one at the top. The mistral is a cold wind in the south of France. Van
Gogh painted in it, hence `arles`. You can also
[bring your own React components](docs/GUIDE.md#appearance).

## Recovery

F9 opens a root terminal with ZFS and disk tools, and `nixos-enter` to get into the
installed system. The browser is there to look up what went wrong.

![The recovery terminal, mounting an encrypted dataset](docs/images/terminal.webp)

## How it works

1. The firmware checks and starts `mistral.efi`, which is about 25 MB. That loads a larger
   file from beside it into memory, and checks it too.
2. A small NixOS comes up from there. A root service handles disks and passphrases. The
   menu is a web page without network access, and can only ask that service for a few things.
3. Pools are opened read-only. Only generations signed with your key are listed.
4. The kernel you pick is checked, and started directly with `kexec`.

## Limits

- **Graphics:** tested in QEMU and on one AMD laptop. The Intel and NVIDIA versions build,
  but have never run on real hardware.
- **Wi-Fi:** WPA2, WPA3 and open networks only. No hidden networks, company logins
  (802.1X) or WEP. Tested only with simulated adapters, so try yours before you need it.
- **ZFS with a key file** can only be unlocked from the terminal.
- **LUKS** works for NixOS installed with the Mistral module. Other systems on LUKS start
  through their own boot loader.

## Development

```sh
nix flake check                 # build everything and run the unit tests
cd ui && npm run dev            # the interface, with sample data
tests/run.sh                    # start it in QEMU with Secure Boot on
```

| Folder | Contents |
|---|---|
| `core/` | Rust: the root service, the signing tool and other helpers |
| `view/` | Rust: the window for the menu and the browser. C: small programs for the start |
| `ui/` | The menu itself, in React |
| `nix/image/` | What the menu is made of: its system, drivers, screen and network |
| `nix/host/` | The module for your system: signs, installs, and takes over the passphrase |
| `nix/` | The options, and how our own programs are built |
| `tests/` | VM scenarios, including the attacks in SECURITY.md |

## Credits and license

The interface is built on [Evangelion UI](https://www.ff.bio/ui/evangelion), which has
[its own MIT license](ui/src/evangelion/LICENSE). This is a fan project, not connected to
the makers of *Evangelion*, or to Mistral AI.

Mistral is under the [MIT license](LICENSE). A built menu also contains Linux, ZFS, WebKit,
fonts and much else, each under its own license.
