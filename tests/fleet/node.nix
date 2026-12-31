{ lib, pkgs, ... }:
{
  imports = [ ../target.nix ];
  boot.loader.mistral.removable = true;
  boot.loader.efi.canTouchEfiVariables = true; # for the previous menu
  boot.loader.mistral.configurationLimit = 2;
  boot.loader.mistral.ssh.authorizedKeys = [ (builtins.readFile ./ssh.pub) ];
  boot.loader.mistral.networkUnlock = true;
  # The example's disks, under the names that tests/default.nix gives them.
  disko.devices = lib.recursiveUpdate (import ../../examples/fleet/disks.nix) { disk.one.device = "/dev/vdb"; disk.two.device = "/dev/vdc"; };
  boot.loader.mistral.installTo = [ "/boot" "/boot2" ];
  services.openssh.enable = true;
  environment.systemPackages = [ pkgs.efibootmgr ];
  users.users.root.openssh.authorizedKeys.keyFiles = [ ./ssh.pub ];
  networking.useDHCP = true;
}
