/*
    Tests of raw files with a JPEG or HEIF through the Timor bridge.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/*
 * usage: pairs_test ENGINE_DIR WORK_DIR first|old|again [-v]
 *
 * pairs-test.sh runs the parts one after the other in the same folder, and changes the library
 * in between. The files are small TIFFs: what kind of file they are for the library is only
 * said by their names.
 */

#include "helpers.h"

#include <sys/stat.h>
#include <unistd.h>

static char folder[1100];
static tt_import_step last_step;
static int shown_paired; // files that were told before they were paired

static bool pairs_with_raw(const char *path)
{
  return strstr(path, ".hif") || strstr(path, ".JPG") || strstr(path, ".jp");
}

static void on_importing(void *c, const tt_import_step *step)
{
  if(step->item && pairs_with_raw(step->item->path) && !step->item->paired) shown_paired++;
  last_step = *step;
}

static void on_unsaved(void *c, int32_t id)
{
  failures++;
  printf("  WRONG  the marks of %d were not stored\n", id);
}

/* the library's entry, or NULL; its texts go with the next call */
static const tt_item *entry(const char *name)
{
  static tt_item *items;
  static int32_t count;
  if(items) tt_items_free(items, count);
  items = tt_library(e, &count);
  for(int k = 0; k < count; k++)
    if(!strcmp(strrchr(items[k].path, '/') + 1, name) && !items[k].version) return &items[k];
  return NULL;
}

static int id_of(const char *name)
{
  const tt_item *item = entry(name);
  return item ? item->marks.id : 0;
}

/* 1 if it is a part of its raw file, 0 if it is a photo of its own, -1 if it is not there */
static int paired(const char *name)
{
  const tt_item *item = entry(name);
  return item ? item->paired : -1;
}

/* ----------------------------------------------------------------- pictures */

static void put(FILE *f, const uint32_t value, const int bytes)
{
  for(int k = 0; k < bytes; k++) fputc(value >> (8 * k) & 255, f);
}

static void field(FILE *f, const int tag, const int kind, const int count, const uint32_t value)
{
  put(f, tag, 2);
  put(f, kind, 2);
  put(f, count, 4);
  put(f, value, 4);
}

/* a small grey TIFF that was taken in this second of a day */
static void write_file(const char *name, const int second)
{
  enum { SIDE = 32, SHORT = 3, LONG = 4, TEXT = 2, TAGS = 10 };
  const int picture = 8, bits = picture + SIDE * SIDE * 3, date = bits + 8, start = date + 20;
  char path[1300], text[21];
  snprintf(path, sizeof(path), "%s/%s", folder, name);
  snprintf(text, sizeof(text), "2026:12:24 14:05:%02d", second);
  FILE *f = fopen(path, "wb");
  fputs("II", f);
  put(f, 42, 2);
  put(f, start, 4);
  for(int k = 0; k < SIDE * SIDE * 3; k++) fputc(128, f);
  for(int k = 0; k < 4; k++) put(f, 8, 2);
  fwrite(text, 1, 20, f);
  put(f, TAGS, 2);
  field(f, 256, SHORT, 1, SIDE);
  field(f, 257, SHORT, 1, SIDE);
  field(f, 258, SHORT, 3, bits);
  field(f, 259, SHORT, 1, 1); // not compressed
  field(f, 262, SHORT, 1, 2); // RGB
  field(f, 273, LONG, 1, picture);
  field(f, 277, SHORT, 1, 3);
  field(f, 278, SHORT, 1, SIDE);
  field(f, 279, LONG, 1, SIDE * SIDE * 3);
  field(f, 36867, TEXT, 20, date);
  put(f, 0, 4);
  fclose(f);
}

static void import(void)
{
  shown_paired = 0;
  tt_import(e, folder);
  tt_wait(e);
}

/* ------------------------------------------------------------------- parts */

