# Test image only: faults that disks and drivers can have, but QEMU cannot make.
# QEMU's serial number says which. Each happens once.
{ config, lib, pkgs, ... }:
let
  # Runs `test` in the place of the program, and then the program.
  instead = name: test: pkgs.writeShellScript name ''
    once() { [ ! -e /run/faults/$1.done ] && : > /run/faults/$1.done; }
    ${test}
    exec /run/faults/${name} "$@"
  '';
  search = instead "zpool" ''
    if [ "$*" = "import -d /dev" ] && once search; then
      sleep 10
      echo "cannot open '/dev/zfs': Input/output error" >&2; exit 1
    fi
  '';
  unlock = instead "zfs" ''
    if [ "$1" = load-key ] && once unlock; then
      echo "Key load error: Input/output error" >&2; exit 1
    fi
  '';
  # The first time is after reading the entries, the second when one starts.
  busy = instead "umount" ''
    if [ "$2" = /run/mistral/mnt ] && ! once first && once second; then
      echo "umount: /run/mistral/mnt: target is busy." >&2; exit 32
    fi
  '';
in
{
  systemd.services.faults = {
    wantedBy = [ "mistrald.service" ];
    before = [ "mistrald.service" ];
    path = [ config.boot.zfs.package pkgs.util-linux pkgs.coreutils ];
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
    script = ''
      fault() {
        at=$(readlink -f "$(command -v "$1")")
        cp "$at" "/run/faults/$1"
        mount --bind "$2" "$at"
      }
      serial=$(cat /sys/class/dmi/id/product_serial)
      case $serial in mistral-fault-*) mkdir -p /run/faults; mount -t tmpfs -o mode=0755 none /run/faults ;; esac
      case $serial in
        mistral-fault-search) fault zpool ${search} ;;
        mistral-fault-start) fault zfs ${unlock}; fault umount ${busy} ;;
      esac
    '';
  };
}
