// The themes that are not Evangelion UI's. Each is a stylesheet, scoped to a
// class of its own on the shell. All but `red` have a scene of their own too.
import "@fontsource/anton/latin-400.css";
import "@fontsource/amarante/latin-400.css";
import "@fontsource/alegreya-sans/latin-500.css";
import "@fontsource/alegreya-sans/latin-700.css";
import "./glass.css";
import "./noir.css";
import "./arles.css";
import "./red.css";
import type { EvaTheme } from "../evangelion/theme";
import type { Paint } from "../scene";
import { arles } from "./arles";
import { glass } from "./glass";
import { noir } from "./noir";

export type Theme = EvaTheme | "red" | "glass" | "noir" | "arles";

/** Makes the painter of a theme's scene. The others have the waves instead. */
export const SCENES: Partial<Record<Theme, () => Paint>> = { glass, noir, arles };

/** What EvaShell needs: the theme it knows, and the class that changes it. */
export function dress(theme: Theme): { theme: EvaTheme; className: string } {
  return theme === "modern" || theme === "mono" || theme === "original" ? { theme, className: "" } : { theme: "original", className: `t-${theme}` };
}
