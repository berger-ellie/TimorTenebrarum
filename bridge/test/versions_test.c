/*
    Tests of several versions of one photo through the Timor bridge.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/*
 * usage: versions_test ENGINE_DIR WORK_DIR first|again [-v]
 *
 * WORK_DIR is a new folder for the first run, which makes a few small pictures there. The second run
 * starts with the library as the first one has left it.
 */

#include "helpers.h"

#include <dirent.h>
#include <sys/stat.h>

#define WIDE 600
#define HIGH 400
#define PICTURES 3

static char folder[1100];
static float shade; // of the next picture

static void color(const int x, const int y, float rgb[3])
{
  rgb[0] = shade * (0.5f + x / (float)WIDE);
  rgb[1] = shade;
  rgb[2] = shade * (0.5f + y / (float)HIGH);
}

/* --------------------------------------------------------- what comes back */

static double middle; // of the last thumbnail, 0 to 255
static int pictures, told, told_ids[32];
static tt_import_step import_end;

static void on_thumbnail(void *c, const tt_thumbnail *t)
{
  const uint8_t *p = t->pixels;
  double sum = 0;
  for(int k = 0; p && k < t->width * t->height; k++) sum += p[4 * k] + p[4 * k + 1] + p[4 * k + 2];
  middle = p ? sum / (3.0 * t->width * t->height) : -1;
  pictures++;
}

static void on_importing(void *c, const tt_import_step *step)
{
  if(step->item && told < 32) told_ids[told++] = step->item->marks.id;
  import_end = *step;
}

static void on_unsaved(void *c, int32_t id)
{
  failures++;
  printf("  WRONG  the marks of %d were not stored\n", id);
}

static struct { int count, id[8], version[8]; char path[1100]; tt_marks marks; bool edited, exported; } fresh;

static void made(void *c, const tt_item *items, const int32_t count)
{
  memset(&fresh, 0, sizeof(fresh));
  fresh.count = count;
  for(int k = 0; k < count && k < 8; k++)
  {
    fresh.id[k] = items[k].marks.id;
    fresh.version[k] = items[k].version;
  }
  if(!count) return;
  snprintf(fresh.path, sizeof(fresh.path), "%s", items[0].path);
  fresh.marks = items[0].marks;
  fresh.edited = items[0].edited;
  fresh.exported = items[0].exported;
}

