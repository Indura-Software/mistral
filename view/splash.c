// Paints the logo again. When the graphics driver takes the screen over from the
// firmware, it turns black, and the menu is not there yet.
// usage: splash LOGO.bmp (24 bits a pixel)
//
// Writes to the framebuffer, because this has to be on the screen long before
// anything that could draw a picture properly has started.
#include <fcntl.h>
#include <linux/fb.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

static uint32_t le32(const uint8_t *p) { return p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24; }

int main(int argc, char **argv) {
  static uint8_t bmp[16 << 20];
  FILE *f = argc == 2 ? fopen(argv[1], "rb") : NULL;
  size_t size = f ? fread(bmp, 1, sizeof bmp, f) : 0;
  if (size < 54 || bmp[28] != 24) return 1;
  long w = le32(bmp + 18), h = le32(bmp + 22), row = (w * 3 + 3) & ~3L, at = le32(bmp + 10);
  if (w < 1 || h < 1 || w > 8192 || h > 8192 || at + row * h > (long)size) return 1;

  int fb = open("/dev/fb0", O_RDWR | O_CLOEXEC);
  struct fb_var_screeninfo v;
  struct fb_fix_screeninfo x;
  if (fb < 0 || ioctl(fb, FBIOGET_VSCREENINFO, &v) || ioctl(fb, FBIOGET_FSCREENINFO, &x)) return 1;
  if (v.bits_per_pixel != 32) return 1;
  uint32_t *line = malloc(x.line_length);
  if (!line) return 1;
  long left = ((long)v.xres - w) / 2, top = ((long)v.yres - h) / 2;
  for (long y = 0; y < v.yres; y++) {
    for (long c = 0; c < v.xres; c++) {
      // The logo has a border in the background's colour, so its first pixel does
      // for the rest of the screen. BMP files have the bottom row first.
      int in = c >= left && c < left + w && y >= top && y < top + h;
      const uint8_t *p = bmp + at + (in ? (h - 1 - (y - top)) * row + (c - left) * 3 : 0);
      line[c] = (uint32_t)p[2] << v.red.offset | (uint32_t)p[1] << v.green.offset | (uint32_t)p[0] << v.blue.offset;
    }
    if (pwrite(fb, line, v.xres * 4, y * (long)x.line_length) < 0) return 1;
  }
  // Some drivers leave the screen off until the first mode is set. Does nothing if
  // the menu already has it.
  v.activate = FB_ACTIVATE_NOW | FB_ACTIVATE_FORCE;
  return ioctl(fb, FBIOPUT_VSCREENINFO, &v) ? 1 : 0;
}
