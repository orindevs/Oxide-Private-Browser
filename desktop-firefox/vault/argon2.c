/* Oxide Argon2id (RFC 9106) + Blake2b (RFC 7693), own implementation
 * for Bitwarden/Vaultwarden master-key derivation. Compiled to
 * WebAssembly (see argon2.js for the build command and loader);
 * no libc, no allocation beyond the caller-provided memory arena.
 * Validated against libargon2 reference vectors in
 * tests/argon2-wasm.test.js. */
typedef unsigned char u8;
typedef unsigned int u32;
typedef unsigned long long u64;

static void mem_set(void *d, int v, unsigned long n) {
  u8 *p = (u8 *)d;
  while (n--) *p++ = (u8)v;
}
static void mem_copy(void *d, const void *s, unsigned long n) {
  u8 *dp = (u8 *)d; const u8 *sp = (const u8 *)s;
  while (n--) *dp++ = *sp++;
}
static u32 load32(const u8 *p) {
  return (u32)p[0] | ((u32)p[1] << 8) | ((u32)p[2] << 16) |
    ((u32)p[3] << 24);
}
static u64 load64(const u8 *p) {
  return (u64)load32(p) | ((u64)load32(p + 4) << 32);
}
static void store32(u8 *p, u32 v) {
  p[0] = v; p[1] = v >> 8; p[2] = v >> 16; p[3] = v >> 24;
}
static void store64(u8 *p, u64 v) {
  store32(p, (u32)v); store32(p + 4, (u32)(v >> 32));
}
static u64 rotr64(u64 x, int n) { return (x >> n) | (x << (64 - n)); }

/* ---- Blake2b ---- */
static const u64 B2_IV[8] = {
  0x6a09e667f3bcc908ULL, 0xbb67ae8584caa73bULL,
  0x3c6ef372fe94f82bULL, 0xa54ff53a5f1d36f1ULL,
  0x510e527fade682d1ULL, 0x9b05688c2b3e6c1fULL,
  0x1f83d9abfb41bd6bULL, 0x5be0cd19137e2179ULL };
static const u8 B2_SIGMA[12][16] = {
  {0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15},
  {14,10,4,8,9,15,13,6,1,12,0,2,11,7,5,3},
  {11,8,12,0,5,2,15,13,10,14,3,6,7,1,9,4},
  {7,9,3,1,13,12,11,14,2,6,5,10,4,0,15,8},
  {9,0,5,7,2,4,10,15,14,1,11,12,6,8,3,13},
  {2,12,6,10,0,11,8,3,4,13,7,5,15,14,1,9},
  {12,5,1,15,14,13,4,10,0,7,6,3,9,2,8,11},
  {13,11,7,14,12,1,3,9,5,0,15,4,8,6,2,10},
  {6,15,14,9,11,3,0,8,12,2,13,7,1,4,10,5},
  {10,2,8,4,7,6,1,5,15,11,9,14,3,12,13,0},
  {0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15},
  {14,10,4,8,9,15,13,6,1,12,0,2,11,7,5,3} };

typedef struct { u64 h[8]; u64 t; u8 buf[128]; unsigned long buflen; }
  blake2b_ctx;
