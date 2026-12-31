// Copies the menu's large file to memory and checks the copy, before anything in it
// is used. Ends with 0 only if all of it is right; otherwise TO is removed.
// usage: load FROM TO SIZE TOP
//
// The copy is checked, not the file: whoever can write to the disk could change the
// file after the check.
//
// The first SIZE bytes of FROM are the contents. After them comes a list with the
// SHA-256 of each 256 KiB. TOP is the SHA-256 of that list, and it and SIZE come from
// the signed file. One hash over everything would be as safe, but could only be
// computed from start to end. The pieces can be read and hashed on every processor
// core at once. That and large pages (nix/image/start.nix) made this take 81 ms
// instead of 130 on the first laptop.
//
// SHA-256 is written out here because this runs before any library is there, and a
// static crypto library would have to be read and checked by the firmware.
#define _GNU_SOURCE
#include <cpuid.h>
#include <errno.h>
#include <fcntl.h>
#include <immintrin.h>
#include <pthread.h>
#include <sched.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

enum { PIECE = 256 << 10, LANES = 3, MAX_THREADS = 16 };

static const uint32_t K[64] __attribute__((aligned(16))) = {
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
};
static const uint32_t H[8] = { 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19 };

typedef uint32_t state[8];

// For processors without the SHA instructions, which `lanes` needs. Slower, but
// without it the menu would not start there at all.
static void plain(state h, const uint8_t *p, size_t blocks) {
  for (; blocks--; p += 64) {
    uint32_t w[64], v[8];
#define ROR(x, n) ((x) >> (n) | (x) << (32 - (n)))
    for (int i = 0; i < 16; i++) w[i] = (uint32_t)p[i * 4] << 24 | p[i * 4 + 1] << 16 | p[i * 4 + 2] << 8 | p[i * 4 + 3];
    for (int i = 16; i < 64; i++)
      w[i] = w[i - 16] + (ROR(w[i - 15], 7) ^ ROR(w[i - 15], 18) ^ w[i - 15] >> 3) + w[i - 7] + (ROR(w[i - 2], 17) ^ ROR(w[i - 2], 19) ^ w[i - 2] >> 10);
    memcpy(v, h, sizeof v);
    for (int i = 0; i < 64; i++) {
      uint32_t a = v[0], e = v[4];
      uint32_t t = v[7] + (ROR(e, 6) ^ ROR(e, 11) ^ ROR(e, 25)) + ((e & v[5]) ^ (~e & v[6])) + K[i] + w[i];
      uint32_t u = (ROR(a, 2) ^ ROR(a, 13) ^ ROR(a, 22)) + ((a & v[1]) ^ (a & v[2]) ^ (v[1] & v[2]));
      memmove(v + 1, v, 7 * sizeof *v);
      v[4] += t;
      v[0] = t + u;
    }
    for (int i = 0; i < 8; i++) h[i] += v[i];
  }
}

// Each of these instructions needs the result of the one before, so with one piece
// at a time the processor mostly waits. Three pieces side by side fill the gaps, and
// take about half the time.
#define SHA __attribute__((target("sha,sse4.1")))
#define EACH _Pragma("GCC unroll 4") for (int l = 0; l < n; l++)
SHA static inline __attribute__((always_inline)) void lanes(state *h, const uint8_t **from, size_t blocks, const int n) {
  const __m128i swap = _mm_set_epi64x(0x0c0d0e0f08090a0b, 0x0405060700010203);
  __m128i a[LANES], b[LANES], a0[LANES], b0[LANES], w[LANES][4];
  const uint8_t *p[LANES];
  EACH {
    a[l] = _mm_set_epi32(h[l][0], h[l][1], h[l][4], h[l][5]);
    b[l] = _mm_set_epi32(h[l][2], h[l][3], h[l][6], h[l][7]);
    p[l] = from[l];
  }
  while (blocks--) {
    EACH { a0[l] = a[l]; b0[l] = b[l]; }
    _Pragma("GCC unroll 16") for (int i = 0; i < 16; i++) EACH {
      __m128i *x = w[l];
      if (i < 4) x[i] = _mm_shuffle_epi8(_mm_loadu_si128((const __m128i *)p[l] + i), swap);
      else x[i & 3] = _mm_sha256msg2_epu32(_mm_add_epi32(_mm_sha256msg1_epu32(x[i & 3], x[(i + 1) & 3]),
                                             _mm_alignr_epi8(x[(i + 3) & 3], x[(i + 2) & 3], 4)), x[(i + 3) & 3]);
      __m128i k = _mm_add_epi32(x[i & 3], _mm_load_si128((const __m128i *)K + i));
      b[l] = _mm_sha256rnds2_epu32(b[l], a[l], k);
      a[l] = _mm_sha256rnds2_epu32(a[l], b[l], _mm_shuffle_epi32(k, 0x0e));
    }
    EACH { a[l] = _mm_add_epi32(a[l], a0[l]); b[l] = _mm_add_epi32(b[l], b0[l]); p[l] += 64; }
  }
  EACH {
    uint32_t x[4], y[4];
    _mm_storeu_si128((__m128i *)x, a[l]);
    _mm_storeu_si128((__m128i *)y, b[l]);
    uint32_t s[8] = { x[3], x[2], y[3], y[2], x[1], x[0], y[1], y[0] };
    memcpy(h[l], s, sizeof s);
  }
}
SHA static void three(state *h, const uint8_t **p, size_t blocks) { lanes(h, p, blocks, 3); }
SHA static void one(state *h, const uint8_t **p, size_t blocks) { lanes(h, p, blocks, 1); }

