#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include "moonbit.h"

#if defined(__unix__) || defined(__APPLE__)
#include <sys/mman.h>
#include <unistd.h>
#define MOON_LINUX_HAS_MMAP 1
#else
#include <stdlib.h>
#define MOON_LINUX_HAS_MMAP 0
#endif

static size_t moon_linux_page_size(void) {
#if MOON_LINUX_HAS_MMAP
  long ps = sysconf(_SC_PAGESIZE);
  return (ps > 0) ? (size_t)ps : 4096;
#else
  return 4096;
#endif
}

static size_t align_up(size_t n, size_t align) {
  return (n + align - 1) & ~(align - 1);
}

/*
 * Allocates linear guest memory followed by an inaccessible PROT_NONE guard page.
 * Allows native wasm2c/JIT runtimes to rely on hardware MMU faults instead of
 * software bounds checks on every memory load/store.
 */
int64_t moon_linux_alloc_guarded_mem(int32_t size) {
  if (size <= 0) return 0;
  size_t ps = moon_linux_page_size();
  size_t usable = align_up((size_t)size, ps);
#if MOON_LINUX_HAS_MMAP
  size_t total = usable + ps; /* +1 guard page */
  void *ptr = mmap(NULL, total, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
  if (ptr == MAP_FAILED) return 0;
  if (mprotect((uint8_t *)ptr + usable, ps, PROT_NONE) != 0) {
    munmap(ptr, total);
    return 0;
  }
  return (int64_t)(uintptr_t)ptr;
#else
  void *ptr = calloc(1, usable);
  return (int64_t)(uintptr_t)ptr;
#endif
}

void moon_linux_free_guarded_mem(int64_t handle, int32_t size) {
  if (handle == 0 || size <= 0) return;
  size_t ps = moon_linux_page_size();
  size_t usable = align_up((size_t)size, ps);
#if MOON_LINUX_HAS_MMAP
  munmap((void *)(uintptr_t)handle, usable + ps);
#else
  free((void *)(uintptr_t)handle);
#endif
}

int32_t moon_linux_guarded_write(int64_t handle, int32_t cap, int32_t offset, moonbit_bytes_t data) {
  if (handle == 0 || offset < 0) return -1;
  int32_t len = Moonbit_array_length(data);
  if (len < 0 || offset > cap || len > cap - offset) return -1;
  memcpy((uint8_t *)(uintptr_t)handle + offset, (const uint8_t *)data, (size_t)len);
  return len;
}

moonbit_bytes_t moon_linux_guarded_read(int64_t handle, int32_t cap, int32_t offset, int32_t len) {
  if (handle == 0 || offset < 0 || len <= 0 || offset > cap || len > cap - offset) {
    return moonbit_make_bytes(0, 0);
  }
  moonbit_bytes_t out = moonbit_make_bytes(len, 0);
  memcpy((uint8_t *)out, (const uint8_t *)(uintptr_t)handle + offset, (size_t)len);
  return out;
}

/*
 * Zero-copy in-place CRC32 directly over guarded guest linear memory
 * (avoids copying guest buffers into MoonBit heap before hashing).
 */
extern uint32_t moon_linux_crc32_raw(uint32_t state, const uint8_t *p, int32_t len);

uint32_t moon_linux_guarded_crc32(int64_t handle, int32_t cap, int32_t offset, int32_t len) {
  if (handle == 0 || offset < 0 || len < 0 || offset > cap || len > cap - offset) return 0;
  return moon_linux_crc32_raw(0xffffffffu, (const uint8_t *)(uintptr_t)handle + offset, len) ^ 0xffffffffu;
}
