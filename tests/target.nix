# The NixOS that the tests install to an encrypted pool and boot.
{ config, lib, pkgs, ... }:
{
  boot.loader.mistral = {
    enable = true;
    gpu = "virtio";
    trustedKeys = [ (lib.fileContents ./keys/signing.pub) ];
    rescuePasswordHash = lib.fileContents ./keys/rescue.hash;
    autoStart = 30;
    secureBoot.keyFile = "/var/lib/mistral/db.key";
    secureBoot.certFile = "/var/lib/mistral/db.pem";
    # Test image only: copy the log to the serial port and report what the
    # hostile inputs in vm.py managed to change.
    extraModules = [
      ({ pkgs, ... }: {
        environment.systemPackages = [ pkgs.wayland-utils ];
        systemd.services.probe = {
          wantedBy = [ "multi-user.target" ];
          before = [ "mistral-session.service" ];
          serviceConfig = { Type = "oneshot"; StandardOutput = "file:/dev/ttyS0"; };
          script = ''
            echo "PROBE cmdline=$(cat /proc/cmdline)"
            echo "PROBE credentials=$(ls /run/credentials/@system /run/credentials/@encrypted 2>/dev/null | tr '\n' ' ')"
            echo "PROBE stub=$(find /run/systemd/stub /.extra -type f 2>/dev/null | tr '\n' ' ')"
            echo "PROBE evil=$(ls -d /run/evil* /etc/evil* 2>/dev/null | tr '\n' ' ')"
            echo "PROBE layout=$(systemctl cat mistral-session | grep -o '/nix/store/[^ ]*sway.conf' | head -1 | xargs grep xkb_layout)"
            # Would udev load a driver for an Intel AX210 by itself, and can mistrald find it?
            ax210=pci:v00008086d00002725sv00008086sd00000020bc02sc80i00
            echo "PROBE wifi_loaded=$(grep -c '^cfg80211 ' /proc/modules)"
            echo "PROBE wifi_auto=$(${pkgs.kmod}/bin/modprobe -b -n -v $ax210 2>&1 | grep -c iwlwifi)"
            echo "PROBE wifi_unblocked=$(${pkgs.kmod}/bin/modprobe -C /var/empty -n -v $ax210 2>&1 | grep -c iwlwifi)"
            echo "PROBE wifi_asked=$(${pkgs.kmod}/bin/modprobe -C /var/empty -R $ax210 2>&1)"
            echo "PROBE done"
          '';
        };
        systemd.services.probe.after = [ "mistrald.service" ];
      })
      ./wifi-ap.nix
      ./faults.nix
      {
        # The last one is where systemd asks for the size of the screen, and waits for the answer.
        boot.kernelParams = [ "console=ttyS0" "console=tty0" ];
        services.journald.settings.Journal = { ForwardToConsole = "yes"; TTYPath = "/dev/ttyS0"; MaxLevelConsole = "info"; };
      }
    ];
  };

  networking.hostName = "target";
  time.timeZone = "Europe/Paris";
  networking.hostId = "deadbeef";
  system.stateVersion = "26.11";
  documentation.enable = false;
  boot.initrd.availableKernelModules = [ "virtio_pci" "virtio_blk" "xhci_pci" "usb_storage" "uas" "sd_mod" ];
  boot.kernelParams = [ "console=ttyS0" ];
  boot.zfs.devNodes = "/dev";
  boot.zfs.requestEncryptionCredentials = [ "rpool/crypt" ];
  users.allowNoPasswordLogin = true;
  specialisation.debug.configuration.boot.kernelParams = [ "mistral.test=specialisation" ];

  systemd.services.report = {
    wantedBy = [ "multi-user.target" ];
    path = [ config.boot.zfs.package pkgs.util-linux ];
    serviceConfig = { Type = "oneshot"; StandardOutput = "file:/dev/ttyS0"; };
    script = ''
      echo "TARGET-BOOTED root=$(findmnt -no SOURCE /) key=$(zfs get -Ho value keystatus rpool/crypt 2>/dev/null || echo none) cmdline=$(cat /proc/cmdline) left=$(ls -d /.mistral /run/cryptsetup-keys.d 2>/dev/null | tr '\n' , | grep . || echo none)"
    '';
  };
}
