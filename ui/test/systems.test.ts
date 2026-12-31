import assert from "node:assert/strict";
import test from "node:test";
import type { Entry, Partition, Status } from "../src/daemon.ts";
import { keyOf, nothing, pick, ready, systems } from "../src/systems.ts";

const entry = (source: string, root: string, id = "1", encrypted = true): Entry =>
  ({ source, id, generation: Number(id), specialisation: null, label: "", created: 0, cmdline: "", root, encrypted });
const partition = (device: string, more: Partial<Partition> = {}): Partition =>
  ({ device, inside: null, filesystem: "ext4", label: "", size: 1e9, opened: false, damaged: null, ...more });
const status = (some: Partial<Status>) => ({ locked: [], partitions: [], failed: [], others: [], entries: [], ...some }) as unknown as Status;
const locked = (dataset: string, on: { label: string; size: number } | null = null) => ({ dataset, supported: true, partition: on });
const names = (s: Partial<Status>) => systems(status(s)).map((x) => `${x.kind} ${x.name}`);

test("pools by name, then partitions by device, then other systems", () => {
  assert.deepEqual(names({
    others: [{ id: 3, label: "Windows" }],
    partitions: [partition("/dev/sdb1"), partition("/dev/sda2", { label: "nixos" })],
    failed: [{ name: "old", reason: "One or more devices missing" }],
    locked: [locked("tank"), locked("/dev/sda3", { label: "", size: 1 })],
    entries: [entry("rpool/nix", "rpool/root", "2"), entry("rpool/nix", "rpool/root", "1")],
  }), ["damaged old", "dataset rpool/root", "locked tank", "partition nixos", "locked /dev/sda3", "partition /dev/sdb1", "other Windows"]);
});

test("a system known before its root is unlocked is listed once, as locked", () => {
  const entries = [entry("rpool/nix", "rpool/crypt/root")];
  assert.deepEqual(names({ locked: [locked("rpool/crypt")], entries }), ["locked rpool/crypt"]);
  assert.deepEqual(names({ entries }), ["dataset rpool/crypt/root"]);
  // One with a name that only begins the same is another one.
  assert.deepEqual(names({ locked: [locked("rpool/cry")], entries }), ["locked rpool/cry", "dataset rpool/crypt/root"]);
});

test("the choice follows what was unlocked", () => {
  const zfs = systems(status({ locked: [locked("a")], entries: [entry("rpool/nix", "rpool/crypt/root")] }));
  assert.equal(pick(zfs, "locked rpool/crypt")?.name, "rpool/crypt/root");
  const inside = { device: "/dev/sda3", label: "", size: 1e9 };
  const luks = systems(status({ locked: [locked("a")], partitions: [partition("/dev/mapper/mistral-1", { inside })] }));
  assert.equal(pick(luks, "locked /dev/sda3")?.key, "partition /dev/mapper/mistral-1");
  assert.equal(luks.at(-1)?.name, "/dev/sda3");
});

test("without a choice, the first one that is not damaged", () => {
  const all = systems(status({ failed: [{ name: "a", reason: "" }], locked: [locked("b")] }));
  assert.equal(pick(all, null)?.name, "b");
  assert.equal(pick([], null), undefined);
});

test("a logical volume has its own name", () => {
  const inside = { device: "/dev/sda3", label: "", size: 1e9 };
  const [lv] = systems(status({ partitions: [partition("/dev/mapper/lab-root", { inside })] }));
  assert.deepEqual([lv?.name, lv?.note, lv?.type], ["lab-root", "/dev/sda3", "LUKS"]);
});

test("an entry leads to its row", () => {
  for (const e of [entry("rpool/nix", "rpool/root"), entry("/dev/sda2", "/dev/disk/by-label/nixos")]) {
    const all = systems(status({ entries: [e], partitions: [partition("/dev/sda2", { opened: true })] }));
    const row = all.find((s) => s.key === keyOf(e));
    assert.ok(row && ready(row), e.source);
  }
});

test("nothing can be started only after everything was looked at", () => {
  const none = (s: Partial<Status>) => nothing(systems(status(s)));
  assert.equal(none({}), true);
  assert.equal(none({ partitions: [partition("/dev/sda2", { opened: true })] }), true);
  assert.equal(none({ partitions: [partition("/dev/sda2")] }), false);
  assert.equal(none({ locked: [locked("a")] }), false);
  assert.equal(none({ others: [{ id: 1, label: "Windows" }] }), false);
});
