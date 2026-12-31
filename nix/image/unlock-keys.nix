# What unlocking by SSH and by a Tang server have in common: a private key for each that
# only this menu can have, and a network that is up from the start.
#
# The keys cannot be in the menu itself, because anyone with the disk can read that. So
# they are in EFI variables, sealed by the TPM under two conditions:
#
# - PCR 7, the Secure Boot state. Another system cannot open them.
# - PCR 13, a register that this menu changes right after it has read them. It cannot be
#   changed back until the next start, so the recovery terminal cannot open them either.
{ config, lib, pkgs, ... }:
let
  cfg = config.mistral;
  ssh = cfg.ssh.authorizedKeys != [ ];
  net = cfg.networkUnlock;

  makeKeys = pkgs.writeShellScript "mistral-keys" ''
    set -eu -o pipefail
    umask 077
    cd /run/mistral-keys
    variable() { echo "/sys/firmware/efi/efivars/$1-6d697374-7261-6c00-0000-000000000000"; }
    # A variable has four bytes of attributes, then the public key on a line, then the
    # sealed one.
    # Not through the usual device, tpmrm0. It saves and restores the TPM's state around
    # each command so that programs can share it, which takes a second instead of a tenth.
    # Nothing else uses the TPM now. "auto" is in case it does.
    unseal() {
      local device
      for device in /dev/tpm0 auto; do
        if tail -c +5 "$(variable "$2")" | tail -n +2 | systemd-creds decrypt --tpm2-device=$device --name="$1" - "$3"; then return 0; fi
      done
      return 1
    }

    # NAME VARIABLE USER PLACE COMMAND: the key, or a new one from COMMAND, which writes `private` and `public`.
    key() {
      local at; at=$(variable "$2")
      if ! unseal "$1" "$2" private; then
        echo "making a new key: $1"
        rm -f private public
        "$5"
        { printf '\7\0\0\0'; cat public; systemd-creds encrypt --with-key=tpm2 --tpm2-pcrs=7+13 --name="$1" private -; } > sealed
        if [ -e "$at" ]; then chattr -i "$at"; fi
        cat sealed > "$at"
      fi
      chown "$3" private
      mv private "$4"
    }
    ssh_key() { ssh-keygen -q -t ed25519 -N "" -C "" -f private; mv private.pub public; }
    network_key() {
      jose jwk gen -i '{"alg":"ECDH-ES+A256KW"}' -o private
      { jose jwk pub -i private; echo; } > public
    }
    ${lib.optionalString ssh "key mistral-ssh MistralSshHostKey unlock ssh ssh_key"}
    ${lib.optionalString net "key mistral-network MistralNetworkKey mistral-net network network_key"}

    pcr=/sys/class/tpm/tpm0/pcr-sha256/13
    before=$(cat $pcr || true)
    ${config.systemd.package}/lib/systemd/systemd-pcrextend --pcr=13 mistral-keys
    after=$(cat $pcr || true)
    # If that quietly did nothing, the recovery terminal could open the keys too. The
    # register shows whether it worked. Where Linux cannot show it, try to open them.
    [ -n "$before" ] && [ -n "$after" ] && [ "$before" != "$after" ] || for k in ${lib.optionalString ssh "mistral-ssh:MistralSshHostKey"} ${lib.optionalString net "mistral-network:MistralNetworkKey"}; do
      if unseal "''${k%:*}" "''${k#*:}" /dev/null 2> /dev/null; then
        echo "the TPM would give the keys out again" >&2
        exit 1
      fi
    done
    # Only now, so that nothing listens on the network with a key the TPM still gives out.
    ${lib.optionalString ssh "mv ssh /run/mistral-ssh/key"}
    ${lib.optionalString net "mv network /run/mistral-network/key"}
  '';
in
{
  config = lib.mkIf (ssh || net) {
    mistral.modules = [ "tpm_crb" "tpm_tis" ];
    mistral.earlyModules = [ "tpm_crb" "tpm_tis" ];

    # Lets its members reach mistrald's socket. What they may ask, mistrald decides by
    # the user.
    users.groups.unlock.gid = 1502;

    systemd.services.mistral-keys = {
      wantedBy = [ "multi-user.target" ];
      before = [ "shutdown.target" ];
      # As early as possible, without waiting for the rest of the system: the TPM is
      # slow, and mistrald reads no disk until this is done.
      unitConfig = { DefaultDependencies = false; RequiresMountsFor = "/sys/firmware/efi/efivars"; };
      after = [ "systemd-tpm2-setup-early.service" ];
      conflicts = [ "shutdown.target" ];
      path = [ config.systemd.package pkgs.e2fsprogs ] ++ lib.optional ssh pkgs.openssh ++ lib.optional net pkgs.jose;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = makeKeys;
        RuntimeDirectory = "mistral-keys mistral-ssh mistral-network";
        RuntimeDirectoryMode = "0711";
        LimitCORE = 0;
        TimeoutStartSec = 30;
      };
    };

    # It would keep the TPM busy at the same moment, only to write a file that is gone at
    # the next start. systemd-tpm2-setup-early has done what is needed.
    systemd.services.systemd-tpm2-setup.enable = false;

    # networkd normally identifies itself to the router by the machine ID, which is new at
    # every start here. By the network card's address, it gets the same address each time.
    systemd.services.systemd-networkd.wantedBy = lib.mkOverride 40 [ "multi-user.target" ];
    systemd.network.networks."99-ethernet-default-dhcp".dhcpV4Config.ClientIdentifier = "mac";
  };
}
