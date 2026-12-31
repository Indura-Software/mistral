import type { Paint } from "../scene";

/** The lamps of the town, clear of the clock. */
const TOWN = [0.36, 0.45, 0.52, 0.61, 0.68, 0.79, 0.86, 0.95];
/** Where the river begins, down the screen. */
const SHORE = 0.7;
const STARS = [
  { x: 0.07, y: 0.24, r: 0.075, spin: 1 }, { x: 0.27, y: 0.42, r: 0.12, spin: -1 }, { x: 0.43, y: 0.13, r: 0.085, spin: 1 },
  { x: 0.52, y: 0.53, r: 0.06, spin: 1 }, { x: 0.63, y: 0.07, r: 0.055, spin: -1 }, { x: 0.9, y: 0.6, r: 0.07, spin: -1 }, { x: 0.13, y: 0.6, r: 0.05, spin: -1 },
];
const NIGHT = ["#132a63", "#17377d", "#1e4796", "#275aad", "#3a74bf", "#0f2150", "#2a6a9e"];
const LAMP = ["#fff3b8", "#ffd84a", "#f6b81e", "#e2a02c"];
const RIVER = ["#0c1c49", "#10275f", "#163673", "#1c4a86", "#0a173c"];

interface Stroke { x: number; y: number; age: number; life: number; tint: number; size: number }

/**
 * The mistral is the wind Van Gogh painted in at Arles. Short, thick strokes
 * drift with it across the night, and turn around the stars.
 */
export function arles(): Paint {
  // The same night every time.
  let seed = 1888;
  const random = () => (seed = (seed * 16807) % 2147483647) / 2147483647;
  const place = (s: Stroke) => { s.x = random() * 1.08 - 0.06; s.y = random() * SHORE; s.age = 0; s.life = 5 + random() * 7; };
  const strokes: Stroke[] = Array.from({ length: 3000 }, () => {
    const s = { x: 0, y: 0, age: 0, life: 1, tint: random(), size: 0.75 + random() * 0.6 };
    place(s);
    s.age = random() * s.life;
    return s;
  });
  const ripples = Array.from({ length: 900 }, () => ({ x: random(), y: SHORE + (1 - SHORE) * random() ** 0.8, tint: random(), speed: 0.4 + random() })).sort((a, b) => a.y - b.y);
  let before = -1;

  return (c, w, h, t) => {
    const passed = before < 0 ? 0 : Math.min(0.1, t - before);
    before = t;
    const wide = w / h;
    c.fillStyle = "#10224f";
    c.fillRect(0, 0, w, h);
    c.lineCap = "round";

    for (const s of strokes) {
      // From the north-west, in long gusts.
      let dx = 1;
      let dy = 0.2 + 0.5 * Math.sin(s.x * 5 + s.y * 7 - t * 0.12) + 0.2 * Math.sin(s.x * 13 - t * 0.2);
      let lit = 0;
      for (const star of STARS) {
        const [ax, ay] = [(s.x - star.x) * wide, s.y - star.y];
        const d = Math.hypot(ax, ay) / star.r;
        if (d > 3) continue;
        const pull = Math.exp(-d * d * 0.42) * 5;
        dx += (-ay / (d * star.r + 0.004)) * star.spin * pull;
        dy += (ax / (d * star.r + 0.004)) * star.spin * pull;
        lit = Math.max(lit, 1.25 - d * 0.62 - 0.35 * (Math.sin(d * 7) > 0.35 ? 1 : 0));
      }
      const speed = Math.hypot(dx, dy) || 1;
      [dx, dy] = [dx / speed, dy / speed];
      s.x += (dx * passed * 0.022) / wide;
      s.y += dy * passed * 0.022;
      s.age += passed;
      if (s.age > s.life || s.x > 1.06 || s.y > SHORE + 0.01 || s.y < -0.04) place(s);
      // Strokes shrink in and out instead of fading: paint does not fade.
      const grown = Math.min(1, s.age * 1.2, (s.life - s.age) * 1.2);
      if (grown <= 0) continue;
      const length = h * 0.021 * s.size * grown;
      const [x, y] = [s.x * w, s.y * h];
      c.strokeStyle = lit > 0.3 && s.tint < lit ? LAMP[Math.min(3, Math.floor((1.25 - lit) * 3.4))]! : NIGHT[Math.floor(s.tint * NIGHT.length)]!;
      c.lineWidth = h * 0.0092 * s.size * (0.4 + 0.6 * grown);
      c.beginPath();
      c.moveTo(x - dx * length, y - dy * length);
      c.lineTo(x + dx * length, y + dy * length);
      c.stroke();
    }
    for (const star of STARS) {
      c.fillStyle = "#fffbe0";
      c.beginPath();
      c.arc(star.x * w, star.y * h, star.r * h * 0.2, 0, Math.PI * 2);
      c.fill();
    }

    // The far bank, then the Rhône with the lamps of the town in it.
    c.fillStyle = "#0a1533";
    c.beginPath();
    c.moveTo(0, h);
    for (let x = 0; x <= w + 20; x += 20) c.lineTo(x, h * (SHORE - 0.012 - 0.012 * Math.abs(Math.sin(x * 0.011)) - 0.008 * Math.sin(x * 0.037)));
    c.lineTo(w, h);
    c.fill();
    for (const r of ripples) {
      const deep = (r.y - SHORE) / (1 - SHORE);
      let near = 1;
      for (const lamp of TOWN) near = Math.min(near, Math.abs(r.x - lamp) / (0.006 + 0.011 * deep));
      const sway = Math.sin(t * r.speed + r.tint * 20);
      const length = w * (near < 1 ? 0.008 : 0.014) * (0.6 + deep) * (0.85 + 0.15 * sway);
      const [x, y] = [r.x * w + sway * 5, r.y * h + 4];
      c.strokeStyle = near < 1 ? LAMP[1 + Math.floor(r.tint * 3)]! : RIVER[Math.floor(r.tint * RIVER.length)]!;
      c.lineWidth = h * (0.005 + 0.006 * deep);
      c.beginPath();
      c.moveTo(x - length, y);
      c.lineTo(x + length, y);
      c.stroke();
    }
    c.fillStyle = "#ffe58a";
    for (const lamp of TOWN) {
      c.beginPath();
      c.arc(lamp * w, h * (SHORE - 0.006), h * 0.005, 0, Math.PI * 2);
      c.fill();
    }
  };
}
