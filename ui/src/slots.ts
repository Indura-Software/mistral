import type { ComponentType } from "react";
import type { Entry } from "./daemon";

/** The parts of the menu a user can replace. Every one is optional. */
export interface Slots {
  /** Top left, also on the lock screen. */
  Header?: ComponentType<{ name: string }>;
  /** Fills the screen behind everything. */
  Backdrop?: ComponentType<{ state: "idle" | "locked" | "busy" | "error"; calm: boolean }>;
  /** Shown for about a second while a system starts. */
  Booting?: ComponentType<{ entry: Entry; calm: boolean }>;
}
