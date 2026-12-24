/*
    Tests of stacks and places through the Timor bridge.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/*
 * usage: stacks_test ENGINE_DIR WORK_DIR first|again|places [-v]
 *
 * WORK_DIR is a new folder for the first run, which makes a few small pictures there. The
 * second run starts with the library as the first one has left it. places needs a folder of
 * its own, and the names from place-data.sh in ENGINE_DIR.
 */

#include "helpers.h"

#include <sys/stat.h>

#define PICTURES 4

static char folder[1100];
static int told, told_ids[32];

static void on_importing(void *c, const tt_import_step *step)
{
  if(step->item && told < 32) told_ids[told++] = step->item->marks.id;
}

static void on_unsaved(void *c, int32_t id)
{
  failures++;
  printf("  WRONG  the marks of %d were not stored\n", id);
}

static int made_id;
static void made(void *c, const tt_item *items, const int32_t count)
{
  made_id = count == 1 ? items[0].marks.id : 0;
}

/* the library's entry; its texts go with the next call */
static const tt_item *entry(const int32_t id)
{
  static tt_item *items;
  static int32_t count;
  if(items) tt_items_free(items, count);
  items = tt_library(e, &count);
  for(int k = 0; k < count; k++)
    if(items[k].marks.id == id) return &items[k];
  return NULL;
}

static int stack_of(const int32_t id)
{
  const tt_item *item = entry(id);
  return item ? item->marks.stack : -1;
}

