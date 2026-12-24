/*
    Tests of what a copy from a memory card needs from the Timor bridge.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/*
 * usage: card_test ENGINE_DIR WORK_DIR PHOTO... [-v]
 *
 * WORK_DIR is a new folder. The photos are only read; links to them are added to a library
 * that is in WORK_DIR too.
 */

#include "helpers.h"

#include <sys/stat.h>
#include <unistd.h>

#define IMPORTED 1798034709

static char folder[1100];

/* what tt_add() has said */
static struct
{
  const char *path, *original;
  int count;
  int32_t id;
  const char *problem;
  char first[256], camera[256], maker[256], lens[256];
  int64_t taken, imported;
  int32_t stars;
  bool raw;
} added;

static void add_now(void *context)
{
  int32_t count;
  tt_item *items = tt_add(e, added.path, added.original, IMPORTED, &count, &added.problem);
  added.count = items ? count : 0;
  if(!items) return;
  added.id = items->marks.id;
  added.stars = items->marks.stars;
  added.taken = items->taken;
  added.imported = items->imported;
  added.raw = items->raw;
  snprintf(added.first, sizeof(added.first), "%s", items->original);
  snprintf(added.camera, sizeof(added.camera), "%s", items->camera);
  snprintf(added.maker, sizeof(added.maker), "%s", items->maker);
  snprintf(added.lens, sizeof(added.lens), "%s", items->lens);
  tt_items_free(items, count);
}

static void add(const char *path, const char *original)
{
  added.path = path;
  added.original = original;
  tt_between(e, add_now, NULL);
  tt_wait(e);
}

int main(int argc, char **argv)
{
  if(argc < 4) return 2;
  setlinebuf(stdout);
  if(!strcmp(argv[argc - 1], "-v")) verbose = true, argc--;
  char config[1200], cache[1200], library[1200], path[1300], real[4096];
  snprintf(work, sizeof(work), "%s", argv[2]);
  mkdir(work, 0755);
  if(!realpath(work, real)) return 2;
  snprintf(config, sizeof(config), "%s/config", work);
  snprintf(cache, sizeof(cache), "%s/cache", work);
  snprintf(library, sizeof(library), "%s/library.db", work);
  snprintf(folder, sizeof(folder), "%.1000s/photos", real);
  mkdir(folder, 0755);
  const tt_config settings = { .engine_dir = argv[1], .config_dir = config, .cache_dir = cache, .library = library };
  const tt_callbacks callbacks = { .started = on_started };
  e = tt_start(&settings, &callbacks, NULL);
  if(!e) return 2;
  tt_wait(e);

  for(int k = 3; k < argc; k++)
  {
    if(!realpath(argv[k], real)) return 2;
    const char *ending = strrchr(real, '.');
    snprintf(path, sizeof(path), "%s/Harbor_%d%s", folder, k - 2, ending);
    symlink(real, path);
    const double start = now_ms();
    tt_item *seen = tt_look(real);
    const double took = now_ms() - start;
    CHECK(seen != NULL, "photo %d can be looked at", k - 2);
    if(!seen) continue;
    add(path, "IMG_0001.RAW");
    CHECK(added.count == 1 && !added.problem, "  and added");
    CHECK(seen->raw == added.raw && seen->taken == added.taken && seen->taken, "  was taken at the same time: %lld, %lld",
          (long long)seen->taken, (long long)added.taken);
    CHECK(!strcmp(seen->camera, added.camera) && !strcmp(seen->maker, added.maker) && seen->camera[0],
          "  with the same camera: %s, %s", seen->camera, added.camera);
    CHECK(!strcmp(seen->lens, added.lens), "  and lens: %s, %s", seen->lens, added.lens);
    CHECK(added.imported == IMPORTED && !strcmp(added.first, "IMG_0001.RAW") && !added.stars, "  knows its import and first name");
    if(verbose) printf("%.1f ms\n", took);
    tt_items_free(seen, 1);
  }

  printf("once more\n");
  add(path, "IMG_0002.RAW");
  CHECK(!added.count && !added.problem, "a photo that is there is not added again");
  int32_t count, changed;
  free(tt_remove(e, &added.id, 1, &changed));
  tt_wait(e);
  add(path, "IMG_0002.RAW");
  CHECK(changed == 1 && added.count == 1 && !strcmp(added.first, "IMG_0001.RAW"), "but after it was removed; it keeps its first name");

  printf("files with problems\n");
  snprintf(path, sizeof(path), "%s/broken.cr2", folder);
  FILE *f = fopen(path, "wb");
  for(int k = 0; k < 70000; k++) fputc(k * 7919 >> 5, f);
  fclose(f);
  add(path, "broken.cr2");
  CHECK(!added.count && added.problem, "a damaged file is not added: %s", added.problem);
  tt_item *item = tt_look(path);
  CHECK(item && item->raw && item->taken && !item->camera[0] && !item->lens[0], "  and tells only its own date");
  if(item) tt_items_free(item, 1);
  snprintf(path, sizeof(path), "%s/none.cr2", folder);
  add(path, "none.cr2");
  CHECK(!added.count && added.problem && !tt_look(path), "a missing one: %s", added.problem);
  tt_item *items = tt_library(e, &count);
  CHECK(count == argc - 3, "%d photos are in the library", count);
  tt_items_free(items, count);

  tt_stop(e);
  printf("%d checks, %d wrong\n", checks, failures);
  return failures > 0;
}
