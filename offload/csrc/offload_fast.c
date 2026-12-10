#include <stdint.h>
#include <stddef.h>
#include "moonbit.h"

#if defined(__aarch64__) && defined(__ARM_FEATURE_CRC32)
#include <arm_acle.h>
#endif

#if defined(_MSC_VER)
#define MOON_LINUX_THREAD_LOCAL __declspec(thread)
#else
#define MOON_LINUX_THREAD_LOCAL _Thread_local
#endif
static MOON_LINUX_THREAD_LOCAL uint32_t crc32_tables[4][256];
static MOON_LINUX_THREAD_LOCAL int crc32_tables_ready = 0;

static void init_crc32_tables(void) {
  if (crc32_tables_ready) return;
  for (uint32_t i = 0; i < 256; i++) {
    uint32_t c = i;
    for (int j = 0; j < 8; j++) {
      c = (c & 1U) ? (0xedb88320U ^ (c >> 1)) : (c >> 1);
    }
    crc32_tables[0][i] = c;
  }
  for (uint32_t i = 0; i < 256; i++) {
    uint32_t c = crc32_tables[0][i];
    for (int t = 1; t < 4; t++) {
      c = crc32_tables[0][c & 0xffU] ^ (c >> 8);
      crc32_tables[t][i] = c;
    }
  }
  crc32_tables_ready = 1;
}

uint32_t moon_linux_crc32_raw(uint32_t state, const uint8_t *p, int32_t len) {
  uint32_t crc = state;

#if defined(__aarch64__) && defined(__ARM_FEATURE_CRC32)
  while (len >= 8) {
    uint64_t v;
    __builtin_memcpy(&v, p, 8);
    crc = __crc32d(crc, v);
    p += 8;
    len -= 8;
  }
  while (len > 0) {
    crc = __crc32b(crc, *p++);
    len--;
  }
  return crc;
#else
  init_crc32_tables();
  while (len >= 4) {
    uint32_t v = (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
    crc ^= v;
    crc = crc32_tables[3][crc & 0xffU] ^
          crc32_tables[2][(crc >> 8) & 0xffU] ^
          crc32_tables[1][(crc >> 16) & 0xffU] ^
          crc32_tables[0][(crc >> 24) & 0xffU];
    p += 4;
    len -= 4;
  }
  while (len > 0) {
    crc = crc32_tables[0][(crc ^ *p++) & 0xffU] ^ (crc >> 8);
    len--;
  }
  return crc;
#endif
}

uint32_t moon_linux_crc32_update_native(uint32_t state, moonbit_bytes_t data) {
  return moon_linux_crc32_raw(state, (const uint8_t *)data, Moonbit_array_length(data));
}
