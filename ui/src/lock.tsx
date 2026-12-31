import { useEffect, useRef, type ReactNode } from "react";
import { folded } from "./noise";

const SIZE = 192;

const ease = (t: number) => t * t * (3 - 2 * t);

function cloud(seed: number, color: string) {
  const noise = folded(seed, SIZE);
  const canvas = document.createElement("canvas");
  canvas.width = canvas.height = SIZE;
  const c = canvas.getContext("2d")!;
  c.fillStyle = color;
  c.fillRect(0, 0, SIZE, SIZE);
  const image = c.getImageData(0, 0, SIZE, SIZE);
  for (let i = 0; i < SIZE * SIZE; i++) {
    image.data[i * 4 + 3] = 255 * ease(Math.min(1, Math.max(0, (noise[i]! - 0.34) / 0.34)));
  }
  c.putImageData(image, 0, 0);
  return canvas;
}

/**
 * Smoke. Drawn small and stretched to the size of the page, because the
 * stretching blurs it for almost nothing, where a real blur would be too much for
 * the processor. `heat` stirs it and `wrong` reddens it; both fade.
 */
function draw(screen: HTMLCanvasElement, calm: boolean) {
  const canvas = document.createElement("canvas");
  canvas.width = SIZE;
  canvas.height = 120;
  const style = getComputedStyle(screen);
  const color = (name: string) => style.getPropertyValue(name).trim() || "#888";
  const main = canvas.getContext("2d")!;
  const puff = document.createElement("canvas");
  puff.width = canvas.width;
  puff.height = canvas.height;
  const p = puff.getContext("2d")!;
  const mask = cloud(77, "#fff");
  const smoke = [
    { image: cloud(11, color("--eu-accent")), scale: 1.25, x: 5, y: -9, turn: 0.011, alpha: 0.6 },
    { image: cloud(29, color("--eu-muted")), scale: 1.7, x: -7, y: -5, turn: -0.008, alpha: 0.5 },
    { image: cloud(53, color("--m-haze")), scale: 1.45, x: 4, y: -11, turn: 0.006, alpha: 0.16 },
  ];
  const feel = { heat: 0, wrong: 0 };

  const layer = (image: HTMLCanvasElement, scale: number, x: number, y: number, angle: number) => {
    p.save();
    p.translate(puff.width / 2, puff.height / 2);
    p.rotate(angle);
    p.scale(scale, scale);
    p.translate(x % SIZE, y % SIZE);
    p.fillStyle = p.createPattern(image, "repeat")!;
    p.fillRect(-2 * SIZE, -2 * SIZE, 4 * SIZE, 4 * SIZE);
    p.restore();
  };

  let t = 40;
  let last = performance.now();
  let frame = 0;
  const paint = () => {
    main.clearRect(0, 0, canvas.width, canvas.height);
    main.globalCompositeOperation = "lighter";
    smoke.forEach((s, i) => {
      p.globalCompositeOperation = "copy";
      p.fillStyle = "transparent";
      p.fillRect(0, 0, puff.width, puff.height);
      p.globalCompositeOperation = "source-over";
      layer(s.image, s.scale, t * s.x, t * s.y, t * s.turn);
      // Two clouds sliding across each other: the shapes keep changing.
      p.globalCompositeOperation = "destination-in";
      layer(mask, s.scale * 1.6, t * -s.y * 0.6 + i * 40, t * s.x * 0.6, -t * s.turn);
      main.globalAlpha = Math.min(1, s.alpha * (0.75 + 0.6 * feel.heat + 0.5 * feel.wrong));
      main.drawImage(puff, 0, 0);
    });
    // A wrong password stains all of it.
    main.globalCompositeOperation = "source-atop";
    main.globalAlpha = Math.min(1, 0.9 * feel.wrong);
    main.fillStyle = color("--eu-alert");
    main.fillRect(0, 0, canvas.width, canvas.height);
    main.globalAlpha = 1;
    const { clientWidth: w, clientHeight: h } = screen;
    if (screen.width !== w || screen.height !== h) [screen.width, screen.height] = [w, h];
    const out = screen.getContext("2d")!;
    out.globalCompositeOperation = "copy";
    out.globalAlpha = 0.6;
    out.drawImage(canvas, 0, 0, w, h);
  };
  const tick = (now: number) => {
    frame = requestAnimationFrame(tick);
    const passed = (now - last) / 1000;
    last = now;
    t += passed * (0.7 + 2.5 * feel.heat);
    feel.heat *= 0.25 ** passed;
    feel.wrong *= 0.45 ** passed;
    paint();
  };
  paint();
  if (!calm) frame = requestAnimationFrame(tick);
  return { feel, repaint: () => calm && paint(), stop: () => cancelAnimationFrame(frame) };
}

/** Nothing here says that a password is wanted. The smoke is the only sign that typing does something. */
export function Lock({ calm, onTry, children }: { calm: boolean; onTry: (password: string) => Promise<boolean>; children: ReactNode }) {
  const canvas = useRef<HTMLCanvasElement>(null);
  const input = useRef<HTMLInputElement>(null);
  const smoke = useRef<ReturnType<typeof draw> | null>(null);
  const trying = useRef(false);

  useEffect(() => {
    smoke.current = draw(canvas.current!, calm);
    return () => smoke.current?.stop();
  }, [calm]);

  const feel = (change: { heat?: number; wrong?: number }) => {
    if (!smoke.current) return;
    Object.assign(smoke.current.feel, change);
    smoke.current.repaint();
  };

  return (
    <form
      className="m-lock"
      onMouseDown={(e) => {
        e.preventDefault();
        input.current?.focus();
      }}
      onSubmit={async (e) => {
        e.preventDefault();
        const field = input.current;
        if (!field?.value || trying.current) return;
        const password = field.value;
        field.value = "";
        trying.current = true;
        feel({ heat: 1, wrong: 0 });
        if (!(await onTry(password))) feel({ heat: 0.4, wrong: 1 });
        trying.current = false;
      }}
    >
      <canvas ref={canvas} aria-hidden="true" />
      <input
        ref={input}
        type="password"
        autoComplete="off"
        aria-label="Password"
        autoFocus
        onBlur={(e) => e.currentTarget.focus()}
        onInput={() => feel({ heat: Math.min(1, (smoke.current?.feel.heat ?? 0) + 0.3), wrong: 0 })}
        onKeyDown={(e) => {
          if (e.key === "Escape") e.currentTarget.value = "";
          if (e.key === "Tab") e.preventDefault();
        }}
      />
      <div className="m-page">{children}</div>
    </form>
  );
}
