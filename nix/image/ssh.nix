# Unlocking over SSH, for computers nobody sits at. Off unless there are keys to let in.
#
# This is the one way in from the network while the menu takes passphrases, so it gives
# as little as possible: sshd runs without root, and whatever is asked, it starts
# mistral-unlock, which can only unlock a disk and start a system. unlock-keys.nix
# makes the host key.
{ config, lib, pkgs, parts, ... }:
let
  cfg = config.mistral.ssh;
  sshdConfig = pkgs.writeText "sshd_config" ''
    HostKey /run/mistral-ssh/key
    AuthorizedKeysFile ${pkgs.writeText "authorized_keys" (lib.concatLines cfg.authorizedKeys)}
    # sshd would refuse the key file, because of who owns the Nix store. Nobody can write
    # to it here.
    StrictModes no
    AuthenticationMethods publickey
    PasswordAuthentication no
    KbdInteractiveAuthentication no
    UsePAM no
    AllowUsers unlock
    ForceCommand ${parts.core}/bin/mistral-unlock
    DisableForwarding yes
    PermitUserRC no
    PrintMotd no
    PrintLastLog no
    PidFile none
    LoginGraceTime 30
    ClientAliveInterval 15
  '';
in
{
  config = lib.mkIf (cfg.authorizedKeys != [ ]) {
    users.users.unlock = { isSystemUser = true; uid = 1502; group = "unlock"; shell = pkgs.bashInteractive; };

    systemd.sockets.mistral-ssh = {
      wantedBy = [ "multi-user.target" ];
      requires = [ "mistral-keys.service" ];
      after = [ "mistral-keys.service" ];
      # Sockets normally open before any service starts. This one has to wait for the
      # service that makes its key, and systemd would find a cycle in that.
      unitConfig.DefaultDependencies = false;
      conflicts = [ "shutdown.target" ];
      before = [ "shutdown.target" ];
      listenStreams = [ (toString cfg.port) ];
      socketConfig = { Accept = true; MaxConnections = 32; MaxConnectionsPerSource = 8; };
    };
    systemd.services."mistral-ssh@" = {
      # Anyone can connect and leave; do not keep a record of each in memory.
      unitConfig.CollectMode = "inactive-or-failed";
      serviceConfig = {
        ExecStart = "${pkgs.openssh}/bin/sshd -i -e -f ${sshdConfig}";
        User = "unlock";
        Group = "unlock";
        StandardInput = "socket";
        StandardError = "journal";
        NoNewPrivileges = true;
        CapabilityBoundingSet = "";
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        InaccessiblePaths = [ "-/etc/mistral" "-/run/mistral-network" "-/run/mistral-session" "-/run/mistral-web-socket" "-/run/seatd.sock" "-/run/dbus" ];
        LimitCORE = 0;
      };
    };

    networking.firewall.allowedTCPPorts = [ cfg.port ];
  };
}
