// Stands in for mistrald under `npm run dev`, in an ordinary browser. Not included in builds.
// `demo` is the right answer to every password. ?lock, ?theme=noir and ?kanji=0 change what is shown.
import type { Entry, Request, Status } from "./daemon";
import type { Theme } from "./themes";

const query = new URLSearchParams(location.search);
let demoShut = query.has("lock");
let demoUnlocked = false;
let demoLuks = false;
let demoRecovery = false;
const demoOpened = new Set<string>();
let demoWifi: Status["wifi"] = null;
let demoStart = 0;
export async function demo(request: Request): Promise<string> {
  await new Promise((r) => setTimeout(r, 400));
  if ("password" in request && request.op !== "wifi_join" && request.op !== "enter" && !demoRecovery && request.op !== "boot" && request.password !== "demo")
    return JSON.stringify({ error: "Wrong recovery password" });
  if (request.op === "enter") {
    if (request.password !== "demo") return JSON.stringify({ error: "Wrong password" });
    demoShut = false;
  }
  if (request.op === "unlock") {
    if (request.passphrase !== "demo") return JSON.stringify({ error: "Wrong passphrase" });
    if (request.dataset.startsWith("/dev/")) demoLuks = true;
    else {
      demoUnlocked = true;
      demoStart = Date.now() + 15000;
    }
  }
  if (!["status", "look", "unlock"].includes(request.op)) demoStart = 0;
  if (["terminal", "browser", "wifi_scan"].includes(request.op)) demoRecovery = true;
  if (request.op === "leave") {
    demoRecovery = false;
    demoWifi = null;
  }
  if (request.op === "wifi_scan") {
    demoWifi = {
      connected: null,
      networks: [
        { id: "1", name: "Home", security: "password", bars: 4 },
        { id: "2", name: "Cafe", security: "open", bars: 2 },
        { id: "3", name: "Office", security: "unsupported", bars: 1 },
      ],
    };
  }
  if (request.op === "wifi_join" && demoWifi) {
    const n = demoWifi.networks.find((x) => x.id === request.id);
    if (n?.security === "password" && request.password !== "demo") return JSON.stringify({ error: "Could not join Home. Check the password." });
    demoWifi = { ...demoWifi, connected: n?.name ?? null };
  }
  if (request.op === "open_partition") demoOpened.add(request.device);
  const entry = (generation: number, source = "rpool/nix", root = "rpool/root"): Entry => ({
    source, id: String(generation), generation, specialisation: null,
    label: "NixOS 26.11 (Linux 6.18.70)", created: 1766600000 - (60 - generation) * 86400, root,
    cmdline: "init=/nix/store/8q2v5m1x0rj3k7c4w9z6bnd1fhs2ylap-nixos-system-lab-26.11/init root=fstab loglevel=4 amd_pstate=active lsm=landlock,yama,bpf", encrypted: source === "rpool/nix",
  });
  const status: Status = {
    version: "dev", gpu: "virtio", secure_boot: "off", rescue_password: !demoRecovery, recovery: demoRecovery, wifi: demoWifi, online: !!demoWifi?.connected, notes: [],
    screen_locked: demoShut,
    starting: demoStart ? { source: "rpool/nix", id: "58", ms: Math.max(0, demoStart - Date.now()) } : null,
    failed: [{ name: "old", reason: "One or more devices missing" }],
    config: { name: "MISTRAL", theme: (query.get("theme") ?? "original") as Theme, backdrop: "auto", motion: "full", kanji: query.get("kanji") !== "0", time_zone: Intl.DateTimeFormat().resolvedOptions().timeZone },
    others: [{ id: 3, label: "Windows Boot Manager" }],
    partitions: [
      ...(demoLuks ? [{ device: "/dev/mapper/mistral-demo", inside: { device: "/dev/nvme0n1p3", label: "", size: 1e12 }, filesystem: "ext4", label: "", size: 1e12, opened: true, damaged: null }] : []),
      { device: "/dev/sda2", inside: null, filesystem: "ext4", label: "nixos", size: 250e9, opened: demoOpened.has("/dev/sda2"), damaged: null },
      { device: "/dev/sdb1", inside: null, filesystem: "btrfs", label: "", size: 2e12, opened: demoOpened.has("/dev/sdb1"), damaged: demoOpened.has("/dev/sdb1") ? "Its filesystem is damaged and could not be read." : null },
    ],
    locked: [...(demoUnlocked ? [] : [{ dataset: "rpool", supported: true, partition: null }]), { dataset: "tank/lab", supported: true, partition: null }, ...(demoLuks ? [] : [{ dataset: "/dev/nvme0n1p3", supported: true, partition: { label: "", size: 1e12 } }])],
    entries: [
      ...(demoUnlocked ? [58, 57, 55, 51].map((g) => entry(g)) : []),
      ...(demoLuks ? [31, 30].map((g) => entry(g, "/dev/mapper/mistral-demo", "/dev/mapper/cryptroot")) : []),
      ...(demoOpened.has("/dev/sda2") ? [12, 11].map((g) => entry(g, "/dev/sda2", "/dev/disk/by-label/nixos")) : []),
    ],
  };
  return JSON.stringify({ ok: status });
}
