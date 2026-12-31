// Everything that can be started, as one list: ZFS datasets first, then
// partitions, then systems with their own boot loader.
import type { Entry, Partition, Status } from "./daemon";

export type Tone = "mint" | "amber" | "blue" | "monolith" | "emergency";
export type System = { key: string; name: string; note?: string; type: string; size?: string; state: [string, Tone] } & (
  | { kind: "locked"; dataset: string; supported: boolean }
  | { kind: "dataset"; entries: Entry[] }
  | { kind: "partition"; partition: Partition; entries: Entry[] }
  | { kind: "damaged"; reason: string }
  | { kind: "other"; id: number }
);

const DAMAGED: [string, Tone] = ["Damaged", "emergency"];
const READY: [string, Tone] = ["Ready", "mint"];

function size(bytes: number) {
  const units = ["B", "kB", "MB", "GB", "TB"];
  const i = Math.min(units.length - 1, Math.max(0, Math.floor(Math.log10(bytes || 1) / 3)));
  const n = bytes / 1000 ** i;
  return `${n < 10 && i > 0 ? n.toFixed(1) : Math.round(n)} ${units[i]}`;
}

export function systems(status: Status): System[] {
  const roots = new Map<string, Entry[]>();
  for (const e of status.entries.filter((e) => !e.source.startsWith("/dev/"))) roots.set(e.root, [...(roots.get(e.root) ?? []), e]);

  const zfs: System[] = [
    ...status.locked.filter((l) => !l.partition).map((l) => ({
      kind: "locked" as const, key: `locked ${l.dataset}`, name: l.dataset, type: "ZFS", state: ["Locked", "amber"] as [string, Tone],
      dataset: l.dataset, supported: l.supported,
    })),
    // With /nix unencrypted, kernels are known before their root is unlocked. It is listed once, as locked.
    ...[...roots].filter(([root, entries]) => !entries[0]?.encrypted || !status.locked.some((l) => `${root}/`.startsWith(`${l.dataset}/`))).map(([root, entries]) => ({
      kind: "dataset" as const, key: `zfs ${root}`, name: root, type: "ZFS", state: READY, entries,
      note: entries[0]?.encrypted ? undefined : "not encrypted",
    })),
    ...status.failed.map((f) => ({ kind: "damaged" as const, key: `pool ${f.name}`, name: f.name, type: "ZFS", state: DAMAGED, reason: f.reason })),
  ];
  // By name, so a dataset stays where it was when it is unlocked.
  zfs.sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));

  // An encrypted one looks the same after it is unlocked, and stays where it was.
  const row = (p: { device: string; label: string; size: number }, type: string) => ({
    device: p.device, name: p.label || p.device, note: p.label ? p.device : undefined, type, size: size(p.size),
  });
  const inside = (p: Partition) => {
    if (!p.inside) return null;
    if (p.device.startsWith("/dev/mapper/mistral-")) return row(p.inside, "LUKS");
    // A logical volume, by its own name.
    return { ...row(p, "LUKS"), device: p.inside.device, name: p.device.replace("/dev/mapper/", ""), note: p.inside.device };
  };
  const partitions = [
    ...status.locked.flatMap((l) => (l.partition ? [{
      ...row({ ...l.partition, device: l.dataset }, "LUKS"),
      kind: "locked" as const, key: `locked ${l.dataset}`, state: ["Locked", "amber"] as [string, Tone], dataset: l.dataset, supported: l.supported,
    }] : [])),
    ...status.partitions.map((p) => {
      const entries = status.entries.filter((e) => e.source === p.device);
      const at = { ...inside(p) ?? row(p, p.filesystem || "?"), key: `partition ${p.device}` };
      if (p.damaged) return { ...at, kind: "damaged" as const, state: DAMAGED, reason: p.damaged };
      const state: [string, Tone] = !p.opened ? ["Unopened", "blue"] : entries.length ? READY : ["Empty", "monolith"];
      return { ...at, kind: "partition" as const, partition: p, entries, state };
    }),
  ];
  partitions.sort((a, b) => (a.device < b.device ? -1 : a.device > b.device ? 1 : 0));

  return [
    ...zfs,
    ...partitions,
    ...status.others.map((o) => ({ kind: "other" as const, key: `other ${o.id}`, name: o.label, type: "EFI", state: READY, id: o.id })),
  ];
}

/** The `key` of the system an entry belongs to. */
export const keyOf = (e: Entry) => (e.source.startsWith("/dev/") ? `partition ${e.source}` : `zfs ${e.root}`);

/** Unlocked or open, with something to start. */
export const ready = (s: System) => s.kind === "other" || ((s.kind === "dataset" || s.kind === "partition") && s.entries.length > 0);

/** Everything has been looked at and nothing can be started. */
export const nothing = (all: System[]) => !all.some((s) => ready(s) || s.kind === "locked" || (s.kind === "partition" && !s.partition.opened));

/** The chosen system, or what it turned into: unlocking replaces a locked dataset with the roots inside it. */
export function pick(all: System[], key: string | null): System | undefined {
  const exact = all.find((s) => s.key === key);
  const first = all.find((s) => s.kind !== "damaged") ?? all[0];
  if (exact || !key?.startsWith("locked ")) return exact ?? first;
  const dataset = key.slice("locked ".length);
  const unlocked = all.find((s) => s.kind === "partition" && s.partition.inside?.device === dataset);
  return unlocked ?? all.find((s) => s.kind === "dataset" && (s.name === dataset || s.name.startsWith(`${dataset}/`))) ?? first;
}
