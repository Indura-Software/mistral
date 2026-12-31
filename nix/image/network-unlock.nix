# Unlocking without anyone there, while a Tang server on the network answers.
#
# On the installed system, `mistral-network-unlock` encrypts the passphrase twice and
# puts it in an EFI variable. Reading it back takes the server, so a stolen computer
# stays locked, and this menu's own key (unlock-keys.nix), so nobody else on the
# network can do it. The server never sees the passphrase.
{ config, lib, pkgs, parts, ... }:
let
  unlock = pkgs.writeShellScript "network-unlock" ''
    shopt -s lastpipe
    declare -A todo
    tail -c +5 /sys/firmware/efi/efivars/MistralNetworkUnlock-6d697374-7261-6c00-0000-000000000000 2> /dev/null |
      while IFS=$'\t' read -r dataset secret; do todo[$dataset]=$secret; done
    [ ''${#todo[@]} -gt 0 ] || echo "network unlock is not set up yet"
    said=
    while [ ''${#todo[@]} -gt 0 ]; do
      for dataset in "''${!todo[@]}"; do
        # Not with <<<, which adds a newline that jose does not accept.
        if ! inner=$(printf %s "''${todo[$dataset]}" | jose jwe dec -i- -k /run/mistral-network/key 2> /dev/null); then
          echo "$dataset: made for another key, set network unlock up again"
          unset "todo[$dataset]"
          continue
        fi
        # Whoever could write EFI variables chose this address, and curl would take a file
        # or an option for one as well.
        url=$(jose b64 dec -i- <<< "''${inner%%.*}" | jose fmt -j- -Og clevis -g tang -g url -Su-)
        case $url in http://* | https://*) ;; *) echo "$dataset: no server"; unset "todo[$dataset]"; continue ;; esac
        if ! passphrase=$([ -z "$said" ] || exec 2> /dev/null; printf %s "$inner" | clevis-decrypt-tang); then
          # After a power cut, the server may still be starting too. Said once, not every
          # three seconds.
          [ -n "$said" ] || echo "$dataset: no answer from $url, still trying"
          said=1
          continue
        fi
        ${parts.core}/bin/mistral-unlock "$dataset" <<< "$passphrase"
        # 1: the menu is not ready, or busy. Anything else is final.
        [ $? = 1 ] || unset "todo[$dataset]"
      done
      [ ''${#todo[@]} = 0 ] || sleep 3
    done
  '';
in
{
  config = lib.mkIf config.mistral.networkUnlock {
    users.users.mistral-net = { isSystemUser = true; uid = 1503; group = "unlock"; };

    systemd.services.mistral-network-unlock = {
      wantedBy = [ "multi-user.target" ];
      requires = [ "mistral-keys.service" ];
      after = [ "mistral-keys.service" "mistrald.service" "systemd-networkd.service" ];
      # The server can be given by name.
      wants = [ "systemd-resolved.service" ];
      path = [ pkgs.jose pkgs.clevis pkgs.curl ];
      serviceConfig = {
        ExecStart = unlock;
        User = "mistral-net";
        Group = "unlock";
        NoNewPrivileges = true;
        CapabilityBoundingSet = "";
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        InaccessiblePaths = [ "-/etc/mistral" "-/run/mistral-ssh" "-/run/mistral-session" "-/run/mistral-web-socket" "-/run/seatd.sock" "-/run/dbus" ];
        LimitCORE = 0;
      };
    };
  };
}
