// A touch of bloom for the terminal, like the glow in the menu.
void mainImage(out vec4 color, in vec2 at) {
  color = texture(iChannel0, at / iResolution.xy);
  float gap = max(1.5, iResolution.y / 700.0);  // wider on displays with more pixels
  vec3 glow = vec3(0.0);
  float total = 0.0;
  for (int x = -4; x <= 4; x++) {
    for (int y = -4; y <= 4; y++) {
      float weight = exp(-float(x * x + y * y) / 7.0);
      glow += weight * texture(iChannel0, (at + gap * vec2(x, y)) / iResolution.xy).rgb;
      total += weight;
    }
  }
  // Less a little, or the dark background would glow too and turn grey.
  color.rgb += 0.4 * max(glow / total - 0.04, 0.0) * (1.0 - color.rgb);
}