static void first(void)
{
  int32_t changed;
  mkdir(folder, 0755);
  write_file("a.hif", 1), write_file("a.raf", 1);
  write_file("b.HIF", 2), write_file("b.RAF", 2);
  write_file("c.hif", 3);                         // alone
  write_file("d.hif", 4), write_file("d.raf", 9); // the same name by chance
  write_file("e.jpg", 5), write_file("e.raf", 5);
  write_file("f.1.heic", 6), write_file("f.1.dng", 6), write_file("f.raf", 6);
  write_file("g.JPG", 7), write_file("g.hif", 7), write_file("g.png", 7), write_file("g.raf", 7);
  write_file("h.jpg", 8), write_file("h.hif", 8);
  write_file("i.jpeg", 8), write_file("i.tif", 8), write_file("i.nef", 8);

  printf("import\n");
  import();
  CHECK(last_step.total == 21 && last_step.done == 21 && !last_step.failed, "%d of %d files", last_step.done, last_step.total);
  CHECK(last_step.added == 14 && !last_step.skipped, "are %d photos", last_step.added);
  CHECK(shown_paired == 4, "none shows up before its raw file, also with a PNG between them: %d", shown_paired); // c, d and both h
  CHECK(paired("a.hif") == 1 && paired("b.HIF") == 1, "a HEIF belongs to its raw file");
  CHECK(paired("a.raf") == 0 && paired("b.RAF") == 0, "which is the photo");
  CHECK(paired("f.1.heic") == 1 && !paired("f.raf"), "a dot in the name");
  CHECK(!paired("c.hif"), "without a raw file it is a photo");
  CHECK(!paired("d.hif"), "and if it was taken at another time");
  CHECK(paired("e.jpg") == 1 && !paired("e.raf"), "a JPEG belongs to its raw file too");
  CHECK(paired("g.JPG") == 1 && paired("g.hif") == 1 && !paired("g.raf"), "and both, if there are both");
  CHECK(!paired("h.jpg") && !paired("h.hif"), "without a raw file they are two photos");
  CHECK(paired("i.jpeg") == 1 && !paired("i.tif") && !paired("i.nef"), "a TIFF is always a photo");
  import();
  CHECK(!last_step.added && last_step.skipped == 14, "once more: %d are there already", last_step.skipped);

  printf("a HEIF whose raw file comes later\n");
  int32_t id = id_of("c.hif");
  free(tt_mark(e, &id, 1, TT_STARS, 3, &changed));
  free(tt_mark(e, &id, 1, TT_LABEL, 2, &changed));
  free(tt_tag(e, &id, 1, "Sea", true, &changed));
  free(tt_mark(e, &id, 1, TT_REJECTED, 1, &changed));
  write_file("c.raf", 3);
  import();
  const tt_item *item = entry("c.raf");
  CHECK(last_step.added == 1 && paired("c.hif") == 1, "%d photo is new", last_step.added);
  item = entry("c.raf");
  CHECK(item && item->marks.stars == 3 && item->marks.label == 2 && !strcmp(item->marks.tags, "Sea"), "it gets the stars, the label and the tags");
  CHECK(item && !item->marks.rejected, "but it is not rejected");
  tt_wait(e);

  printf("out of the library, and back\n");
  int32_t both[] = { id_of("a.raf"), id_of("a.hif") };
  free(tt_remove(e, both, 2, &changed));
  CHECK(changed == 2 && paired("a.hif") == -1, "both");
  free(tt_undo(e, &changed));
  CHECK(changed == 2 && paired("a.hif") == 1, "one step brings them back");
  free(tt_redo(e, &changed));
  tt_wait(e);
  import();
  CHECK(last_step.added == 1 && paired("a.hif") == 1 && !paired("a.raf"), "an import too, as %d photo", last_step.added);
  free(tt_remove(e, both, 2, &changed));
  tt_wait(e);
  char path[1300];
  snprintf(path, sizeof(path), "%s/a.raf", folder);
  unlink(path);
  import();
  CHECK(last_step.added == 1 && !paired("a.hif"), "if the raw file is gone, the HEIF is a photo of its own");
  // for the next part: d and f have marks as they were made before there were pairs
  id = id_of("f.1.heic");
  free(tt_mark(e, &id, 1, TT_STARS, 1, &changed));
  id = id_of("e.jpg");
  free(tt_mark(e, &id, 1, TT_STARS, 4, &changed));
  id = id_of("b.RAF");
  free(tt_mark(e, &id, 1, TT_STARS, 5, &changed));
  id = id_of("b.HIF");
  free(tt_mark(e, &id, 1, TT_STARS, 2, &changed));
}

/* the script has taken the table away, as in a library from before, and has edited c.hif and g.JPG */
static void old(void)
{
  int32_t changed;
  printf("a library from before\n");
  CHECK(paired("f.1.heic") == 1 && entry("f.1.dng")->marks.stars == 1, "the star goes to the raw file");
  CHECK(paired("e.jpg") == 1 && entry("e.raf")->marks.stars == 4, "also from a JPEG");
  CHECK(paired("b.HIF") == 1 && entry("b.RAF")->marks.stars == 5, "unless that has its own");
  CHECK(!paired("c.hif"), "a HEIF with edits stays a photo");
  CHECK(!paired("g.JPG") && paired("g.hif") == 1, "and a JPEG too");
  CHECK(!paired("d.hif") && !paired("a.hif"), "and those that are alone");
  int32_t id = id_of("f.1.dng");
  free(tt_mark(e, &id, 1, TT_STARS, 0, &changed));
}

static void again(void)
{
  printf("after a restart\n");
  CHECK(paired("f.1.heic") == 1 && entry("f.1.dng")->marks.stars == 0, "a star that was taken away stays away");
  CHECK(paired("b.HIF") == 1 && !paired("c.hif"), "the pairs are the same");
}

int main(int argc, char **argv)
{
  if(argc < 4) return 2;
  setlinebuf(stdout);
  verbose = argc > 4 && !strcmp(argv[4], "-v");
  char config[1100], cache[1100], library[1100];
  snprintf(work, sizeof(work), "%s", argv[2]);
  snprintf(config, sizeof(config), "%s/config", work);
  snprintf(cache, sizeof(cache), "%s/cache", work);
  snprintf(library, sizeof(library), "%s/library.db", work);
  snprintf(folder, sizeof(folder), "%s/photos", work);
  mkdir(work, 0755);
  const tt_config settings = { .engine_dir = argv[1], .config_dir = config, .cache_dir = cache, .library = library };
  const tt_callbacks callbacks = { .started = on_started, .importing = on_importing, .unsaved = on_unsaved };
  e = tt_start(&settings, &callbacks, NULL);
  if(!e) return 2;
  tt_wait(e);
  if(!strcmp(argv[3], "first")) first();
  else if(!strcmp(argv[3], "old")) old();
  else if(!strcmp(argv[3], "again")) again();
  else { printf("unknown part %s\n", argv[3]); failures++; }
  tt_stop(e);
  printf("%d checks, %d wrong\n", checks, failures);
  return failures > 0;
}
