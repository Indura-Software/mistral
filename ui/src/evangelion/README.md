Copied from the Evangelion UI registry (https://www.ff.bio/ui/evangelion, MIT)
on 2026-12-24. What differs from upstream:

- `fonts.ts` and `fonts.css`: the fonts come from npm.
- `waveform.tsx`: moves by the real time since the last frame, however long,
  and has a `density` prop, the canvas pixels per CSS pixel.

The dashboard card (`eu-dash-card`) is not in the registry. Its rules in
`src/app.css` come from the site's Sector Telemetry panel.

Left out on purpose: components that need `@ui-sdk/*` (a beta package),
`topo-map` (downloads map tiles) and the WebGPU post-processing layer.
