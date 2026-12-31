import { useCallback, useRef, type ReactNode } from "react";
import { Scene, type Paint } from "./scene";

/**
 * Far to near. Each is a fan of lines, the same curve shifted a little each
 * time, like the waves in front. `length` is in screen widths and `speed` in
 * lengths a second; a negative one runs left.
 */
const FANS = [
  { color: "#120e0f", width: 3, lines: 14, length: 1.9, height: 0.52, middle: 0.46, speed: 0.13, spread: 0.075 },
  { color: "#161112", width: 2.5, lines: 12, length: 1.45, height: 0.44, middle: 0.56, speed: -0.17, spread: 0.085 },
  { color: "#1b1415", width: 2, lines: 10, length: 1.15, height: 0.38, middle: 0.5, speed: 0.22, spread: 0.09 },
];
const STEP = 16;

/**
 * How far along its wave a point is, both 0 to 1. Waves come in at the left
 * short and slow, and are drawn out to several times that on their way across.
 */
export const stretched = (u: number) => Math.log1p(STRETCH * u) / Math.log1p(STRETCH);
const STRETCH = 7;

const fans: Paint = (c, w, h, t) => {
  for (const f of FANS) {
    c.beginPath();
    for (let i = 0; i < f.lines; i++) {
      // The fan opens and closes slowly, and its outer lines are flatter.
      const shift = i * f.spread * (1 + 0.35 * Math.sin(t * 0.4 + f.length));
      const height = h * f.height * (1 - 0.035 * i);
      for (let x = 0; x <= w + STEP; x += STEP) {
        // Those that run left are drawn out to the left.
        const along = f.speed > 0 ? stretched(x / w) : 1 - stretched(1 - Math.min(1, x / w));
        const y = h * f.middle + height * Math.sin(Math.PI * 2 * (along / f.length - t * f.speed) + shift * Math.PI);
        if (x === 0) c.moveTo(x, y);
        else c.lineTo(x, y);
      }
    }
    c.strokeStyle = f.color;
    c.lineWidth = f.width;
    c.stroke();
  }
};

/**
 * Large, dark sine waves behind everything: movement more than a picture.
 * `children` can hold one more canvas, which is drawn over them at half
 * strength and not shown itself. On a 4K display, putting a canvas on the
 * screen takes far longer than drawing in it, so there is only one.
 */
export function Swell({ calm, children }: { calm: boolean; children?: ReactNode }) {
  const over = useRef<HTMLDivElement>(null);
  const make = useCallback((): Paint => (c, w, h, t) => {
    fans(c, w, h, t);
    const front = over.current?.querySelector("canvas");
    if (!front?.width) return;
    c.globalAlpha = 0.5;
    c.drawImage(front, 0, 0, w, h);
    c.globalAlpha = 1;
  }, []);
  return (
    <>
      <Scene make={make} calm={calm} clear />
      {children && <div className="m-back m-unseen" ref={over} aria-hidden="true">{children}</div>}
    </>
  );
}