static int more(const int32_t id)
{
  fresh.count = -1;
  CHECK(tt_new_versions(e, &id, 1, made, NULL), "a new version is asked for");
  tt_wait(e);
  tt_wait(e); // the first one waits for the engine, which hands it on
  return fresh.count == 1 ? fresh.id[0] : 0;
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

static int entries(void)
{
  int32_t count;
  tt_items_free(tt_library(e, &count), 0);
  return count;
}

static const char *name_of(const int32_t id)
{
  const tt_item *item = entry(id);
  return item ? strrchr(item->path, '/') + 1 : "nothing";
}

static double thumbnail_of(const int32_t id)
{
  middle = -1;
  tt_render_thumbnail(e, id, 320);
  tt_wait(e);
  return middle;
}

static bool open_id(const int32_t id)
{
  opened = false;
  tt_open_photo(e, id);
  tt_wait(e);
  return opened;
}

static void import(void)
{
  told = 0;
  tt_import(e, folder);
  tt_wait(e);
}

static void mark(tt_marks *marks) { free(marks); }

/* ---------------------------------------------------------------- renaming */

typedef struct _names_t { const tt_name *names; int count; bool good; } _names_t;

static void set_names(void *context)
{
  _names_t *n = context;
  n->good = tt_set_names(e, n->names, n->count);
}

static bool rename_to(const tt_name *names, const int count)
{
  _names_t n = { names, count, false };
  tt_between(e, set_names, &n);
  tt_wait(e);
  return n.good;
}

static void move(const char *from, const char *to)
{
  char old[1300], new[1300];
  snprintf(old, sizeof(old), "%s/%s", folder, from);
  snprintf(new, sizeof(new), "%s/%s", folder, to);
  rename(old, new);
}

static int frozen;
static void on_frozen(void *c, int32_t failed) { frozen = failed; }

static bool same_file(const char *a, const char *b)
{
  FILE *f = fopen(a, "rb"), *g = fopen(b, "rb");
  bool same = f && g;
  for(int x = 0; same && x != EOF;) { x = fgetc(f); same = x == fgetc(g); }
  if(f) fclose(f);
  if(g) fclose(g);
  return same;
}

/* names of files that no picture has */
static int strangers(void)
{
  int count = 0;
  DIR *dir = opendir(folder);
  for(struct dirent *entry = dir ? readdir(dir) : NULL; entry; entry = readdir(dir))
    count += entry->d_name[0] != '.' && !strstr(entry->d_name, ".pfm");
  if(dir) closedir(dir);
  return count;
}

/* ------------------------------------------------------------------- parts */

static void first(void)
{
  int32_t changed, ids[PICTURES];
  mkdir(folder, 0755);
  for(int k = 0; k < PICTURES; k++)
  {
    char path[1200];
    snprintf(path, sizeof(path), "%s/%c.pfm", folder, 'a' + k);
    shade = 0.1f * (k + 1);
    write_pfm(path, WIDE, HIGH, color);
  }
  import();
  CHECK(told == PICTURES && entries() == PICTURES, "%d pictures are imported", told);
  memcpy(ids, told_ids, sizeof(ids));
  const int32_t a = ids[0], b = ids[1];
  CHECK(!strcmp(name_of(a), "a.pfm") && entry(a)->version == 0 && !entry(a)->marks.version[0], "each is the first version of its file");

  printf("a new version\n");
  // everything a photo can have, and nothing of it waits until it is stored
  open_id(a);
  tt_adjust look = photo.start;
  look.values[TT_EXPOSURE] = 1;
  look.values[TT_CLARITY] = 30;
  tt_set_adjust(e, a, &look);
  tt_area area = { .id = 1, .on = true, .name = "Sky", .feather = 50, .opacity = 100, .mask_count = 1, .adjust = photo.start };
  area.masks[0] = (tt_mask){ .kind = TT_RADIAL, .use = TT_ADD, .values = { 0.5, 0.3, 0.2, 0.2, 0 } };
  area.adjust.values[TT_EXPOSURE] = -2;
  tt_set_areas(e, a, &area, 1);
  const float at[2] = { 0.3, 0.3 };
  const tt_spot spot = { .kind = TT_HEAL, .size = 0.03, .feather = 40, .opacity = 100, .source = { 0.2, 0.05 }, .points = at, .count = 1 };
  tt_set_retouch(e, a, &(tt_retouch){ .on = true, .count = 1, .spots = &spot });
  mark(tt_mark(e, &a, 1, TT_STARS, 3, &changed));
  mark(tt_mark(e, &a, 1, TT_LABEL, 2, &changed));
  mark(tt_tag(e, &a, 1, "Sea", true, &changed));
  const int32_t v = more(a);
  CHECK(v && fresh.version[0] == 1 && v != a, "it is number %d", fresh.version[0]);
  CHECK(!strcmp(fresh.path, entry(a)->path), "it has the same file");
  CHECK(fresh.marks.stars == 3 && fresh.marks.label == 2 && !strcmp(fresh.marks.tags, "Sea") && !fresh.marks.version[0],
        "it has the marks that the photo got just before: %d stars, label %d, tags %s", fresh.marks.stars, fresh.marks.label, fresh.marks.tags);
  CHECK(fresh.edited && entry(a)->edited, "both are edited");
  CHECK(entries() == PICTURES + 1, "there is one more");
  tt_frame *of_a = NULL;
  tt_set_view(e, &(tt_view){ 1000, 800, 0, 0.5, 0.5 }); // a picture that nothing else has asked for
  tt_wait(e);
  pthread_mutex_lock(&lock);
  of_a = last;
  last = NULL;
  pthread_mutex_unlock(&lock);
  CHECK(open_id(v) && photo.id == v, "it opens");
  CHECK(photo.adjust.values[TT_EXPOSURE] == 1 && photo.adjust.values[TT_CLARITY] == 30 && photo.area_count == 1 && photo.retouch.count == 1,
        "with the same adjustments, area and spot");
  double mean, most = last && of_a ? difference(of_a, last, &mean) : INFINITY;
  CHECK(most < 0.004, "and looks the same: at most %.5f", most);
  tt_frame_release(of_a);

  printf("each on its own\n");
  const double before = thumbnail_of(a);
  CHECK(before > 0 && fabs(thumbnail_of(v) - before) < 0.5, "the thumbnails are the same: %.1f and %.1f", before, middle);
  look.values[TT_EXPOSURE] = 3;
  tt_set_adjust(e, v, &look);
  tt_wait(e);
  tt_set_areas(e, v, NULL, 0);
  tt_wait(e);
  mark(tt_mark(e, &v, 1, TT_STARS, 5, &changed));
  mark(tt_tag(e, &v, 1, "Print", true, &changed));
  CHECK(thumbnail_of(v) > before + 20, "one gets brighter: %.1f", middle);
  CHECK(fabs(thumbnail_of(a) - before) < 0.5, "the other stays: %.1f", middle);
  CHECK(entry(a)->marks.stars == 3 && !strcmp(entry(a)->marks.tags, "Sea"), "with its stars and tags");
  CHECK(open_id(a) && photo.adjust.values[TT_EXPOSURE] == 1 && photo.area_count == 1, "and its adjustments");
  tt_close(e);
  tt_wait(e);
  char edits[1100], x[1200], y[1200];
  snprintf(edits, sizeof(edits), "%s/edits", work);
  mkdir(edits, 0755);
  frozen = -1;
  tt_freeze(e, (int32_t[]){ a, v }, 2, edits, on_frozen, NULL);
  tt_wait(e);
  tt_wait(e);
  snprintf(x, sizeof(x), "%s/%d.edit", edits, a);
  snprintf(y, sizeof(y), "%s/%d.edit", edits, v);
  CHECK(frozen == 0 && !access(x, F_OK) && !access(y, F_OK) && !same_file(x, y), "the export queue gets the edits of each");
  tt_set_exported(e, v);
  tt_wait(e);
  CHECK(entry(v)->exported && !entry(a)->exported, "and knows which one is exported");

  printf("names\n");
  tt_marks *m = tt_name_version(e, v, "Black and white, für Åse", &changed);
  CHECK(changed == 1 && !strcmp(m->version, "Black and white, für Åse") && m->stars == 5, "a version gets a name");
  mark(m);
  CHECK(!tt_name_version(e, v, "Black and white, für Åse", &changed), "the same name again is no step");
  CHECK(!tt_name_version(e, v, "two\nlines", &changed), "a name has one line");
  tt_wait(e);
  const int32_t w = more(v);
  CHECK(w && fresh.version[0] == 2 && fresh.marks.stars == 5 && !fresh.marks.version[0] && !fresh.exported,
        "a version of a version is number %d, without a name, and not exported", fresh.version[0]);
  mark(tt_undo(e, &changed));
  CHECK(changed == 1 && !entry(w) && entries() == PICTURES + 1, "undone, it is gone");
  m = tt_undo(e, &changed);
  CHECK(changed == 1 && m->id == v && !m->version[0], "then the name is undone");
  mark(m);
  mark(tt_redo(e, &changed));
  CHECK(!strcmp(entry(v)->marks.version, "Black and white, für Åse"), "and comes back");
  mark(tt_redo(e, &changed));
  CHECK(changed == 1 && entry(w), "and so does the version");
  mark(tt_undo(e, &changed));
  tt_wait(e);
  // more than one at once
  tt_new_versions(e, (int32_t[]){ a, b, 999999 }, 3, made, NULL);
  tt_wait(e);
  tt_wait(e);
  CHECK(fresh.count == 2 && fresh.version[0] == 3 && fresh.version[1] == 1, "versions of two photos, and none of one that isn't there: %d", fresh.count);
  const int32_t of_b = fresh.id[1];
  mark(tt_undo(e, &changed));
  CHECK(changed == 2 && entries() == PICTURES + 1, "are one step: %d", changed);
  mark(tt_redo(e, &changed));
  mark(tt_remove(e, &fresh.id[0], 1, &changed));
  CHECK(entries() == PICTURES + 2, "one is left, of the second photo");

  printf("the file gets another name\n");
  move("a.pfm", "between.pfm");
  move("b.pfm", "a.pfm");
  move("between.pfm", "b.pfm");
  // they change places, and only one version of each is named
  const tt_name turn[] = { { v, "b.pfm" }, { b, "a.pfm" } };
  CHECK(rename_to(turn, 2), "two files change their names");
  CHECK(!strcmp(name_of(a), "b.pfm") && !strcmp(name_of(v), "b.pfm") && !strcmp(name_of(b), "a.pfm") && !strcmp(name_of(of_b), "a.pfm"),
        "all versions follow");
  CHECK(!strcmp(entry(a)->original, "a.pfm") && !strcmp(entry(v)->original, "a.pfm") && !strcmp(entry(of_b)->original, "b.pfm"),
        "and remember the first name");
  mark(tt_mark(e, &v, 1, TT_STARS, 4, &changed));
  CHECK(open_id(v) && open_id(b) && open_id(of_b), "all of them open");
  tt_close(e);
  CHECK(!strcmp(name_of(v), "b.pfm"), "marks do not bring the old name back");
  import();
  CHECK(!told && import_end.skipped == PICTURES && import_end.added == 0 && entries() == PICTURES + 2, "an import knows them: %d added", told);
  move("a.pfm", "between.pfm");
  move("b.pfm", "a.pfm");
  move("between.pfm", "b.pfm");
  const tt_name back[] = { { a, "a.pfm" }, { v, "a.pfm" }, { of_b, "b.pfm" } };
  CHECK(rename_to(back, 3) && !strcmp(name_of(v), "a.pfm") && !strcmp(name_of(b), "b.pfm"), "and they change back");

  printf("out of the library\n");
  mark(tt_remove(e, &a, 1, &changed));
  tt_wait(e);
  CHECK(!entry(a) && entry(v), "one version goes, the other stays");
  import();
  CHECK(!told && import_end.added == 0 && !entry(a), "an import does not bring it back, as the photo is there");
  mark(tt_undo(e, &changed));
  CHECK(changed == 1 && entry(a)->marks.stars == 3, "undo does");
  mark(tt_remove(e, (int32_t[]){ a, v }, 2, &changed));
  tt_wait(e);
  CHECK(!entry(a) && !entry(v), "both go");
  import();
  CHECK(told == 2 && import_end.added == 1 && entry(a) && entry(v) && entry(v)->marks.stars == 4 && !entry(w),
        "and an import brings these two back, not the one that was undone: %d", told);
  CHECK(!strcmp(entry(v)->marks.version, "Black and white, für Åse") && entry(v)->edited, "with name and adjustments");
  // for the next start: the first version is gone, and the second is there
  mark(tt_remove(e, &a, 1, &changed));
  tt_wait(e);
  CHECK(strangers() == 0, "there is nothing in the folder but the pictures");
}

static void again(void)
{
  int32_t count, v = 0;
  printf("after a restart\n");
  CHECK(entries() == PICTURES + 1, "%d are there", entries());
  tt_item *items = tt_library(e, &count);
  for(int k = 0; k < count; k++)
    if(!strcmp(items[k].marks.version, "Black and white, für Åse")) v = items[k].marks.id;
  tt_items_free(items, count);
  CHECK(v && entry(v)->version == 1 && entry(v)->marks.stars == 4 && !strcmp(entry(v)->marks.tags, "Print\nSea"), "the second version has kept its number, name, stars and tags");
  CHECK(v && open_id(v) && photo.adjust.values[TT_EXPOSURE] == 3 && photo.area_count == 0 && photo.retouch.count == 1, "and its adjustments and spot");
  const int32_t w = more(v);
  CHECK(w && fresh.version[0] == 2, "the next one is number %d", fresh.version[0]);
  import();
  CHECK(!told && entries() == PICTURES + 2, "an import adds nothing");
  CHECK(strangers() == 0, "there is nothing in the folder but the pictures");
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
  const tt_callbacks callbacks = { .started = on_started, .opened = on_opened, .frame = on_frame, .adjusted = on_adjusted,
                                   .thumbnail = on_thumbnail, .importing = on_importing, .unsaved = on_unsaved };
  e = tt_start(&settings, &callbacks, NULL);
  if(!e) return 2;
  tt_set_view(e, &(tt_view){ 800, 600, 0, 0.5, 0.5 });
  tt_wait(e);
  if(!strcmp(argv[3], "first")) first();
  else if(!strcmp(argv[3], "again")) again();
  else { printf("unknown part %s\n", argv[3]); failures++; }
  tt_frame_release(last);
  tt_stop(e);
  printf("%d checks, %d wrong\n", checks, failures);
  return failures > 0;
}
