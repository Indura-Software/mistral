import { useEffect, useRef } from "react";

/** Draws one moment, `t` seconds in, on a canvas of `w` by `h` CSS pixels. */
export type Paint = (c: CanvasRenderingContext2D, w: number, h: number, t: number) => void;

/** Whether to draw at the display's own resolution. Only a graphics card can keep up with that at 4K. */
export const FINE = new URLSearchParams(location.search).has("gpu");

/**
 * A picture behind everything, moving by the real time that passed. `clear`
 * lets the page show through where nothing is drawn.
 */
export function Scene({ make, calm, clear = false }: { make: () => Paint; calm: boolean; clear?: boolean }) {
  const ref = useRef<HTMLCanvasElement>(null);
  useEffect(() => {
    const canvas = ref.current!;
    const c = canvas.getContext("2d", { alpha: clear })!;
    const paint = make();
    let t = 3;
    const draw = () => {
      const { clientWidth: w, clientHeight: h } = canvas;
      const fine = FINE ? window.devicePixelRatio : 1;
      const [pw, ph] = [Math.round(w * fine), Math.round(h * fine)];
      if (canvas.width !== pw || canvas.height !== ph) [canvas.width, canvas.height] = [pw, ph];
      c.setTransform(pw / w, 0, 0, ph / h, 0, 0);
      if (clear) c.clearRect(0, 0, w, h);
      paint(c, w, h, t);
    };
    draw();
    const again = new ResizeObserver(draw);
    again.observe(canvas);
    let frame = 0;
    let last = performance.now();
    // Drawing and typing share a thread. Where frames are slow, letters would lag behind, so the picture rests a moment after each key.
    let usual = 16;
    let typed = -Infinity;
    const onKey = () => (typed = performance.now());
    window.addEventListener("keydown", onKey, true);
    const step = (now: number) => {
      frame = requestAnimationFrame(step);
      const passed = now - last;
      last = now;
      if (usual > 30 && now - typed < 250) return;
      usual += (Math.min(passed, 200) - usual) * 0.1;
      t += passed / 1000;
      draw();
    };
    if (!calm) frame = requestAnimationFrame(step);
    return () => {
      cancelAnimationFrame(frame);
      window.removeEventListener("keydown", onKey, true);
      again.disconnect();
    };
  }, [make, calm, clear]);
  return <canvas className="m-swell" ref={ref} aria-hidden="true" />;
}
