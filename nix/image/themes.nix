# The colours and fonts of a theme, for what is drawn outside the menu's own page:
# the logo at the start, and the tabs and bar around the terminal and browser.
#
# They repeat what is in ui/src, because neither the logo's build nor the compositor
# can read a stylesheet. view/src/main.rs has them once more, for the browser.
let
  of = ground: ink: accent: font: titleFont: { inherit ground ink accent font titleFont; title = accent; };
in
{
  original = of "#060405" "#f4e8dc" "#f08724" "Barlow Condensed" "League Gothic";
  modern = of "#09090b" "#fafafa" "#d5b465" "Barlow Condensed" "League Gothic";
  mono = of "#0a0a0a" "#ffffff" "#e9e9e9" "Barlow Condensed" "League Gothic";
  # The accent is lighter than the title: small text in the title's red is too dark.
  red = of "#060204" "#f6e6e4" "#d0596d" "Barlow Condensed" "League Gothic" // { title = "#b02a44"; };
  glass = of "#e6f0f7" "#0b2233" "#0b2233" "Geist" "Geist Variable";
  noir = of "#000000" "#efece4" "#efece4" "Courier Prime" "Anton";
  arles = of "#0b1839" "#fdf6dc" "#f9c62f" "Alegreya Sans" "Amarante";
}
