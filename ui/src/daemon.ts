// The only way out of this page: one JSON request, one JSON reply. What can be asked, and
// what is refused, is decided in core/src/bin/mistrald. These types only mirror it.
import type { Theme } from "./themes";

export interface Entry {
  source: string;
  id: string;
  generation: number;
  specialisation: string | null;
  label: string;
  created: number;
  /** Kernel parameters. */
  cmdline: string;
  root: string;
  encrypted: boolean;
}

export interface Partition {
  device: string;
  /** The LUKS partition it was unlocked from. */
  inside: { device: string; label: string; size: number } | null;
  filesystem: string;
  label: string;
  size: number;
  /** Looked inside. Its systems, if any, are in `entries`. */
  opened: boolean;
  /** Why it cannot be read. */
  damaged: string | null;
}

export interface Network {
  id: string;
  name: string;
  security: "open" | "password" | "unsupported";
  bars: number;
}

export interface Status {
  version: string;
  gpu: string;
  secure_boot: "on" | "off" | "setup";
  config: {
    name: string;
    theme: Theme;
    backdrop: "auto" | "waveform" | "swell" | "none";
    motion: "full" | "reduced";
    kanji: boolean;
    time_zone: string;
  };
  rescue_password: boolean;
  /** The terminal, browser or network has been opened, and recovery not closed since. */
  recovery: boolean;
  /** The menu has a password and is waiting for it. */
  screen_locked: boolean;
  /** There is a way out, by cable or Wi-Fi. */
  online: boolean;
  wifi: { networks: Network[]; connected: string | null } | null;
  /** Encryption roots, and LUKS partitions with their device as `dataset`. */
  locked: { dataset: string; supported: boolean; partition: { label: string; size: number } | null }[];
  partitions: Partition[];
  /** Pools that would not import. */
  failed: { name: string; reason: string }[];
  notes: string[];
  /** This one starts by itself in `ms`, unless someone is there. */
  starting: { source: string; id: string; ms: number } | null;
  others: { id: number; label: string }[];
  entries: Entry[];
}

export type Request =
  | { op: "status" }
  | { op: "enter"; password: string }
  | { op: "look" }
  | { op: "stay" }
  | { op: "open_partition"; device: string }
  | { op: "other"; id: number }
  | { op: "unlock"; dataset: string; passphrase: string }
  | { op: "boot"; source: string; id: string; cmdline: string | null; password: string }
  | { op: "terminal"; password: string }
  | { op: "browser"; password: string }
  | { op: "wifi_scan"; password: string }
  | { op: "wifi_join"; id: string; password: string }
  | { op: "wifi_look" }
  | { op: "leave" }
  | { op: "power"; action: "reboot" | "poweroff" | "firmware" };

interface Bridge {
  postMessage(message: string): Promise<string>;
}

const bridge = (window as { webkit?: { messageHandlers?: { mistral?: Bridge } } }).webkit?.messageHandlers?.mistral;

async function demo(request: Request): Promise<string> {
  if (!import.meta.env.DEV) throw new Error("The system service is not reachable");
  return (await import("./demo")).demo(request);
}

/** Takes away the logo, which covers the page until then. */
export function shown() {
  void bridge?.postMessage("shown");
}

export async function send(request: Request): Promise<Status> {
  const raw = bridge ? await bridge.postMessage(JSON.stringify(request)) : await demo(request);
  const reply = JSON.parse(raw) as { ok?: Status; error?: string };
  if (reply.error !== undefined || !reply.ok) throw new Error(reply.error ?? "No reply from the system");
  return reply.ok;
}
