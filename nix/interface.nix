# How the menu looks: `interface` in options.nix.
{ lib, ... }:
let
  choice = default: values: description: lib.mkOption {
    type = lib.types.enum values;
    inherit default description;
  };
in
{
  options = {
    name = lib.mkOption {
      type = lib.types.strMatching ".{1,40}";
      default = "MISTRAL";
      description = "Title at the top of the menu.";
    };
    theme = choice "original" [ "original" "modern" "mono" "red" "glass" "noir" "arles" ] "Colours, type and backdrop. `glass` is light, and needs a graphics card for the glass to be clear.";
    backdrop = choice "auto" [ "auto" "waveform" "swell" "none" ] "What to draw behind the menu. `auto` is the theme's own: `waveform` for the first four. `waveform` has the larger, darker `swell` behind it.";
    motion = choice "full" [ "full" "reduced" ] "Whether to animate.";
    kanji = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "The Japanese beside the titles in `original`, `modern`, `mono` and `red`. The other themes have none.";
    };
    logo = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      example = lib.literalExpression "./logo.png";
      description = "Picture to show while the menu starts, PNG or SVG. It is centred, at most 960x480 pixels, on the theme's background. By default, `name` in the theme's lettering.";
    };
    graphics = choice "auto" [ "auto" "cpu" "gpu" ] ''
      What draws the screen. `auto` uses the graphics card if it works, and the
      processor if not. `gpu` skips the check that it is a real card. NVIDIA
      cards always leave the drawing to the processor.
    '';
    scale = lib.mkOption {
      type = lib.types.nullOr (lib.types.numbers.between 0.5 4);
      default = null;
      example = 2;
      description = "Size of everything on screen. By default it follows the display: 1 up to 1920x1200, 1.25 at 2560x1440, 1.875 at 4K.";
    };
    display = lib.mkOption {
      type = lib.types.nullOr (lib.types.strMatching "[A-Za-z0-9-]+");
      default = null;
      example = "DP-1";
      description = "Which display shows the menu and recovery, by connector. While it is not connected, another one does. By default the first one found.";
    };
    rotate = lib.mkOption {
      type = lib.types.attrsOf (lib.types.enum [ 0 90 180 270 ]);
      default = { };
      example = { "DP-2" = 90; };
      description = "Displays that stand on their side, by connector, and how far to turn the picture clockwise. `\"*\"` is every display. A display does not say how it stands.";
    };
    timeZone = lib.mkOption {
      type = lib.types.strMatching "[A-Za-z0-9_+/-]+";
      default = "UTC";
      example = "Europe/Paris";
      description = "Time zone of the clock. Follows your system's `time.timeZone` if that is set.";
    };
    hardwareClockInLocalTime = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Follows the system option of the same name. Usual when Windows shares the computer.";
    };
    keyboard = {
      layout = lib.mkOption {
        type = lib.types.strMatching "[a-z]+(,[a-z]+)*";
        default = "us";
        example = "de";
        description = "XKB layout used to type passphrases.";
      };
      variant = lib.mkOption {
        type = lib.types.strMatching "[a-z0-9_,-]*";
        default = "";
        example = "dvorak";
        description = "XKB variant.";
      };
    };
    components = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      example = lib.literalExpression "./my-components";
      description = ''
        Folder with an index.tsx that replaces parts of the menu with your own
        React components. It runs where the disk passphrase is typed, so only
        use code you trust. See examples/components.
      '';
    };
  };
}
