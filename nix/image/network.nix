# The network. Installed, but nothing starts it: a menu that takes passphrases has no
# business being reachable. mistrald starts mistral-network.target when someone opens
# the browser. SSH and network unlock start it themselves (unlock-keys.nix).
{ lib, ... }:
{
  config = {
    networking.useNetworkd = true;
    networking.useDHCP = true;
    networking.nftables.enable = true;
    # The firewall only has to be up before the network is. NixOS would have it hold up
    # the whole start.
    systemd.services.nftables = {
      wantedBy = lib.mkForce [ "multi-user.target" "systemd-networkd.service" ];
      requiredBy = [ "systemd-networkd.service" ];
      before = [ "systemd-networkd.service" ];
    };
    systemd.network.wait-online = { anyInterface = true; timeout = 25; };
    services.resolved.enable = true;
    services.resolved.settings.Resolve = { LLMNR = "false"; MulticastDNS = "false"; };
    services.timesyncd.enable = true;
    systemd.services.systemd-networkd.wantedBy = lib.mkForce [ ];
    systemd.sockets.systemd-networkd.wantedBy = lib.mkForce [ ];
    systemd.services.systemd-networkd-wait-online.wantedBy = lib.mkForce [ ];
    systemd.services.systemd-resolved.wantedBy = lib.mkForce [ ];
    systemd.services.systemd-timesyncd.wantedBy = lib.mkForce [ ];
    systemd.targets.mistral-network = {
      requires = [ "systemd-networkd.service" "systemd-networkd-wait-online.service" ];
      wants = [ "systemd-resolved.service" "systemd-timesyncd.service" ];
      after = [ "systemd-networkd-wait-online.service" "systemd-resolved.service" ];
    };
  };
}