static int stack(const int32_t *ids, const int32_t *stacks, const int count)
{
  int32_t changed;
  free(tt_stack(e, ids, stacks, count, &changed));
  return changed;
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

static void degrees(FILE *f, const double value)
{
  const double all = fabs(value), minutes = (all - floor(all)) * 60;
  put(f, floor(all), 4);
  put(f, 1, 4);
  put(f, floor(minutes), 4);
  put(f, 1, 4);
  put(f, lround((minutes - floor(minutes)) * 60 * 1000), 4);
  put(f, 1000, 4);
}

/* a small grey TIFF that says where it was taken, unless latitude is NAN */
static void write_tiff(const char *path, const double latitude, const double longitude)
{
  enum { SIDE = 32, SHORT = 3, LONG = 4, TEXT = 2, RATIONAL = 5 };
  const bool known = !isnan(latitude);
  const int tags = known ? 10 : 9, picture = 8, bits = picture + SIDE * SIDE * 3, start = bits + 8;
  const int gps = start + 2 + tags * 12 + 4, numbers = gps + 2 + 4 * 12 + 4;
  FILE *f = fopen(path, "wb");
  fputs("II", f);
  put(f, 42, 2);
  put(f, start, 4);
  for(int k = 0; k < SIDE * SIDE * 3; k++) fputc(128, f);
  for(int k = 0; k < 4; k++) put(f, 8, 2);
  put(f, tags, 2);
  field(f, 256, SHORT, 1, SIDE);
  field(f, 257, SHORT, 1, SIDE);
  field(f, 258, SHORT, 3, bits);
  field(f, 259, SHORT, 1, 1); // not compressed
  field(f, 262, SHORT, 1, 2); // RGB
  field(f, 273, LONG, 1, picture);
  field(f, 277, SHORT, 1, 3);
  field(f, 278, SHORT, 1, SIDE);
  field(f, 279, LONG, 1, SIDE * SIDE * 3);
  if(known) field(f, 34853, LONG, 1, gps);
  put(f, 0, 4);
  if(known)
  {
    put(f, 4, 2);
    field(f, 1, TEXT, 2, latitude < 0 ? 'S' : 'N');
    field(f, 2, RATIONAL, 3, numbers);
    field(f, 3, TEXT, 2, longitude < 0 ? 'W' : 'E');
    field(f, 4, RATIONAL, 3, numbers + 24);
    put(f, 0, 4);
    degrees(f, latitude);
    degrees(f, longitude);
  }
  fclose(f);
}

static void import(void)
{
  told = 0;
  tt_import(e, folder);
  tt_wait(e);
}

/* ------------------------------------------------------------------- parts */

static void first(void)
{
  int32_t changed;
  mkdir(folder, 0755);
  for(int k = 0; k < PICTURES; k++)
  {
    char path[1200];
    snprintf(path, sizeof(path), "%s/%c.tif", folder, 'a' + k);
    write_tiff(path, NAN, 0);
  }
  import();
  CHECK(told == PICTURES, "%d pictures are imported", told);
  const int32_t a = told_ids[0], b = told_ids[1], c = told_ids[2], d = told_ids[3];
  CHECK(!stack_of(a) && !stack_of(d), "none is on a stack");
  CHECK(!entry(a)->place[0] && !entry(a)->region[0] && !entry(a)->country[0], "none knows where it was taken: \"%s\"", entry(a)->place);

  printf("a stack\n");
  tt_marks *m = tt_stack(e, (int32_t[]){ a, b, c }, (int32_t[]){ b, b, b }, 3, &changed);
  CHECK(m && changed == 3 && m[0].stack == b && m[1].stack == b, "of three photos: %d", changed);
  free(m);
  CHECK(stack_of(a) == b && stack_of(b) == b && stack_of(c) == b && !stack_of(d), "is known at once");
  tt_wait(e);
  CHECK(stack_of(a) == b && stack_of(b) == b && stack_of(c) == b && !stack_of(d), "and once it is stored");
  CHECK(!stack((int32_t[]){ a, b, c }, (int32_t[]){ b, b, b }, 3), "the same again is no step");
  CHECK(!stack((int32_t[]){ a }, (int32_t[]){ -1 }, 1), "there is no such stack");
  CHECK(!stack((int32_t[]){ 999999 }, (int32_t[]){ b }, 1), "nor such a photo");

  printf("other marks\n");
  free(tt_mark(e, &a, 1, TT_STARS, 4, &changed));
  free(tt_tag(e, &a, 1, "Sea", true, &changed));
  tt_wait(e);
  CHECK(stack_of(a) == b && entry(a)->marks.stars == 4, "leave the stack as it is");
  free(tt_undo(e, &changed));
  free(tt_undo(e, &changed));

  printf("steps\n");
  CHECK(stack((int32_t[]){ a, b, c }, (int32_t[]){ c, c, c }, 3) == 3 && stack_of(a) == c, "another photo gets on top");
  CHECK(stack((int32_t[]){ a, b, c, d }, (int32_t[]){ 0, d, 0, d }, 4) == 4, "two leave, and one changes to another stack");
  free(tt_undo(e, &changed));
  CHECK(changed == 4 && stack_of(a) == c && stack_of(b) == c && stack_of(c) == c && !stack_of(d), "all of it is one step");
  free(tt_undo(e, &changed));
  CHECK(changed == 3 && stack_of(a) == b, "the first stack is back");
  free(tt_undo(e, &changed));
  tt_wait(e);
  CHECK(changed == 3 && !stack_of(a) && !stack_of(b) && !stack_of(c), "before that there was none");
  free(tt_redo(e, &changed));
  CHECK(changed == 3 && stack_of(c) == b, "and it comes back");

  printf("versions\n");
  tt_new_versions(e, &a, 1, made, NULL);
  tt_wait(e);
  tt_wait(e);
  CHECK(made_id && stack_of(made_id) == b, "a version stays on the stack of its photo: %d", stack_of(made_id));

  printf("out of the library\n");
  free(tt_remove(e, &b, 1, &changed));
  tt_wait(e);
  CHECK(!entry(b) && stack_of(a) == b && stack_of(c) == b, "the others keep the stack when the one on top goes");
  // the next start finds a stack that was stored a moment ago, and one photo less
  stack(&d, &d, 1);
}

static void again(void)
{
  int32_t count, on = 0, own = 0;
  printf("after a restart\n");
  tt_item *items = tt_library(e, &count);
  CHECK(count == PICTURES, "%d photos: one is gone, and there is one more version", count);
  const int32_t top = count ? items[0].marks.stack : 0;
  for(int k = 0; k < count; k++)
  {
    on += items[k].marks.stack == top;
    own += items[k].marks.stack == items[k].marks.id;
  }
  CHECK(top && on == 3 && own == 1, "three are on one stack, and one on its own: %d and %d", on, own);
  tt_items_free(items, count);
  import();
  CHECK(told == 1 && !stack_of(told_ids[0]), "the one that was on top comes back without a stack");
}

static void places(void)
{
  static const struct { double latitude, longitude; const char *place, *region, *country; } known[] = {
    { 60.3925, 5.3233, "Bergen", "", "NO" },             // Bryggen is a little north of it
    { 59.9075, 10.7531, "Oslo", "", "NO" },              // the opera
    { 59.9143, 10.7875, "Oslo", "", "NO" },              // Ensjø is a quarter of it
    { 60.0420, 10.6890, "Oslo", "", "NO" },              // in the woods, but still nearest
    { 48.8584, 2.2945, "Paris", "", "FR" },              // the tower
    { 37.8199, -122.4783, "San Francisco", "California", "US" }, // in the middle of the bridge
    { -33.8568, 151.2153, "Sydney", "", "AU" },
    { -16.7794, -179.9000, "Savusavu", "", "FJ" },       // the nearest town is on the other side of the date line
    { 40.0000, -40.0000, "40° N, 40° W", "", "" },       // the Atlantic
    { -89.9000, 10.0000, "90° S, 10° E", "", "" },
    { 0, 0, "", "", "" },                                // what cameras write that don't know
    { 0, 9.4544, NULL, "", "GA" },                       // but the equator is a place
  };
  enum { COUNT = sizeof(known) / sizeof(known[0]) };
  mkdir(folder, 0755);
  for(int k = 0; k < COUNT; k++)
  {
    char path[1200];
    snprintf(path, sizeof(path), "%s/%02d.tif", folder, k);
    write_tiff(path, known[k].latitude, known[k].longitude);
  }
  const double start = now_ms();
  import();
  CHECK(told == COUNT, "%d pictures are imported", told);
  for(int k = 0; k < told; k++)
  {
    const tt_item *item = entry(told_ids[k]);
    const int n = atoi(strrchr(item->path, '/') + 1);
    CHECK((known[n].place ? !strcmp(item->place, known[n].place) : item->place[0] != 0)
          && !strcmp(item->region, known[n].region) && !strcmp(item->country, known[n].country),
          "%.4f, %.4f is %s, %s, %s", known[n].latitude, known[n].longitude, item->place, item->region, item->country);
  }
  if(verbose) printf("%.0f ms\n", now_ms() - start);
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
  else if(!strcmp(argv[3], "again")) again();
  else if(!strcmp(argv[3], "places")) places();
  else { printf("unknown part %s\n", argv[3]); failures++; }
  tt_stop(e);
  printf("%d checks, %d wrong\n", checks, failures);
  return failures > 0;
}
