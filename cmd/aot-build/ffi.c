#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#ifdef _WIN32
#include <direct.h>
#define ML_MKDIR(p) _mkdir(p)
#else
#include <sys/stat.h>
#define ML_MKDIR(p) mkdir((p), 0755)
#endif
#include "moonbit.h"

static void ensure_parent_dirs(const char *path) {
  size_t len = strlen(path);
  char *tmp = (char *)malloc(len + 1);
  if (!tmp) return;
  memcpy(tmp, path, len + 1);
  for (char *p = tmp + 1; *p; p++) {
    if (*p == '/' || *p == '\\') {
      char saved = *p;
      *p = '\0';
      ML_MKDIR(tmp);
      *p = saved;
    }
  }
  free(tmp);
}

moonbit_bytes_t ml_aot_read_file(moonbit_bytes_t path_bytes) {
  int32_t plen = Moonbit_array_length(path_bytes);
  char *path = (char *)malloc((size_t)plen + 1);
  if (!path) return moonbit_make_bytes(0, 0);
  memcpy(path, path_bytes, (size_t)plen);
  path[plen] = '\0';

  FILE *f = fopen(path, "rb");
  free(path);
  if (!f) return moonbit_make_bytes(0, 0);

  fseek(f, 0, SEEK_END);
  long sz = ftell(f);
  fseek(f, 0, SEEK_SET);
  if (sz < 0) {
    fclose(f);
    return moonbit_make_bytes(0, 0);
  }
  moonbit_bytes_t buf = moonbit_make_bytes((int32_t)sz, 0);
  if (sz > 0) {
    size_t n = fread(buf, 1, (size_t)sz, f);
    (void)n;
  }
  fclose(f);
  return buf;
}

int32_t ml_aot_write_file(moonbit_bytes_t path_bytes, moonbit_bytes_t data_bytes) {
  int32_t plen = Moonbit_array_length(path_bytes);
  char *path = (char *)malloc((size_t)plen + 1);
  if (!path) return -1;
  memcpy(path, path_bytes, (size_t)plen);
  path[plen] = '\0';

  ensure_parent_dirs(path);
  FILE *f = fopen(path, "wb");
  free(path);
  if (!f) return -1;

  int32_t dlen = Moonbit_array_length(data_bytes);
  if (dlen > 0) {
    size_t written = fwrite(data_bytes, 1, (size_t)dlen, f);
    if ((int32_t)written != dlen) {
      fclose(f);
      return -2;
    }
  }
  fclose(f);
  return 0;
}
