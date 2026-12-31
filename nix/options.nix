# Options of the menu itself: `boot.loader.mistral` on the installed system, `mistral` in
# the image. All of them are built into the menu. There is no configuration file on the
# ESP, because anyone with the disk could edit it.
{ lib }:
let
  inherit (lib) mkOption types;
  password = description: mkOption { type = types.nullOr types.str; default = null; inherit description; };
in
{
  gpu = mkOption {
    type = types.enum [ "amd" "intel" "nvidia" "none" "virtio" ];
    description = ''
      GPU driver to build in. NVIDIA needs a Turing (GTX 16 / RTX 20) card or
      newer. `none` goes on with the picture the firmware set up: it starts
      sooner, on the displays and at the size the firmware chose, and the
      processor draws everything.
    '';
  };
  cpu = mkOption {
    type = types.nullOr (types.strMatching "[a-z0-9_-]+");
    default = null;
    example = "znver4";
    description = ''
      Compile the menu's kernel for this processor: a name GCC knows for
      `-march`, like `znver4`, `alderlake` or `x86-64-v3`. It starts sooner. The
      menu then does not start at all on a processor without the same
      instructions. By default it has the kernel of NixOS, which runs anywhere
      and comes ready-made; this one is compiled on your computer.
    '';
  };
  trustedKeys = mkOption {
    type = types.nonEmptyListOf (types.strMatching "v2-[A-Za-z0-9+/]{43}=");
    description = "Fingerprints of the signing keys this menu accepts, as `mistral-sign keygen` prints them.";
  };
  rescuePasswordHash = password ''
    Output of `mistral-sign hash-password`. Without one the recovery
    terminal opens for anyone at the keyboard. Disks stay encrypted either
    way.
  '';
  lockPasswordHash = password ''
    Output of `mistral-sign hash-password`. With one, the menu opens on a
    lock screen and does nothing until the password is typed.
  '';
  autoStart = mkOption {
    type = types.nullOr types.ints.positive;
    default = null;
    example = 10;
    description = ''
      Seconds until the newest generation of this system starts by itself. An
      encrypted system starts counting once it is unlocked. Any key stops it.
      By default the menu waits.
    '';
  };
  ssh.authorizedKeys = mkOption {
    type = types.listOf types.singleLineStr;
    default = [ ];
    description = ''
      SSH public keys that may unlock and start this computer from the menu,
      as `ssh -p 2222 unlock@ADDRESS`. Needs a TPM 2.0 and a cable. Empty turns
      SSH off.
    '';
  };
  ssh.port = mkOption {
    type = types.port;
    default = 2222;
    description = "Port for unlocking. Not 22, so that SSH clients keep the menu's host key and the installed system's apart.";
  };
  networkUnlock = mkOption {
    type = types.bool;
    default = false;
    description = ''
      Unlock without a passphrase while a Tang server on the network answers.
      Needs a TPM 2.0 and a cable. After the next start, run
      `mistral-network-unlock http://SERVER` on the installed system once.
    '';
  };
  wifi =
    let makers = [ "intel" "qualcomm" "mediatek" "realtek" "broadcom" "marvell" ];
    in mkOption {
      type = types.listOf (types.enum makers);
      default = makers;
      example = [ "intel" ];
      description = ''
        Whose Wi-Fi adapters to include drivers and firmware for. All of them is
        about a fifth of the menu, and a smaller one starts a little sooner. An empty
        list leaves Wi-Fi out.
      '';
    };
  singleFile = mkOption {
    type = types.bool;
    default = false;
    description = ''
      Put everything in `mistral.efi`, to copy it to a USB stick or start it over
      the network. Otherwise most of it is in a second file beside it, which the
      firmware does not have to read, and that starts sooner.
    '';
  };
  interface = mkOption {
    type = types.submodule ./interface.nix;
    default = { };
    description = "How the menu looks.";
  };
}
