const ease = (t: number) => t * t * (3 - 2 * t);

/** A square of soft, folded noise from 0 to 1 that repeats without a seam. */
export function folded(seed: number, size: number): Float32Array {
  let state = seed;
  const lattice = Float32Array.from({ length: 1024 }, () => (state = (state * 16807) % 2147483647) / 2147483647);
  const noise = (x: number, y: number, cells: number) => {
    x = (((x * cells) % cells) + cells) % cells;
    y = (((y * cells) % cells) + cells) % cells;
    const [x0, y0] = [Math.floor(x), Math.floor(y)];
    const at = (i: number, j: number) => lattice[((j % cells) * cells + (i % cells) + cells * 37) % 1024] ?? 0;
    const [u, v] = [ease(x - x0), ease(y - y0)];
    return (at(x0, y0) * (1 - u) + at(x0 + 1, y0) * u) * (1 - v) + (at(x0, y0 + 1) * (1 - u) + at(x0 + 1, y0 + 1) * u) * v;
  };
  const layers = (x: number, y: number) => noise(x, y, 4) * 0.5 + noise(x, y, 9) * 0.28 + noise(x, y, 19) * 0.15 + noise(x, y, 31) * 0.07;
  return Float32Array.from({ length: size * size }, (_, i) => {
    const [x, y] = [(i % size) / size, Math.floor(i / size) / size];
    // Bending the noise by itself is what makes wisps out of blobs.
    return layers(x + 0.6 * layers(x, y + 0.3), y + 0.6 * layers(x + 0.6, y));
  });
}