static int fast;
static void blocks(state *h, const uint8_t **p, size_t count, int n) {
  if (fast && n == LANES) three(h, p, count);
  else for (int l = 0; l < n; l++) fast ? one(h + l, p + l, count) : plain(h[l], p[l], count);
}

// Hashes `n` pieces of the same length. They need the same number of blocks, so
// they can go side by side.
static void hash(state *h, const uint8_t **p, size_t length, int n) {
  uint8_t end[LANES][128] = { 0 };
  const uint8_t *e[LANES];
  size_t rest = length % 64, tail = rest < 56 ? 1 : 2;
  for (int l = 0; l < n; l++) {
    memcpy(h[l], H, sizeof H);
    memcpy(end[l], p[l] + length - rest, rest);
    end[l][rest] = 0x80;
    for (int i = 0; i < 8; i++) end[l][tail * 64 - 1 - i] = (uint64_t)length * 8 >> (i * 8);
    e[l] = end[l];
  }
  blocks(h, p, length / 64, n);
  blocks(h, e, tail, n);
}

static int from, buffered;
static uint8_t *copy;
static state *want;
static size_t size, next, bad;

static int fetch(size_t at, size_t length) {
  // O_DIRECT, which skips the page cache and a copy, takes only whole blocks, also
  // at the end of the file.
  size_t whole = (length + 4095) & ~(size_t)4095, done = 0;
  while (done < length) {
    ssize_t n = pread(from, copy + at + done, whole - done, at + done);
    if (n < 0 && errno == EINTR) continue;
    if (n <= 0) return 0;
    done += n;
    // The rest of a short read may not start where the disk can.
    if (done < length && done % 4096 && !buffered) return 0;
  }
  return 1;
}

static void *work(void *unused) {
  size_t at;
  while (!__atomic_load_n(&bad, __ATOMIC_RELAXED) && (at = __atomic_fetch_add(&next, LANES * PIECE, __ATOMIC_RELAXED)) < size) {
    size_t length = size - at < LANES * PIECE ? size - at : LANES * PIECE;
    int ok = fetch(at, length);
    for (size_t i = 0; ok && i < length;) {
      state h[LANES];
      const uint8_t *p[LANES];
      size_t each = length - i < PIECE ? length - i : PIECE;
      int n = length - i >= LANES * PIECE ? LANES : 1;
      for (int l = 0; l < n; l++) p[l] = copy + at + i + l * (size_t)PIECE;
      hash(h, p, each, n);
      ok = !memcmp(h, want + (at + i) / PIECE, n * sizeof *h);
      i += n * each;
    }
    if (!ok) __atomic_store_n(&bad, 1, __ATOMIC_RELAXED);
  }
  return unused;
}

static int load(const char *file, const char *to, const char *top) {
  size_t count = (size + PIECE - 1) / PIECE;
  want = malloc(count * sizeof *want);
  if (!size || !want) return 0;

  struct stat st;
  from = open(file, O_RDONLY | O_CLOEXEC | O_DIRECT);
  if (from < 0) { buffered = 1; from = open(file, O_RDONLY | O_CLOEXEC); }
  if (from < 0 || fstat(from, &st) || (size_t)st.st_size != size + count * sizeof *want) return 0;

  // The list first: until it is known to be right, comparing anything with it would
  // prove nothing. Read without O_DIRECT, because it does not start on a block.
  int plainly = open(file, O_RDONLY | O_CLOEXEC);
  for (size_t done = 0; done < count * sizeof *want;) {
    ssize_t n = pread(plainly, (char *)want + done, count * sizeof *want - done, size + done);
    if (n < 0 && errno == EINTR) continue;
    if (n <= 0) return 0;
    done += n;
  }
  state h;
  const uint8_t *list = (const uint8_t *)want;
  hash(&h, &list, count * sizeof *want, 1);
  char hex[65];
  for (int i = 0; i < 8; i++) sprintf(hex + i * 8, "%08x", h[i]);
  if (strcmp(hex, top)) return 0;
  for (size_t i = 0; i < count; i++) for (int j = 0; j < 8; j++) want[i][j] = __builtin_bswap32(want[i][j]);

  int out = open(to, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0400);
  size_t room = (size + 4095) & ~(size_t)4095;
  if (out < 0 || ftruncate(out, size)) return 0;
  copy = mmap(NULL, room, PROT_READ | PROT_WRITE, MAP_SHARED, out, 0);
  if (copy == MAP_FAILED) return 0;

  cpu_set_t cpus;
  int threads = sched_getaffinity(0, sizeof cpus, &cpus) ? 1 : CPU_COUNT(&cpus);
  if (threads > MAX_THREADS) threads = MAX_THREADS;
  pthread_t t[MAX_THREADS];
  int started = 0;
  while (started < threads - 1 && !pthread_create(&t[started], NULL, work, NULL)) started++;
  work(NULL);
  while (started) pthread_join(t[--started], NULL);
  return !bad;
}

int main(int argc, char **argv) {
  // `-p` forces the plain code. The build tests it that way (nix/image/start.nix),
  // because the computers that build the menu never need it.
  int p = argc == 6 && !strcmp(argv[1], "-p");
  if (argc != 5 + p) return 2;
  unsigned a, b, c, d;
  fast = !p && __get_cpuid(1, &a, &b, &c, &d) && c & bit_SSE4_1 && c & bit_SSSE3 && __get_cpuid_count(7, 0, &a, &b, &c, &d) && b & bit_SHA;
  size = strtoull(argv[3 + p], NULL, 10);
  if (load(argv[1 + p], argv[2 + p], argv[4 + p])) return 0;
  unlink(argv[2 + p]);
  return 1;
}
