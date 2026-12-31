# From the firmware's own logo to the menu without any text in between. The systemd
# stub shows our logo before Linux starts. The graphics driver turns the screen
# black when it takes over, so view/splash.c paints it again.
{ config, lib, pkgs, parts, ... }:
let
  cfg = config.mistral.interface;
  look = (import ./themes.nix).${cfg.theme};

  logo = pkgs.runCommand "mistral-logo" { nativeBuildInputs = [ pkgs.imagemagick pkgs.librsvg pkgs.woff2 pkgs.fontconfig ]; } ''
    ${if cfg.logo != null then "cp ${cfg.logo} picture" else ''
      # The menu's own fonts.
      mkdir -p fonts home
      for f in $(find ${parts.mkUi null} -name '*.woff2' | grep -E '/(league-gothic|geist|anton|amarante)-latin-'); do
        cp --no-preserve=mode $f fonts/; woff2_decompress fonts/$(basename $f); rm fonts/$(basename $f)
      done
      export HOME=$PWD/home
      cat > fonts.conf << END
      <fontconfig><dir>$PWD/fonts</dir><dir>${pkgs.dejavu_fonts}</dir><cachedir>$PWD/home</cachedir></fontconfig>
    END
      export FONTCONFIG_FILE=$PWD/fonts.conf
      fc-list | grep -F '${look.titleFont}'
      cat > logo.svg << 'END'
    <svg xmlns="http://www.w3.org/2000/svg" width="8000" height="320"><text x="4000" y="220" text-anchor="middle" font-family="${look.titleFont}, DejaVu Sans" font-size="180"${lib.optionalString (cfg.theme == "glass") " font-weight=\"300\""} letter-spacing="4" fill="${look.title}">${lib.escapeXML cfg.name}</text></svg>
    END
      rsvg-convert logo.svg -o picture
    ''}
    # The size is for the smallest displays. The corner's colour fills the rest of the screen.
    magick picture -background '${look.ground}' -trim +repage -resize '960x480>' -flatten -bordercolor '${look.ground}' -border 2 -type TrueColor -depth 8 BMP3:logo.bmp
    [ "$(od -An -tu1 -j 28 -N 1 logo.bmp | tr -d ' ')" = 24 ]
    mkdir $out; cp logo.bmp $out/; magick logo.bmp $out/logo.png
  '';

  quiet = pkgs.writeShellScript "quiet" "echo 0 > /proc/sys/kernel/printk";

  paint = pkgs.runCommandCC "mistral-splash" { } ''
    mkdir -p $out/bin
    $CC -O2 -Wall -Werror ${../../view/splash.c} -o $out/bin/splash
  '';
in
{
  # Not through kernelParams: NixOS puts its own level after those, and the last one
  # counts. At 3 the screen shows only what stops a start. The journal has it all.
  boot.consoleLogLevel = 3;
  boot.kernelParams = [ "quiet" "systemd.show_status=false" "vt.global_cursor_default=0" ];

  boot.uki.settings.UKI.Splash = "${logo}/logo.bmp";
  # session.nix shows it again, until the menu has drawn itself.
  system.build.logo = logo // { inherit (look) ground; };

  # The kernel announces a restart at its highest level, and systemd turns the level
  # up just before. It does so twice, the second time in the small system that it
  # ends in, so it has to be turned down in both.
  systemd.shutdown.mistral-quiet = quiet;
  systemd.shutdownRamfs.contents."/etc/systemd/system-shutdown/mistral-quiet".source = quiet;

  # NixOS syncs the pools here. Ours are read-only, which it would complain about on
  # the screen.
  systemd.shutdownRamfs.contents."/etc/systemd/system-shutdown/zpool".source =
    lib.mkForce (pkgs.writeShellScript "zpool-sync" "${config.boot.zfs.package}/bin/zpool sync 2> /dev/null || true");

  systemd.services.mistral-splash = {
    description = "Show the logo until the menu is there";
    unitConfig.DefaultDependencies = false;
    wantedBy = [ "sysinit.target" ];
    after = [ "systemd-modules-load.service" ];
    # "simple", so that nothing waits for a picture. If it fails, the screen just
    # stays black for a moment.
    serviceConfig = { Type = "simple"; ExecStart = "-${paint}/bin/splash ${logo}/logo.bmp"; };
  };
}