static void b2_compress(blake2b_ctx *c, const u8 *block, int last) {
  u64 m[16], v[16];
  int i, r;
  for (i = 0; i < 16; i++) m[i] = load64(block + i * 8);
  for (i = 0; i < 8; i++) { v[i] = c->h[i]; v[i + 8] = B2_IV[i]; }
  v[12] ^= c->t;
  if (last) v[14] = ~v[14];
  for (r = 0; r < 12; r++) {
    const u8 *s = B2_SIGMA[r];
#define G(a,b,cc,d,x,y) do { \
    v[a] = v[a] + v[b] + (x); v[d] = rotr64(v[d] ^ v[a], 32); \
    v[cc] = v[cc] + v[d];     v[b] = rotr64(v[b] ^ v[cc], 24); \
    v[a] = v[a] + v[b] + (y); v[d] = rotr64(v[d] ^ v[a], 16); \
    v[cc] = v[cc] + v[d];     v[b] = rotr64(v[b] ^ v[cc], 63); } while (0)
    G(0,4,8,12,m[s[0]],m[s[1]]);   G(1,5,9,13,m[s[2]],m[s[3]]);
    G(2,6,10,14,m[s[4]],m[s[5]]);  G(3,7,11,15,m[s[6]],m[s[7]]);
    G(0,5,10,15,m[s[8]],m[s[9]]);  G(1,6,11,12,m[s[10]],m[s[11]]);
    G(2,7,8,13,m[s[12]],m[s[13]]); G(3,4,9,14,m[s[14]],m[s[15]]);
#undef G
  }
  for (i = 0; i < 8; i++) c->h[i] ^= v[i] ^ v[i + 8];
}
static void b2_init(blake2b_ctx *c, unsigned long outlen) {
  int i;
  for (i = 0; i < 8; i++) c->h[i] = B2_IV[i];
  c->h[0] ^= 0x01010000ULL ^ (u64)outlen;
  c->t = 0; c->buflen = 0;
}
static void b2_update(blake2b_ctx *c, const u8 *in, unsigned long len) {
  while (len > 0) {
    unsigned long left = c->buflen, fill = 128 - left;
    if (len > fill) {
      mem_copy(c->buf + left, in, fill);
      c->buflen = 0; c->t += 128;
      b2_compress(c, c->buf, 0);
      in += fill; len -= fill;
    } else {
      mem_copy(c->buf + left, in, len);
      c->buflen = left + len;
      return;
    }
  }
}
static void b2_final(blake2b_ctx *c, u8 *out, unsigned long outlen) {
  u8 full[64];
  int i;
  c->t += c->buflen;
  mem_set(c->buf + c->buflen, 0, 128 - c->buflen);
  b2_compress(c, c->buf, 1);
  for (i = 0; i < 8; i++) store64(full + i * 8, c->h[i]);
  mem_copy(out, full, outlen);
}
static void blake2b(u8 *out, unsigned long outlen,
                    const u8 *in, unsigned long inlen) {
  blake2b_ctx c;
  b2_init(&c, outlen); b2_update(&c, in, inlen); b2_final(&c, out, outlen);
}
/* H' variable-length hash (RFC 9106 3.2.2) */
static void blake2b_long(u8 *out, unsigned long outlen,
                         const u8 *in, unsigned long inlen) {
  u8 le[4], v[64];
  blake2b_ctx c;
  store32(le, (u32)outlen);
  if (outlen <= 64) {
    b2_init(&c, outlen); b2_update(&c, le, 4);
    b2_update(&c, in, inlen); b2_final(&c, out, outlen);
    return;
  }
  b2_init(&c, 64); b2_update(&c, le, 4);
  b2_update(&c, in, inlen); b2_final(&c, v, 64);
  mem_copy(out, v, 32);
  unsigned long pos = 32;
  while (outlen - pos > 64) {
    blake2b(v, 64, v, 64);
    mem_copy(out + pos, v, 32);
    pos += 32;
  }
  blake2b(out + pos, outlen - pos, v, 64);
}

/* ---- Argon2id compression G ---- */
static u64 blamka(u64 x, u64 y) {
  return x + y + 2ULL * (u64)(u32)x * (u64)(u32)y;
}
#define GB(v,a,b,cc,d) do { \
    v[a] = blamka(v[a], v[b]); v[d] = rotr64(v[d] ^ v[a], 32); \
    v[cc] = blamka(v[cc], v[d]); v[b] = rotr64(v[b] ^ v[cc], 24); \
    v[a] = blamka(v[a], v[b]); v[d] = rotr64(v[d] ^ v[a], 16); \
    v[cc] = blamka(v[cc], v[d]); v[b] = rotr64(v[b] ^ v[cc], 63); } while (0)
static void round_p(u64 v[16]) {
  GB(v,0,4,8,12); GB(v,1,5,9,13); GB(v,2,6,10,14); GB(v,3,7,11,15);
  GB(v,0,5,10,15); GB(v,1,6,11,12); GB(v,2,7,8,13); GB(v,3,4,9,14);
}
typedef struct { u64 w[128]; } block;
static void compress(const block *x, const block *y, block *out,
                     int xor_old) {
  block r, z;
  int i, row, col;
  for (i = 0; i < 128; i++) r.w[i] = x->w[i] ^ y->w[i];
  z = r;
  for (row = 0; row < 8; row++) round_p(&z.w[row * 16]);
  for (col = 0; col < 8; col++) {
    u64 v[16];
    for (i = 0; i < 8; i++) {
      v[2 * i] = z.w[i * 16 + col * 2];
      v[2 * i + 1] = z.w[i * 16 + col * 2 + 1];
    }
    round_p(v);
    for (i = 0; i < 8; i++) {
      z.w[i * 16 + col * 2] = v[2 * i];
      z.w[i * 16 + col * 2 + 1] = v[2 * i + 1];
    }
  }
  for (i = 0; i < 128; i++)
    out->w[i] = z.w[i] ^ r.w[i] ^ (xor_old ? out->w[i] : 0);
}

/* Arena layout (caller grows wasm memory and passes base):
 *   [password][salt][out][blocks...]  — JS side owns offsets.
 * Returns 0 on success, negative on bad parameters. */
