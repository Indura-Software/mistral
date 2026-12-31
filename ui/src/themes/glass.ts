import type { Paint } from "../scene";

const RIBBONS = [
  { from: "#7fd8e6", to: "#2aa7d8", middle: 0.24, height: 0.13, wide: 0.17, length: 1.7, speed: 0.045, turn: 0.4 },
  { from: "#ffe36e", to: "#ff9f5a", middle: 0.52, height: 0.17, wide: 0.13, length: 1.3, speed: -0.06, turn: 2.1 },
  { from: "#ff9c8f", to: "#f0609a", middle: 0.66, height: 0.14, wide: 0.15, length: 1.55, speed: 0.07, turn: 3.9 },
  { from: "#8f9bff", to: "#5fc9f2", middle: 0.88, height: 0.1, wide: 0.16, length: 1.9, speed: -0.05, turn: 5.2 },
];
const STEP = 24;

/** Ribbons of colour in daylight, for the glass to bend. */
export function glass(): Paint {
  return (c, w, h, t) => {
    const day = c.createLinearGradient(0, 0, 0, h);
    day.addColorStop(0, "#f4fafd");
    day.addColorStop(1, "#d8e8f3");
    c.fillStyle = day;
    c.fillRect(0, 0, w, h);
    for (const r of RIBBONS) {
      const at = (x: number, off: number) => h * (r.middle + r.height * Math.sin(Math.PI * 2 * (x / (w * r.length) - t * r.speed) + r.turn + off));
      // It twists: its two edges are the same curve, further along or less.
      const edge = (x: number, side: number) => at(x, side * 0.5) + side * h * r.wide * (0.62 + 0.38 * Math.sin((x / w) * 3.1 + t * r.speed * 5 + r.turn));
      const fill = c.createLinearGradient(0, h * (r.middle - r.height - r.wide), w, h * (r.middle + r.height + r.wide));
      fill.addColorStop(0, r.from);
      fill.addColorStop(1, r.to);
      c.globalAlpha = 0.72;
      c.fillStyle = fill;
      c.beginPath();
      for (let x = 0; x <= w + STEP; x += STEP) c.lineTo(x, edge(x, -0.5));
      for (let x = w + STEP; x >= 0; x -= STEP) c.lineTo(x, edge(x, 0.5));
      c.fill();
      // The light along its upper edge.
      c.globalAlpha = 0.8;
      c.strokeStyle = "#fff";
      c.lineWidth = 2;
      c.beginPath();
      for (let x = 0; x <= w + STEP; x += STEP) c.lineTo(x, edge(x, -0.5));
      c.stroke();
    }
    c.globalAlpha = 1;
  };
}
