import type { Paint } from "../scene";

/** Where the street begins, down the screen. */
const STREET = 0.86;
/** The street lamp, across the screen. */
const LAMP = 0.535;
const GAP = 13;

/** A city in the rain, in ink: black, bone, and one red window. */
export function noir(): Paint {
  // The same city every time.
  let seed = 1941;
  const random = () => (seed = (seed * 16807) % 2147483647) / 2147483647;
  const row = (narrow: number, low: number, high: number) => {
    const all: { x: number; w: number; top: number; tank: boolean }[] = [];
    for (let x = -0.02; x < 1.02; ) {
      const w = narrow * (0.7 + random() * 0.9);
      all.push({ x, w, top: STREET - low - (high - low) * random() ** 1.4, tank: random() > 0.72 });
      x += w + (random() > 0.8 ? 0.008 : 0);
    }
    return all;
  };
  const far = row(0.045, 0.2, 0.56);
  const near = row(0.085, 0.1, 0.36);
  // Someone is still awake, here and there. They turn in now and then, or get up.
  const windows = near.flatMap((b) => {
    const some = [];
    const across = Math.floor(b.w / 0.013) - 1;
    for (let y = b.top + 0.03; y < STREET - 0.05; y += 0.03)
      for (let i = 0; i < across; i++) if (random() > 0.87) some.push({ x: b.x + (b.w - across * 0.013) / 2 + i * 0.013 + 0.003, y, when: random() * 90, red: false });
    return some;
  });
  const middle = windows.filter((o) => o.x > 0.6 && o.x < 0.72);
  if (middle[0]) middle[0].red = true;
  const rain = Array.from({ length: 420 }, () => ({ x: random() * 1.2 - 0.05, y: random(), near: random() ** 2 }));

  return (c, w, h, t) => {
    c.fillStyle = "#0b0b0b";
    c.fillRect(0, 0, w, h);

    // Fog, as a cheap printer would do it: in the size of the dots.
    c.fillStyle = "#2b2b2a";
    c.beginPath();
    for (let i = 0; i * GAP * 0.5 < h * STREET; i++) {
      const y = i * GAP * 0.5;
      for (let x = i % 2 ? GAP / 2 : 0; x < w; x += GAP) {
        const [u, v] = [x / w, y / h];
        const thick = (v - 0.42) * 1.35 + 0.2 * Math.sin(u * 5 - t * 0.16 + v * 4) + 0.13 * Math.sin(u * 11 + t * 0.23 - v * 9);
        const r = Math.min(1, Math.max(0, thick)) * GAP * 0.45;
        if (r < 0.7) continue;
        c.moveTo(x + r, y);
        c.arc(x, y, r, 0, Math.PI * 2);
      }
    }
    c.fill();

    const houses = (all: typeof far, color: string) => {
      c.fillStyle = color;
      for (const b of all) {
        c.fillRect(b.x * w, b.top * h, b.w * w + 1, (STREET - b.top) * h + 1);
        if (!b.tank) continue;
        // A water tower, on legs.
        const [x, y, s] = [(b.x + b.w * 0.55) * w, b.top * h, h * 0.02];
        c.fillRect(x - s, y - s * 2.6, s * 2, s * 1.9);
        c.fillRect(x - s * 0.8, y - s, s * 0.2, s);
        c.fillRect(x + s * 0.6, y - s, s * 0.2, s);
        c.beginPath();
        c.moveTo(x - s * 1.2, y - s * 2.6);
        c.lineTo(x, y - s * 3.5);
        c.lineTo(x + s * 1.2, y - s * 2.6);
        c.fill();
      }
    };
    houses(far, "#171717");
    houses(near, "#050505");
    c.fillStyle = "#000";
    c.fillRect(0, STREET * h, w, h);
    for (const o of windows) {
      if (!o.red && (t + o.when) % 90 < 22) continue;
      c.fillStyle = o.red ? "#c8102e" : "#d9d5c9";
      c.fillRect(o.x * w, o.y * h, w * 0.006, h * 0.016);
      // And again in the wet street, broken up.
      for (let i = 0; i < 3; i++) {
        const y = STREET + (STREET - o.y) * 0.22 + i * 0.014;
        if (y > 1) break;
        c.globalAlpha = 0.34 - i * 0.09;
        c.fillRect(o.x * w + 3 * Math.sin(t * 1.7 + i * 2 + o.when), y * h, w * 0.007, h * 0.006);
        c.globalAlpha = 1;
      }
    }

    // One lamp, and the hard-edged light under it.
    const [lx, ly, ground] = [LAMP * w, h * 0.55, h * (STREET + 0.05)];
    const spread = h * 0.21;
    c.fillStyle = "rgb(239 236 228 / 0.13)";
    c.beginPath();
    c.moveTo(lx - h * 0.012, ly);
    c.lineTo(lx + h * 0.012, ly);
    c.lineTo(lx + spread, ground);
    c.lineTo(lx - spread, ground);
    c.fill();
    c.beginPath();
    c.ellipse(lx, ground, spread, h * 0.026, 0, 0, Math.PI * 2);
    c.fill();
    c.fillStyle = "#000";
    c.fillRect(lx + h * 0.05, ly - h * 0.02, h * 0.007, ground - ly + h * 0.02);
    c.fillRect(lx - h * 0.02, ly - h * 0.02, h * 0.077, h * 0.006);
    c.fillStyle = "#efece4";
    c.fillRect(lx - h * 0.016, ly - h * 0.014, h * 0.032, h * 0.012);

    // Rain, brighter where the light catches it.
    c.lineCap = "butt";
    for (const lit of [false, true]) {
      c.strokeStyle = lit ? "rgb(239 236 228 / 0.85)" : "rgb(239 236 228 / 0.2)";
      c.lineWidth = lit ? 1.6 : 1.3;
      c.beginPath();
      for (const r of rain) {
        const y = ((r.y + t * (1.1 + r.near * 0.9)) % 1.1) - 0.05;
        const x = r.x - y * 0.16;
        const [px, py] = [x * w, y * h];
        const under = py > ly && py < ground && Math.abs(px - lx) < h * 0.012 + ((py - ly) / (ground - ly)) * (spread - h * 0.012);
        if (under !== lit) continue;
        const long = h * (0.022 + 0.045 * r.near);
        c.moveTo(px, py);
        c.lineTo(px + long * 0.16 * (w / h), py - long);
      }
      c.stroke();
    }
  };
}