__attribute__((used))
int argon2id(const u8 *pwd, u32 pwdlen, const u8 *salt, u32 saltlen,
             u32 t_cost, u32 m_kib, u32 lanes, u8 *out, u32 outlen,
             block *mem, u32 mem_blocks) {
  if (!pwd || !salt || !out || !mem) return -1;
  if (t_cost < 1 || lanes < 1 || lanes > 64 || outlen < 4) return -2;
  u32 seg_len = m_kib / (lanes * 4);
  if (seg_len < 2) return -3;
  u32 lane_len = seg_len * 4;
  if (mem_blocks < lane_len * lanes) return -4;

  u8 h0[64];
  {
    blake2b_ctx c; u8 le[4];
    b2_init(&c, 64);
#define UPD32(v) do { store32(le, (v)); b2_update(&c, le, 4); } while (0)
    UPD32(lanes); UPD32(outlen); UPD32(m_kib); UPD32(t_cost);
    UPD32(0x13); UPD32(2);
    UPD32(pwdlen); b2_update(&c, pwd, pwdlen);
    UPD32(saltlen); b2_update(&c, salt, saltlen);
    UPD32(0); UPD32(0);
#undef UPD32
    b2_final(&c, h0, 64);
  }
  u32 lane, i;
  for (lane = 0; lane < lanes; lane++) {
    for (i = 0; i < 2; i++) {
      u8 input[72];
      mem_copy(input, h0, 64);
      store32(input + 64, i); store32(input + 68, lane);
      blake2b_long((u8 *)&mem[lane * lane_len + i], 1024, input, 72);
    }
  }
  static const block zero_block;
  block addr, input_blk, tmp;
  u32 pass, slice;
  for (pass = 0; pass < t_cost; pass++) {
    for (slice = 0; slice < 4; slice++) {
      for (lane = 0; lane < lanes; lane++) {
        int data_independent = (pass == 0 && slice < 2);
        if (data_independent) {
          mem_set(&input_blk, 0, sizeof(input_blk));
          input_blk.w[0] = pass; input_blk.w[1] = lane;
          input_blk.w[2] = slice;
          input_blk.w[3] = (u64)lane_len * lanes;
          input_blk.w[4] = t_cost; input_blk.w[5] = 2;
        }
        u32 start = 0;
        if (pass == 0 && slice == 0) {
          start = 2;
          if (data_independent) {
            input_blk.w[6]++;
            compress(&zero_block, &input_blk, &tmp, 0);
            compress(&zero_block, &tmp, &addr, 0);
          }
        }
        u32 curr = lane * lane_len + slice * seg_len + start;
        for (i = start; i < seg_len; i++, curr++) {
          u32 prev = (curr % lane_len == 0) ? curr + lane_len - 1
                                            : curr - 1;
          u64 pseudo;
          if (data_independent) {
            if (i % 128 == 0) {
              input_blk.w[6]++;
              compress(&zero_block, &input_blk, &tmp, 0);
              compress(&zero_block, &tmp, &addr, 0);
            }
            pseudo = addr.w[i % 128];
          } else {
            pseudo = mem[prev].w[0];
          }
          u32 ref_lane = (pass == 0 && slice == 0)
            ? lane : (u32)(pseudo >> 32) % lanes;
          int same = (ref_lane == lane);
          long ref_area;
          if (pass == 0) {
            ref_area = (slice == 0)
              ? (long)i - 1
              : (long)(slice * seg_len) +
                  (same ? (long)i - 1 : (i == 0 ? -1 : 0));
          } else {
            ref_area = (long)(lane_len - seg_len) +
              (same ? (long)i - 1 : (i == 0 ? -1 : 0));
          }
          u64 rel = (u32)pseudo;
          rel = (rel * rel) >> 32;
          long rel_pos = ref_area - 1 -
            (long)(((u64)ref_area * rel) >> 32);
          u32 start_pos = 0;
          if (pass != 0)
            start_pos = (slice == 3) ? 0 : (slice + 1) * seg_len;
          u32 abs_pos = (u32)((start_pos + rel_pos) % (long)lane_len);
          compress(&mem[prev], &mem[ref_lane * lane_len + abs_pos],
                   &mem[curr], pass != 0);
        }
      }
    }
  }
  block final = mem[lane_len - 1];
  for (lane = 1; lane < lanes; lane++)
    for (i = 0; i < 128; i++)
      final.w[i] ^= mem[lane * lane_len + lane_len - 1].w[i];
  blake2b_long(out, outlen, (const u8 *)&final, 1024);
  /* Wipe arena + locals holding key material. */
  mem_set(mem, 0, (unsigned long)lane_len * lanes * sizeof(block));
  mem_set(h0, 0, sizeof(h0));
  mem_set(&final, 0, sizeof(final));
  return 0;
}
