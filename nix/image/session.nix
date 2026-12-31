# What is on the screen: the compositor with the menu, and the terminal and
# browser of recovery. graphics.nix says what draws them.
{ config, lib, pkgs, parts, ... }:
let
  cfg = config.mistral;

  # The menu is laid out for 2048x1152, so 4K is drawn at 1.875 and 1440p at 1.25.
  # In steps of an eighth. Never below 1, where text gets too small to read: app.css
  # makes room on small displays instead.
  # A display can be connected at any time, so this keeps running.
  scaleDisplays = pkgs.writeShellScript "scale-displays" ''
    scale() {
      ${sway}/bin/swaymsg -r -t get_outputs | ${lib.getExe pkgs.jq} -r --argjson fixed ${builtins.toJSON cfg.interface.scale} '
        .[] | select(.active)
        | ($fixed // ([.current_mode.width, .current_mode.height] | [max / 2048, min / 1152] | min * 8 | floor / 8 | [., 1] | max | [., 4] | min)) as $want
        | select((.scale - $want | fabs) > 0.01) | "\(.name) \($want)"' |
      while read -r name want; do
        echo "display $name: scale $want"
        ${sway}/bin/swaymsg -q output "$name" scale "$want"
      done
    }
    scale
    [ "$1" = once ] || ${sway}/bin/swaymsg -r -m -t subscribe '["output"]' | while read -r _; do scale; done
  '';

  look = (import ./themes.nix).${cfg.interface.theme};

  swayConfig = pkgs.writeText "sway.conf" ''
    input type:keyboard {
      xkb_layout "${cfg.interface.keyboard.layout}"
      xkb_variant "${cfg.interface.keyboard.variant}"
    }
    ${lib.concatStrings (lib.mapAttrsToList (name: turn: ''
      output "${name}" transform ${if turn == 0 then "normal" else toString turn}
    '') cfg.interface.rotate)}
    ${lib.optionalString (cfg.interface.display != null) ''
      workspace F1 output ${cfg.interface.display}
      workspace F2 output ${cfg.interface.display}
    ''}
    xwayland disable
    default_border none
    focus_follows_mouse no
    focus_on_window_activation none
    # F1 is the menu and F2 is recovery. Not "1" and "2": the compositor gives numbers to
    # displays by itself, and one of these could end up on the wrong one.
    assign [app_id="mistral-ui"] workspace F1
    # foot, or Ghostty, which has no name of its own here.
    assign [app_id="^(mistral-term|GTK Application)$"] workspace F2
    assign [app_id="mistral-web"] workspace F2
    for_window [app_id="^(mistral-term|GTK Application)$"] focus, title_format "TERMINAL"
    # Not the page's own title, which could claim to be the terminal.
    for_window [app_id="mistral-web"] focus, title_format "BROWSER"

    # The terminal and the browser each fill the screen, with a tab for each
    # once both are open. Super+S puts them side by side.
    workspace_layout tabbed
    hide_edge_borders --i3 none
    font pango:${look.font}, Bold 12
    titlebar_padding 14 6
    title_align center
    client.focused ${look.accent} ${look.accent} ${look.ground} ${look.accent} ${look.accent}
    client.focused_inactive ${look.ground} ${look.ground} ${look.accent} ${look.ground} ${look.ground}
    client.unfocused ${look.ground} ${look.ground} ${look.accent} ${look.ground} ${look.ground}

    # `nop`, or the compositor takes the names from here for other displays.
    bindsym F1 nop; workspace F1
    bindsym F2 nop; workspace F2
    bindsym Mod4+Left focus left
    bindsym Mod4+Right focus right
    bindsym Mod4+f fullscreen toggle
    bindsym Mod4+s layout toggle tabbed splith
    # Not on screen: for a graphics card that starts but shows nonsense.
    bindsym Mod4+g exec '[ "$MISTRAL_GPU" = 1 ] && touch $XDG_RUNTIME_DIR/gpu-failed && ${sway}/bin/swaymsg exit'

    # Drawn by the compositor outside every window, so a web page cannot
    # cover it or pretend to be the menu.
    bar hints {
      # Until the menu is there.
      mode invisible
      swaybar_command ${sway}/bin/swaybar
      position bottom
      font pango:DejaVu Sans 10
      status_command ${pkgs.writeShellScript "hints" ''
        echo "F1 MENU   F2 RECOVERY   SUPER+ARROWS SWITCH   SUPER+S SPLIT   SUPER+F FULL"
        exec ${pkgs.coreutils}/bin/sleep infinity
      ''}
      colors {
        background ${look.ground}
        statusline ${look.ink}
        focused_workspace ${look.accent} ${look.accent} ${look.ground}
        inactive_workspace ${look.ground} ${look.ground} ${look.ink}
      }
    }

    exec ${parts.core}/bin/mistral-wl-sandbox /run/mistral-web-socket/wayland
    exec ${scaleDisplays}
    exec ${pkgs.writeShellScript "ui" ''
      # The logo stays until the menu has a window to put in its place.
      ${pkgs.swaybg}/bin/swaybg -m center -c '${logo.ground}' -i ${logo}/logo.png &
      logo=$!
      {
        ${sway}/bin/swaymsg -t subscribe '["window"]' > /dev/null
        ${pkgs.coreutils}/bin/sleep 1
        ${sway}/bin/swaymsg -q bar hints mode dock
        kill $logo
      } &
      ${scaleDisplays} once
      # The keyboard goes where the menu is, when there are several displays.
      ${sway}/bin/swaymsg -q workspace F1
      export MISTRAL_SCALE=$(${sway}/bin/swaymsg -r -t get_outputs | ${lib.getExe pkgs.jq} '[.[] | select(.focused)][0].scale // 1')
      while :; do
        ${parts.view}/bin/mistral-view ui ${parts.mkUi cfg.interface.components} /run/mistral/daemon.sock '${logo.ground}' ${logo}/logo.png
        if [ "$MISTRAL_GPU" = 1 ]; then
          ${pkgs.coreutils}/bin/touch $XDG_RUNTIME_DIR/gpu-failed
          ${sway}/bin/swaymsg exit
        fi
        ${pkgs.coreutils}/bin/sleep 1
      done
    ''}
  '';
  inherit (config.system.build) logo;
  sway = pkgs.sway-unwrapped.override { enableXWayland = false; };

  # GTK would otherwise wait for desktop services that are not here: accessibility,
  # and a daemon that stores settings.
  gtkEnv = {
    GDK_BACKEND = "wayland";
    GTK_A11Y = "none";
    GSETTINGS_BACKEND = "memory";
    XDG_DATA_DIRS = lib.makeSearchPath "share" [
      "${pkgs.gtk4}/share/gsettings-schemas/${pkgs.gtk4.name}"
      "${pkgs.gsettings-desktop-schemas}/share/gsettings-schemas/${pkgs.gsettings-desktop-schemas.name}"
    ];
    FONTCONFIG_FILE = "/etc/fonts/fonts.conf";
  };

  footConfig = pkgs.writeText "foot.ini" ''
    app-id=mistral-term
    title=Recovery terminal
    font=DejaVu Sans Mono:size=12
    pad=10x10
    [colors-dark]
    background=060405
    foreground=f4e8dc
  '';

  rescueTools = with pkgs; [
    config.boot.zfs.package
    bashInteractive coreutils util-linux findutils gnugrep gnused gawk less nano
    gptfdisk parted dosfstools e2fsprogs cryptsetup smartmontools nvme-cli pciutils
    lvm2 efibootmgr rsync curl openssh iproute2 iputils kmod gnutar zstd nixos-enter
  ];

  rescueShell = pkgs.writeText "rescuerc" ''
    export PATH=${lib.makeBinPath rescueTools}:/run/current-system/sw/bin HOME=/root
    PS1='\[\e[33m\]mistral\[\e[0m\]:\w# '
    cd /root
    cat <<'EOF'
    Recovery terminal. You are root and disks can be written.

      zpool import                     list pools
      zpool import -R /mnt POOL        import one under /mnt
      zfs load-key -a && zfs mount -a  unlock and mount its datasets
      mount -t zfs POOL/root /mnt      mount one "legacy" dataset
      nixos-enter --root /mnt          enter the installed system
      zpool export -a                  release everything before restarting

    EOF
  '';
in
{
  config = {
    # DejaVu has nearly every character, for the terminal and web pages. The other is
    # for the browser's buttons. The menu's page brings its own.
    fonts.packages = lib.mkForce [
      pkgs.dejavu_fonts
      (pkgs.runCommand "mistral-font" { } "install -Dt $out/share/fonts/truetype ${{
        "Barlow Condensed" = "${pkgs.barlow}/share/fonts/truetype/BarlowCondensed-{Medium,Bold}.ttf";
        "Geist" = "${pkgs.geist-font}/share/fonts/truetype/Geist-{Medium,Bold}.ttf";
        "Courier Prime" = "${pkgs.courier-prime}/share/fonts/truetype/CourierPrime-{Regular,Bold}.ttf";
        "Alegreya Sans" = "${pkgs.alegreya-sans}/share/fonts/truetype/AlegreyaSans-{Medium,Bold}.ttf";
      }.${look.font}}")
    ];
    fonts.fontconfig.enable = true;

    users.users.mistral-ui = { isSystemUser = true; uid = 1500; group = "mistral-ui"; extraGroups = [ "seat" ]; };
    users.groups.mistral-ui = { };
    users.users.mistral-web = { isSystemUser = true; uid = 1501; group = "mistral-web"; home = "/run/mistral-web"; };
    users.groups.mistral-web = { };
    services.seatd.enable = true;

    systemd.tmpfiles.rules = [
      "d /mnt 0755 root root -"
      # setgid, so the socket made here belongs to the browser's group
      "d /run/mistral-web-socket 2750 mistral-ui mistral-web -"
    ];

    # What drawing the menu is about to need, in that order. start.nix reads these
    # files ahead, because unpacking them takes longer than anything else that is
    # done with them, and the processor has cores to spare at that moment.
    system.build.ahead = pkgs.runCommand "mistral-ahead" { } ''
      drivers=$(find -L ${if config.hardware.graphics.enable then "${config.hardware.graphics.package}/lib" else "/var/empty"} -maxdepth 1 -name '*.so' | sort | grep -E 'gallium|EGL|gbm' || true)
      web=${pkgs.webkitgtk_6_0}
      for f in $drivers ${sway}/bin/sway ${parts.view}/bin/mistral-view $(find -L $web/libexec -type f -name 'WebKit*Process' | sort) \
        $web/lib/lib{webkitgtk,javascriptcoregtk}-6.0.so.?; do
        echo $f
        ${lib.getBin pkgs.glibc}/bin/ldd $f 2> /dev/null | awk '$2 == "=>" && $3 ~ "^/nix" { print $3 }' || true
      done | awk '!seen[$0]++' > $out
      grep -q libwebkitgtk $out; grep -q libwlroots $out
      find -L ${lib.getLib pkgs.icu}/lib/libicudata.so.?? ${parts.mkUi cfg.interface.components} -type f | sort >> $out
    '';

    systemd.services.mistral-session = {
      wantedBy = [ "multi-user.target" ];
      requires = [ "mistrald.service" "seatd.service" ];
      after = [ "mistrald.service" "seatd.service" "systemd-tmpfiles-setup.service" ];
      environment = gtkEnv // {
        XDG_RUNTIME_DIR = "/run/mistral-session";
        XDG_CACHE_HOME = "/run/mistral-session/cache";
        HOME = "/run/mistral-session";
        LIBSEAT_BACKEND = "seatd";
      };
      path = [ pkgs.bash pkgs.coreutils ];
      unitConfig.StartLimitIntervalSec = 0;
      serviceConfig = {
        ExecStart = "${sway}/bin/sway --unsupported-gpu -c ${swayConfig}";
        User = "mistral-ui";
        Group = "mistral-ui";
        SupplementaryGroups = [ "seat" "video" "render" "mistral-web" ];
        RuntimeDirectory = "mistral-session";
        RuntimeDirectoryMode = "0700";
        # The process that sees passphrases cannot open a network connection.
        # PrivateNetwork would be simpler, but displays and keyboards plugged in
        # later are announced over netlink, and it hides those too. The other two
        # lines close the ways around the first: 32-bit system calls, which it does
        # not cover, and io_uring, which opens sockets without a system call.
        RestrictAddressFamilies = [ "AF_UNIX" "AF_NETLINK" ];
        SystemCallArchitectures = "native";
        SystemCallFilter = [ "~io_uring_setup io_uring_enter io_uring_register" ];
        NoNewPrivileges = true;
        CapabilityBoundingSet = "";
        ProtectSystem = "strict";
        ReadWritePaths = [ "/run/mistral-web-socket" ];
        PrivateTmp = true;
        LimitCORE = 0;
        Restart = "always";
        RestartSec = 1;
        TimeoutStopSec = 5;
      };
    };

    systemd.services.mistral-terminal = {
      serviceConfig = {
        ExecStart = "${cfg.terminal footConfig} ${pkgs.bashInteractive}/bin/bash --rcfile ${rescueShell}";
        RuntimeDirectory = "mistral-terminal";
      };
      environment = gtkEnv // {
        HOME = "/root";
        XDG_RUNTIME_DIR = "/run/mistral-terminal";
        WAYLAND_DISPLAY = "/run/mistral-session/wayland-1";
      };
    };

    systemd.services.mistral-browser = {
      environment = gtkEnv // {
        XDG_RUNTIME_DIR = "/run/mistral-web";
        XDG_CACHE_HOME = "/run/mistral-web/cache";
        HOME = "/run/mistral-web";
        WAYLAND_DISPLAY = "/run/mistral-web-socket/wayland";
        GIO_EXTRA_MODULES = "${pkgs.glib-networking}/lib/gio/modules";
        SSL_CERT_FILE = "/etc/ssl/certs/ca-certificates.crt";
      };
      serviceConfig = {
        ExecStart = "${parts.view}/bin/mistral-view web ${cfg.interface.theme}";
        User = "mistral-web";
        Group = "mistral-web";
        RuntimeDirectory = "mistral-web";
        RuntimeDirectoryMode = "0700";
        NoNewPrivileges = true;
        CapabilityBoundingSet = "";
        ProtectSystem = "strict";
        PrivateTmp = true;
        # Of the graphics card, only the part that draws. With the rest, a web page
        # that broke out could read or replace what is on the screen.
        DevicePolicy = "closed";
        DeviceAllow = map (n: "/dev/dri/renderD${toString n} rw") [ 128 129 130 131 ];
        InaccessiblePaths = [ "-/run/mistral" "-/run/mistral-session" "-/run/mistral-terminal" "-/run/mistral-wifi" "-/run/mistral-ssh" "-/run/mistral-network" "-/run/seatd.sock" "-/run/dbus" "-/etc/mistral" "-/root" ];
        MemoryMax = "60%";
        OOMScoreAdjust = 500;
        LimitCORE = 0;
      };
    };
  };
}
