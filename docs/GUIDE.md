# Guide

- **Installing:** [Install](#install) · [On a computer that already has ZFS](#on-a-computer-that-already-has-zfs) · [Fleets](#fleets-disko-nixos-anywhere-and-colmena) · [Updates](#updates-and-going-back)
- **Using it:** [Choosing a system](#choosing-a-system) · [Recovery](#recovery) · [Lock screen](#lock-screen)
- **With nobody there:** [Starting by itself](#starting-by-itself) · [Over SSH](#unlocking-over-ssh) · [On your network](#unlocking-by-itself-on-your-network)
- **Making it yours:** [Appearance](#appearance) · [Graphics](#graphics) · [Starting faster](#starting-faster)
- **Keys:** [Changing the signing key](#changing-the-signing-key)

All options below are under `boot.loader.mistral`, and take effect with the next
`nixos-rebuild boot` and restart.

## Install

You need NixOS 26.11 or later, UEFI, and 1.5 GB free on the EFI partition (the ESP). The menu
takes about 450 MB, and an update needs room for the new one beside the old one.

1. **Make a signing key.** The menu starts only what this key has signed. Keep it on an
   encrypted disk.

   ```sh
   nix shell github:Indura-Software/mistral
   sudo mistral-sign keygen /var/lib/mistral/signing.key   # prints its fingerprint
   ```

2. **Make Secure Boot keys**, if you have none, for example with `sudo sbctl create-keys`.

3. **Add the module.** Remove the options of your old boot loader, such as
   `boot.loader.systemd-boot.enable = true`.

   ```nix
   {
     inputs.mistral.url = "github:Indura-Software/mistral";
     # in your system's modules:
     #   mistral.nixosModules.default
     boot.loader.mistral = {
       enable = true;
       gpu = "amd";                       # or "intel", "nvidia", "none"
       trustedKeys = [ "FINGERPRINT" ];     # begins with v2-
       secureBoot.keyFile = "/var/lib/sbctl/keys/db/db.key";
       secureBoot.certFile = "/var/lib/sbctl/keys/db/db.pem";
     };
     boot.loader.efi.canTouchEfiVariables = true;
   }
   ```

4. **Run `sudo nixos-rebuild boot`** and restart. Mistral should come up.

5. **Turn Secure Boot on** once that works: put the firmware in setup mode, run
   `sudo sbctl enroll-keys`, and enable it. Without this, the menu works but protects
   nothing. Some computers do not start without Microsoft's keys, so
   [read this first](SECURITY.md#what-it-relies-on).

## On a computer that already has ZFS

Your pools and partitions stay as they are. Mistral needs no layout of its own, and disko is
not involved. It adds files to the ESP and signed entries to `/nix/var/mistral`, and sets one
property, `org.mistral:entries`, on the dataset that holds `/nix`.

> The tests and the first laptop were all fresh installs. This way uses the same installer,
> but nobody has tried it on an existing computer yet. Have a NixOS USB stick ready.

**1. Check that it fits.**

```sh
findmnt -no SOURCE,FSTYPE /                                # your root dataset, zfs
df -h /boot                                                # or wherever your ESP is
zfs get -r encryptionroot,keyformat,keylocation POOL       # only if it is encrypted
```

| You have | Then |
|---|---|
| 1.5 GB free on the ESP | Go on |
| About 1 GB | It works, but may not keep [the previous menu](#updates-and-going-back) |
| Less | See [below](#if-the-esp-is-too-small) |
| `keyformat` is `passphrase` | The menu asks for it |
| `keyformat` is `raw` or `hex` | The menu cannot unlock it. Change it with `zfs change-key` first |
| `/` or `/nix` not encrypted | It works, but someone with the disk can change your system |

**2. Follow [Install](#install).** Leave your `fileSystems` and `networking.hostId` alone. If
your ESP is not at `/boot`, NixOS should already know: Mistral uses
`boot.loader.efi.efiSysMountPoint`. If you have several, list them all:

```nix
boot.loader.mistral.installTo = [ "/boot" "/boot2" ];
```

**3. Restart.** Mistral puts itself first in the firmware's list and leaves your old boot
loader where it is. If Mistral does not start, pick the old one in the firmware's boot menu
(often F8, F11, F12 or Esc right after switching on).

Only generations built with Mistral are listed. The older ones still start from your old boot
loader. Once you trust Mistral, you can delete the old loader's files from the ESP.

### If the ESP is too small

Many are only 512 MB, and a ZFS partition cannot be made smaller to give it room. The
installer checks first, and changes nothing on the ESP if the menu does not fit. In order of
effort:

- **Delete old generations**, if your old boot loader keeps their kernels there.
- **Make the menu smaller.** `wifi = [ ]` leaves out Wi-Fi, about a fifth of it. With
  `keepPrevious = false`, no previous menu is kept.
- **Use another partition.** Any FAT32 partition of the EFI type (`EF00`) will do, also on
  another disk. A swap partition you can do without is a good candidate. Mount it, for example
  at `/efi`, and set `installTo = [ "/efi" ]`.

### If it does not run NixOS yet

NixOS can go into new datasets in the pool you have. Start a NixOS USB stick, import the pool
with `zpool import -R /mnt POOL`, and create datasets for `/` and `/nix` with
`mountpoint=legacy`. Mount them and the ESP under `/mnt`, and install as usual with
`nixos-install`. Put the signing key in `/mnt/var/lib/mistral` before that. Do not use disko or
nixos-anywhere's usual steps here: **they erase the disk.**

## Updates and going back

`nixos-rebuild` updates the menu too. It copies about 450 MB, but only when something in the
menu has changed.

**The menu from before an update is kept**, with a boot entry named "Mistral (previous)". If
the firmware refuses the new one, it goes on to that one by itself. If the new one starts but
does not work, pick the previous one in the firmware's boot menu. It says at the top that it is
the previous one. Then update again, or go back with `nixos-rebuild boot --rollback`.

- Only a menu that has started this computer is kept, so installing twice without a restart
  does not lose the good one.
- It has the passwords and SSH keys of its time. If you changed one because someone else knows
  it, set `keepPrevious = false` for one update.

**`configurationLimit = 10`** lists only the ten newest generations. That also makes updates
faster, because each one signs everything that is listed.

**If the menu says that its file is missing or damaged**, start another way and run
`nixos-rebuild boot`. The menu is two files, `mistral.efi` and a large `.img` with a long name,
and each only works with the other. If you copy them by hand, copy both, to `EFI/mistral` or
`EFI/BOOT` of one FAT partition. `singleFile = true` makes one file of it, for a USB stick or to start over the
network, but it starts more slowly.

## Fleets: disko, nixos-anywhere and Colmena

`examples/fleet` is a flake to copy. nixos-anywhere uses it for the first install, and Colmena
for every update.

1. **Make the keys**, one folder for each computer. This prints its `trustedKeys` line. The
   folders hold private keys, so keep them out of git.

   ```sh
   nix run .#keys -- keys/atlas
   ```

2. **Describe the computer.** Partitions and pools are disko's. Mistral only has to know where
   the EFI partitions are mounted.

   ```nix
   atlas = {
     deployment.targetHost = "atlas.example.org";
     networking.hostId = "8425e349";
     disko.devices = import ./disks.nix;      # erased when installing
     boot.loader.mistral = {
       gpu = "amd";
       trustedKeys = [ "FINGERPRINT" ];
       installTo = [ "/boot" "/boot2" ];
     };
   };
   ```

   The example has a mirror of two disks, with an EFI partition on each, so that the computer
   still starts when one is lost. One is enough otherwise. Each needs 1.5 GB or more.

3. **Install**, from any Linux the computer is running. **This erases the disk.**

   ```sh
   nixos-anywhere --flake .#atlas --target-host root@ADDRESS \
     --extra-files keys/atlas \
     --disk-encryption-keys /tmp/mistral-passphrase PASSPHRASE_FILE
   ```

   `PASSPHRASE_FILE` holds the disk passphrase, with no line break at the end.

4. **Turn Secure Boot on** at the computer, as in [Install](#install).

5. **Update with Colmena.** Each computer signs with its own key, so Colmena never handles one.

   ```sh
   colmena apply boot                       # or switch
   ```

- After a restart, someone has to type the passphrase, at the keyboard or
  [over SSH](#unlocking-over-ssh). Try SSH once before you rely on it or use
  `colmena apply --reboot`.
- For a computer that already runs NixOS, make its keys and copy the contents of the folder to
  `/` once, before the first `colmena apply`.
- If the firmware's boot entries cannot be written while installing, set `removable = true`.

## Choosing a system

The list on the right has everything that can be started. A disk you plug in appears by itself.

| Key | Does |
|---|---|
| Up, Down | Move through the list |
| Enter | Open a system, asking for its passphrase if needed. Then start a kernel |
| Right | Back to the list |
| E | Edit the kernel parameters, for one start. Escape undoes it |
| F9 | [Recovery](#recovery) |
| F10 | Restart, shut down, or firmware settings |

| Status | Meaning |
|---|---|
| Ready | Can be started |
| Locked | Asks for a passphrase |
| Unopened | Not looked inside yet. Damage is only found then |
| Empty | Nothing signed for this computer |
| Damaged | Could not be read |

- ZFS datasets without a signed NixOS system are not listed. Use the terminal for those.
- Editing parameters on an unencrypted system asks for the recovery password, if you set one.
- **LUKS** needs `/` and `/nix` on the same encrypted partition, directly or on LVM inside it.
  Thin volumes, and volume groups that also use another disk, are not supported. After
  `cryptsetup reencrypt`, rebuild once. Changing a passphrase needs nothing.

## Recovery

F9 offers a terminal, the network and a browser. The terminal has ZFS, disk and `nixos-enter`
tools. The browser uses a cable, or Wi-Fi once you have joined a network. The Wi-Fi password is
never stored, so you type it again after a restart.

| Key | Does |
|---|---|
| F1, F2 | The menu, and the recovery windows |
| Super+Left, Super+Right | Switch between terminal and browser |
| Super+S | Put them side by side |

**Recovery lets go of your disks and passphrases first**, and nothing can be unlocked while it
is open. Choose **Close recovery** in the menu to go back.

The terminal is a root shell, open to anyone at the keyboard, though your disks stay encrypted.
To put a password on all three tools, set `rescuePasswordHash` to the output of
`mistral-sign hash-password`.

## Lock screen

Set `lockPasswordHash` to the output of `mistral-sign hash-password` to lock the whole menu.
There is no password field: type and press Enter. Escape clears what you typed, and the smoke
turns red when it was wrong.

This keeps people out of the menu, not out of the computer. Set a firmware password too, or
someone can start another system from a USB stick.

## Starting by itself

```nix
boot.loader.mistral.autoStart = 10;   # seconds; by default the menu waits
```

This starts the newest generation of the system that installed the menu. If that is encrypted,
the time starts once it is unlocked. With a [lock screen](#lock-screen), it starts once the menu
is unlocked. Any key or click stops it.

## Unlocking over SSH

This needs a **network cable** and a **TPM 2.0**.

```nix
boot.loader.mistral.ssh.authorizedKeys = [ "ssh-ed25519 AAAA..." ];
```

```sh
ssh -p 2222 unlock@ADDRESS                        # asks for the passphrase, then which generation
pass show atlas | ssh -p 2222 unlock@ADDRESS      # starts the newest generation
```

This gives no shell. It can only unlock a disk and start a signed system. It needs no screen,
and no lock screen password.

After the first start, save the menu's host key, so that you will know the real menu from an
imitation:

```sh
echo "[ADDRESS]:2222 $(ssh root@ADDRESS mistral-sign ssh-host-key)" >> ~/.ssh/known_hosts
```

- **If SSH warns about the host key, do not type the passphrase**, unless you just changed the
  Secure Boot keys or `dbx`, or cleared the TPM. Those change it.
- The address comes from DHCP and can differ from the installed system's. Reserve one in your
  router.
- Opening recovery at the computer turns SSH off until the next start.

## Unlocking by itself on your network

With a [Tang](https://github.com/latchset/tang) server, the menu unlocks the disk by itself at
home, and asks as usual anywhere else. The server never sees the passphrase. This too needs a
**cable** and a **TPM 2.0**, and works for ZFS only.

1. On a computer that is always on, and does not itself need this to start:

   ```nix
   services.tang = { enable = true; ipAddressAllow = [ "192.168.1.0/24" ]; };
   networking.firewall.allowedTCPPorts = [ 7654 ];
   ```

2. On the computer to unlock. Then rebuild and restart it once:

   ```nix
   boot.loader.mistral.networkUnlock = true;
   boot.loader.mistral.autoStart = 10;   # to start as well, not only unlock
   ```

3. There, as root. It shows the server's key and asks for the passphrase:

   ```sh
   mistral-network-unlock http://SERVER:7654
   ```

- Run the last command again after changing the passphrase, the Secure Boot keys or `dbx`, or
  clearing the TPM. `mistral-network-unlock -r` forgets it.
- After unlocking this way, kernel parameters cannot be edited until a restart.
- With a lock screen, the system still starts by itself. Only the menu is locked.
- Opening recovery turns it off until the next start.

## Appearance

```nix
boot.loader.mistral.interface = {
  name = "MISTRAL";
  logo = ./logo.png;         # shown while the menu starts; by default the name
  theme = "original";        # original, modern, mono, red, glass, noir, arles
  backdrop = "auto";         # the theme's own; or waveform, swell, none
  motion = "full";           # or "reduced"
  kanji = true;              # false: no Japanese beside the titles
  scale = null;              # a number; by default it follows the display
  display = "DP-1";          # which display has the menu; by default the first one
  rotate = { "DP-2" = 90; }; # displays that stand on their side; "*" for all
  timeZone = "Europe/Paris"; # by default your system's
  keyboard.layout = "us";    # any XKB layout; keyboard.variant too
  components = ./my-menu;    # your own React components
};
```

| Theme | |
|---|---|
| `original` | Amber on black, after Evangelion's control rooms |
| `modern`, `mono` | The same, plainer. `mono` has no colour at all |
| `red` | The original in maroon. Trouble is amber |
| `glass` | Clear glass over ribbons of colour. Frosted without a graphics card |
| `noir` | A city in the rain, in black ink. Red is only for trouble |
| `arles` | A night in thick brushstrokes, blown about by the wind |

- `display` and `rotate` take the names in `/sys/class/drm`: `card1-DP-1` is `DP-1`. If the
  chosen display is not connected, the menu is on another one until it is.
- `components` is a folder with an `index.tsx` that can replace the header, the backdrop and the
  starting screen, and add CSS. Start from a copy of `examples/components`. It can import React
  and anything in `ui/src`, but no other npm packages. **It runs where you type your passphrase,
  so use only code you trust.**

## Graphics

On AMD and Intel, the graphics card draws everything. On NVIDIA, or if OpenGL 4.3 does not
work, the processor does. This is decided at every start. If drawing crashes, the menu starts
again on the processor. **If the screen shows nonsense, press Super+G**, which does the same.

- `interface.graphics = "cpu"` always uses the processor.
- `gpu = "none"` leaves out the graphics driver too. The menu goes on with the picture the
  firmware set up, on the displays it switched on. That skips loading a driver, but everything
  moves more slowly.

## Starting faster

All of the menu is read and checked at every start, so a smaller one starts a little sooner.

- **Wi-Fi:** `wifi = [ "intel" ]` includes only the drivers you need. The others are
  `qualcomm`, `mediatek`, `realtek`, `broadcom` and `marvell`, and `[ ]` leaves out Wi-Fi.
  The default has all of them, about a fifth of the menu.
- **A kernel for your processor:** `cpu = "znver4"` compiles one for it. The names are those of
  GCC's [`-march`](https://gcc.gnu.org/onlinedocs/gcc/x86-Options.html), and
  `gcc -march=native -Q --help=target | grep march=` shows yours.
  - The menu then does not start on a processor without those instructions, and cannot say why.
    Keep a USB stick with an ordinary menu if you move disks between computers.
  - Your computer compiles it, again with every new kernel. That takes from ten minutes to more
    than an hour.

## Changing the signing key

Do this if someone may have seen the key, or if its fingerprint does not begin with `v2-`.

1. Move the old key away and make a new one with `mistral-sign keygen`.
2. Put its fingerprint in `trustedKeys` and run `nixos-rebuild boot`. **Do not turn the computer
   off while that runs**: each menu accepts only entries signed with its own key.
3. Restart. Once the new menu has started the computer, delete the old key.

### Forbidding old menus

Someone may have kept a copy of an old menu. It still trusts the old key, and Secure Boot still
starts it. If that key may be known, forbid those menus. Do it after a start from the new menu,
and while the old generations are still installed:

```sh
sudo mistral-revoke /var/lib/sbctl/keys/KEK/KEK.key /var/lib/sbctl/keys/KEK/KEK.pem \
  /nix/store/...-mistral.efi/mistral.efi ...
```

This adds them to the firmware's list of forbidden files (`dbx`). It refuses menus that are
installed now.

- Older generations still start from the new menu. But do not run `switch-to-configuration`
  from one of them, because that would install its forbidden menu.
- The menu's SSH host key changes, and network unlocking has to be set up again.
