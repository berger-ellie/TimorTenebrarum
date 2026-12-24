/*
    Tests for the bridge's library functions. Uses only its public header.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/


/* Run by library-test.sh, one part after the other, each in a new process:
 *
 *   library_test ENGINE_DIR DATA_DIR PART FOLDER [OUTPUT_FOLDER]
 */

#include "timor_bridge.h"

#include <dirent.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define MAX 5000

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static int failures, checks;
static tt_engine *engine;
static char trouble[1024];

/* what the callbacks saw */
static int32_t added[MAX];
static char names[MAX][256];
static int added_count, steps, finished, mark_first, stop_after, unsaved, pictures, full_pictures, full_width, warnings;
static tt_import_step last;
static char problems[4096];
static tt_photo opened;
static int may_have_marks;

#define CHECK(what, ...)                                                \
  do {                                                                  \
    checks++;                                                           \
    if(!(what))                                                         \
    {                                                                   \
      failures++;                                                       \
      printf("  FAILED line %d: %s   ", __LINE__, #what);               \
      printf("" __VA_ARGS__);                                           \
      printf("\n");                                                     \
    }                                                                   \
  } while(0)

static const char *name_of(const char *path)
{
  const char *slash = strrchr(path, '/');
  return slash ? slash + 1 : path;
}

static void on_started(void *c, const char *error)
{
  if(error) snprintf(trouble, sizeof(trouble), "%s", error);
}

static void on_opened(void *c, const tt_photo *photo, const char *error)
{
  if(error) snprintf(trouble, sizeof(trouble), "%s", error);
  if(photo) opened = *photo; // without the strings and areas, which are gone after this
}

static void on_frame(void *c, tt_frame *frame)
{
  tt_frame_release(frame);
}

static void on_saved(void *c, const char *path, const char *error)
{
  if(error) snprintf(trouble, sizeof(trouble), "%s: %s", path, error);
}

static void on_importing(void *c, const tt_import_step *step)
{
  pthread_mutex_lock(&lock);
  steps++;
  if(step->item && added_count < MAX)
  {
    added[added_count] = step->item->marks.id;
    snprintf(names[added_count++], sizeof(names[0]), "%s", name_of(step->item->path));
    const tt_marks *m = &step->item->marks;
    if(!may_have_marks && (m->stars || m->label || m->rejected || m->tags[0]))
      snprintf(trouble, sizeof(trouble), "%s has marks after the import", step->item->path);
  }
  if(step->problem)
  {
    const size_t used = strlen(problems);
    snprintf(problems + used, sizeof(problems) - used, "%s: %s\n", name_of(step->problem_path), step->problem);
  }
  warnings += step->item && step->problem;
  last = *step;
  finished += step->finished;
  const int id = step->item ? step->item->marks.id : 0, at = added_count;
  pthread_mutex_unlock(&lock);
  if(id && mark_first && at == 1) // in the middle of the import
  {
    int32_t changed;
    free(tt_mark(engine, &id, 1, TT_STARS, 5, &changed));
  }
  if(id && at == stop_after) tt_import_stop(engine);
}

static void on_thumbnail(void *c, const tt_thumbnail *t)
{
  if(t->full)
  {
    full_pictures += t->pixels != NULL;
    full_width = t->width > t->height ? t->width : t->height;
    printf("    photo %d at full size: %d x %d\n", t->id, t->width, t->height);
  }
  else
    pictures += t->pixels != NULL && t->width >= 300;
}

static void on_unsaved(void *c, int32_t id)
{
  unsaved++;
}

static int ids_by_name(const void *a, const void *b)
{
  return strcmp(name_of(((const tt_item *)a)->path), name_of(((const tt_item *)b)->path));
}

/* the marks photo k gets, so that a later process knows them too */
static tt_marks expected(const int k)
{
  static const char *tags[] = { "", "Sea", "Blå himmel\nPlaces|Norway\nSea" };
  return (tt_marks){ .stars = k % 6, .label = (k + 2) % 6, .rejected = k % 3 == 0, .tags = tags[k % 3] };
}

static tt_item *library(int32_t *count)
{
  tt_item *items = tt_library(engine, count);
  qsort(items, *count, sizeof(tt_item), ids_by_name);
  return items;
}

static void check_marks(const char *when)
{
  int32_t n;
  tt_item *items = library(&n);
  for(int k = 0; k < n; k++)
  {
    const tt_marks m = items[k].marks, x = expected(k);
    CHECK(m.stars == x.stars && m.label == x.label && m.rejected == x.rejected,
          "%s, %s: %d stars, label %d, rejected %d; expected %d, %d, %d", when, name_of(items[k].path),
          m.stars, m.label, m.rejected, x.stars, x.label, x.rejected);
    CHECK(!strcmp(m.tags, x.tags), "%s, %s: tags \"%s\"", when, name_of(items[k].path), m.tags);
  }
  tt_items_free(items, n);
}

/* ----------------------------------------------------------------- parts */

/* real darktable sidecars with four stars, a red label, a reject and an edit */
static void write_sidecars(const char *folder)
{
  tt_import(engine, folder);
  tt_wait(engine);
  int32_t n, changed;
  tt_item *items = library(&n);
  for(int k = 0; k < n; k++)
  {
    char path[1100];
    free(tt_mark(engine, &items[k].marks.id, 1, TT_STARS, 4, &changed));
    free(tt_mark(engine, &items[k].marks.id, 1, TT_LABEL, 1, &changed));
    tt_open(engine, items[k].path);
    tt_wait(engine);
    CHECK(tt_set(engine, "exposure", "exposure", 2.0));
    snprintf(path, sizeof(path), "%s.xmp", items[k].path);
    tt_save_settings(engine, path);
    tt_wait(engine);
  }
  CHECK(n > 0);
  tt_items_free(items, n);
}

static void import(const char *folder)
{
  mark_first = 1;
  tt_import(engine, folder);
  tt_wait(engine);
  CHECK(finished == 1);
  CHECK(last.done == last.total && last.added == added_count);
  CHECK(last.added + last.skipped + last.failed == last.total);
  CHECK(last.skipped == 0, "%d", last.skipped);
  printf("  %d photos added, %d files could not be read:\n", last.added, last.failed);
  for(char *line = strtok(problems, "\n"); line; line = strtok(NULL, "\n")) printf("    %s\n", line);

  int32_t n, changed;
  tt_item *items = library(&n);
  CHECK(n == added_count, "%d in the library, %d added", n, added_count);
  for(int k = 0; k < n; k++)
  {
    const tt_marks *m = &items[k].marks;
    const int first = m->id == added[0]; // got five stars during the import
    CHECK(m->stars == (first ? 5 : 0) && !m->label && !m->rejected, "%s", items[k].path);
    CHECK(items[k].camera[0] && items[k].taken > 0, "%s: no capture data", items[k].path);
    CHECK(!m->tags[0] && !m->removed && !items[k].edited && !items[k].exported, "%s", items[k].path);
    CHECK(items[k].imported > 1700000000 && items[k].imported == items[0].imported);
    printf("    %-22s %-28s %5dx%-5d turn %d  1/%-6.0f f/%-4.1f ISO %-6.0f %5.1f mm  %s\n", name_of(items[k].path),
           items[k].camera, items[k].width, items[k].height, items[k].orientation,
           items[k].exposure > 0 ? 1 / items[k].exposure : 0, items[k].aperture, items[k].iso,
           items[k].focal_length, items[k].lens);
  }
  free(tt_undo(engine, &changed));
  CHECK(changed == 1);
  tt_items_free(items, n);

  // the same folder again
  tt_import(engine, folder);
  tt_wait(engine);
  CHECK(finished == 2 && last.added == 0 && last.skipped == n, "%d skipped", last.skipped);
}

static void mark(const char *folder)
{
  int32_t n, changed;
  tt_item *items = library(&n);
  int32_t *ids = malloc(n * sizeof(int32_t));
  for(int k = 0; k < n; k++) ids[k] = items[k].marks.id;
  CHECK(n >= 6);

  // several at once, and one undo for all
  tt_marks *m = tt_mark(engine, ids, n, TT_STARS, 3, &changed);
  CHECK(changed == n);
  for(int k = 0; k < changed; k++) CHECK(m[k].id == ids[k] && m[k].stars == 3 && !m[k].rejected);
  free(m);
  CHECK(!tt_mark(engine, ids, n, TT_STARS, 3, &changed) && !changed); // nothing new, no step
  free(tt_mark(engine, ids, 1, TT_REJECTED, 1, &changed));
  free(tt_mark(engine, ids, 1, TT_LABEL, 4, &changed));
  m = tt_undo(engine, &changed);
  CHECK(changed == 1 && m->label == 0 && m->rejected && m->stars == 3);
  free(m);
  m = tt_undo(engine, &changed);
  CHECK(changed == 1 && !m->rejected && m->stars == 3); // a reject keeps the stars
  free(m);
  m = tt_undo(engine, &changed);
  CHECK(changed == n && m[n - 1].stars == 0);
  free(m);
  CHECK(!tt_undo(engine, &changed) && !changed); // nothing left
  m = tt_redo(engine, &changed);
  CHECK(changed == n && m[0].stars == 3);
  free(m);
  free(tt_undo(engine, &changed));

  // photos with different marks each get their own back
  free(tt_mark(engine, ids, 1, TT_STARS, 1, &changed));
  free(tt_mark(engine, ids + 1, 1, TT_STARS, 2, &changed));
  free(tt_mark(engine, ids, 2, TT_STARS, 5, &changed));
  CHECK(changed == 2);
  m = tt_undo(engine, &changed);
  CHECK(changed == 2 && m[0].stars == 1 && m[1].stars == 2);
  free(m);
  free(tt_mark(engine, ids, 1, TT_STARS, 4, &changed));
  CHECK(!tt_redo(engine, &changed)); // a new mark ends what could be redone

  // wrong ones change nothing
  CHECK(!tt_mark(engine, ids, n, TT_STARS, 6, &changed));
  CHECK(!tt_mark(engine, ids, n, TT_LABEL, -1, &changed));
  CHECK(!tt_mark(engine, &(int32_t){ 999999 }, 1, TT_STARS, 1, &changed));

  // tags: for several at once, in order, in the same undo steps as marks
  free(tt_tag(engine, ids, n, "Sea", true, &changed));
  CHECK(changed == n);
  CHECK(!tt_tag(engine, ids, n, "Sea", true, &changed) && !changed);
  free(tt_tag(engine, ids, 2, "Blå himmel", true, &changed));
  m = tt_tag(engine, ids, 1, "Places|Norway", true, &changed);
  CHECK(changed == 1 && !strcmp(m->tags, "Blå himmel\nPlaces|Norway\nSea"), "%s", m->tags);
  free(m);
  m = tt_tag(engine, ids, n, "Sea", false, &changed);
  CHECK(changed == n && !strcmp(m[0].tags, "Blå himmel\nPlaces|Norway") && !m[2].tags[0]);
  free(m);
  tt_wait(engine); // stored, then taken back
  for(int k = 0; k < 4; k++)
  {
    m = tt_undo(engine, &changed);
    CHECK(changed == (k == 0 || k == 3 ? n : k));
    free(m);
  }
  CHECK(!tt_tag(engine, ids, n, "", true, &changed) && !tt_tag(engine, ids, n, "a\nb", true, &changed)
        && !tt_tag(engine, ids, n, "darktable|exported", true, &changed));

  for(int k = 0; k < n; k++)
  {
    const tt_marks x = expected(k);
    if(k % 3) free(tt_tag(engine, ids + k, 1, "Sea", true, &changed));
    if(k % 3 == 2) free(tt_tag(engine, ids + k, 1, "Places|Norway", true, &changed));
    if(k % 3 == 2) free(tt_tag(engine, ids + k, 1, "Blå himmel", true, &changed));
    free(tt_mark(engine, ids + k, 1, TT_STARS, x.stars, &changed));
    free(tt_mark(engine, ids + k, 1, TT_LABEL, x.label, &changed));
    free(tt_mark(engine, ids + k, 1, TT_REJECTED, x.rejected, &changed));
  }
  tt_wait(engine);
  check_marks("at once");
  free(ids);
  tt_items_free(items, n);
}

static void edit(const char *folder, const char *output)
{
  int32_t n, changed;
  double value = -1;
  char path[1100];
  tt_item *items = library(&n);
  for(int k = 0; k < n; k++) // each photo: some have darktable's sidecars, some Lightroom's
  {
    // a mark made while darktable loads the photo must not get lost
    free(tt_mark(engine, &items[k].marks.id, 1, TT_STARS, (k + 1) % 6, &changed));
    tt_wait(engine);
    tt_open(engine, items[k].path);
    usleep(40000);
    free(tt_mark(engine, &items[k].marks.id, 1, TT_STARS, expected(k).stars, &changed));
    tt_wait(engine);
    CHECK(tt_get(engine, "exposure", "exposure", &value) && value < 1.5,
          "%s opens with exposure %.2f, as in its sidecar", name_of(items[k].path), value);
    // the way the app changes a photo
    CHECK(opened.id == items[k].marks.id, "%s", name_of(items[k].path));
    tt_adjust adjust = opened.start;
    adjust.values[TT_EXPOSURE] = 1.25f;
    CHECK(tt_set_adjust(engine, items[k].marks.id, &adjust), "%s", name_of(items[k].path));
  }
  snprintf(path, sizeof(path), "%s/edited.jpg", output);
  tt_export(engine, path);
  snprintf(path, sizeof(path), "%s/edited.xmp", output);
  tt_save_settings(engine, path);
  tt_wait(engine);
  tt_items_free(items, n);
  check_marks("after an edit"); // which must not change them
}

static void restarted(const char *folder)
{
  int32_t n, changed;
  check_marks("after a restart");
  tt_item *items = library(&n);
  CHECK(!tt_undo(engine, &changed));
  for(int k = 0; k < n; k++)
  {
    CHECK(items[k].edited, "%s", items[k].path);
    CHECK(items[k].exported == (k == n - 1), "%s", items[k].path);
  }
  tt_open(engine, items[0].path);
  tt_wait(engine);
  CHECK(opened.id == items[0].marks.id && opened.adjust.values[TT_EXPOSURE] == 1.25f, "Exposure %.2f", opened.adjust.values[TT_EXPOSURE]);
  // the first one was closed right after its change, before a picture was made
  tt_items_free(items, n);
}

/* ended by force: what was stored has to be there and the library intact */
static void killed(const char *folder)
{
  int32_t n, changed;
  tt_item *items = library(&n);
  free(tt_mark(engine, &items[0].marks.id, 1, TT_STARS, 5, &changed));
  free(tt_mark(engine, &items[0].marks.id, 1, TT_STARS, expected(0).stars, &changed));
  free(tt_mark(engine, &items[1].marks.id, 1, TT_LABEL, 0, &changed));
  free(tt_mark(engine, &items[1].marks.id, 1, TT_LABEL, expected(1).label, &changed));
  free(tt_tag(engine, &items[2].marks.id, 1, "Sea", false, &changed));
  free(tt_tag(engine, &items[2].marks.id, 1, "Sea", true, &changed));
  tt_wait(engine);
  fflush(stdout);
  kill(getpid(), SIGKILL);
}

static void stop_and_go_on(const char *folder)
{
  stop_after = 2;
  tt_import(engine, folder);
  tt_wait(engine);
  CHECK(finished == 1 && last.finished && last.added == 2 && last.done < last.total, "%d added", last.added);
  stop_after = 0;
  tt_import(engine, folder);
  tt_wait(engine);
  CHECK(finished == 2 && last.done == last.total && last.skipped == 2, "%d skipped", last.skipped);
  CHECK(added_count == last.added + 2);

  tt_import(engine, "/nowhere/at all");
  tt_wait(engine);
  CHECK(finished == 3 && last.failed == 1 && last.added == 0);
}

/* out of the library, and never from the disk: the script checks that */
static void remove_some(const char *folder)
{
  int32_t n, left, changed;
  tt_item *items = library(&n), *rest;
  const int32_t ids[2] = { items[1].marks.id, items[2].marks.id };
  tt_marks *m = tt_remove(engine, ids, 2, &changed);
  CHECK(changed == 2 && m[0].removed && m[0].stars == expected(1).stars);
  free(m);
  CHECK(!tt_remove(engine, ids, 2, &changed) && !changed);
  for(int k = 0; k < 2; k++) // before and after it is stored
  {
    rest = library(&left);
    CHECK(left == n - 2, "%d of %d left", left, n);
    tt_items_free(rest, left);
    tt_wait(engine);
  }
  m = tt_undo(engine, &changed);
  CHECK(changed == 2 && !m[0].removed);
  free(m);
  check_marks("removed and undone");
  free(tt_redo(engine, &changed));
  CHECK(changed == 2);

  // an import brings them back as they were
  may_have_marks = 1;
  tt_import(engine, folder);
  tt_wait(engine);
  CHECK(last.added == 2 && last.skipped == n - 2, "%d added", last.added);
  check_marks("removed and imported again");
  free(tt_remove(engine, ids, 2, &changed));
  tt_items_free(items, n);
}

static void removed(const char *folder)
{
  int32_t before, n;
  tt_items_free(library(&before), 0);
  tt_import(engine, folder);
  tt_wait(engine);
  tt_item *items = library(&n);
  CHECK(last.added == 2 && n == before + 2, "%d added, %d before, %d now", last.added, before, n);
  int new = 0;
  for(int k = 0; k < n; k++) new += items[k].imported != items[0].imported;
  CHECK(new == 2, "%d are of the new import", new); // and have no marks: see on_importing()
  tt_items_free(items, n);
}

/* files named whole-… and cut-…, of every kind there is */
static void cut_off(const char *folder)
{
  int found = 0, unknown = 0;
  DIR *dir = opendir(folder);
  for(struct dirent *entry = dir ? readdir(dir) : NULL; entry; entry = readdir(dir))
  {
    char path[2100];
    snprintf(path, sizeof(path), "%s/%s", folder, entry->d_name);
    const bool cut = tt_is_cut_off(path);
    if(!strncmp(entry->d_name, "whole-", 6)) CHECK(!cut, "%s", entry->d_name);
    if(strncmp(entry->d_name, "cut-", 4)) continue;
    found += cut;
    unknown += !cut;
    if(!cut) printf("    cannot tell: %s\n", entry->d_name);
    const char *ending = strrchr(entry->d_name, '.');
    CHECK(cut || !strcasecmp(ending, ".rw2"), "%s", entry->d_name);
  }
  if(dir) closedir(dir);
  CHECK(found > 10, "%d", found);
  tt_import(engine, folder);
  tt_wait(engine);
  printf("    %d cut off, %d not noticed; import: %d added, %d of them with a warning, %d refused\n", found, unknown,
         last.added, warnings, last.failed);
  CHECK(warnings + last.failed >= found);
}

static void previews(const char *folder)
{
  int32_t n, asked = 0;
  tt_item *items = library(&n);
  int *w_of = calloc(n, sizeof(int)); // how large the camera's pictures are
  for(int k = 0; k < n; k++)
  {
    void *data[2] = { NULL, NULL };
    size_t length[2] = { 0, 0 };
    int32_t w[2] = { 0, 0 }, h[2] = { 0, 0 };
    for(int i = 0; i < 2; i++)
      if(tt_preview(items[k].path, i ? 1600 : 320, &data[i], &length[i], &w[i], &h[i]))
        CHECK(data[i] && length[i] > 1000 && w[i] > 0 && h[i] > 0, "%s", items[k].path);
    printf("    %-22s small %4dx%-4d %5zu kB   large %4dx%-4d %5zu kB\n", name_of(items[k].path), w[0], h[0],
           length[0] / 1000, w[1], h[1], length[1] / 1000);
    free(data[0]);
    free(data[1]);
    w_of[k] = w[1] > h[1] ? w[1] : h[1];
    tt_render_thumbnail(engine, items[k].marks.id, 320);
    asked++;
  }
  tt_wait(engine);
  CHECK(pictures == asked, "%d of %d thumbnails", pictures, asked);
  const int32_t two[2] = { items[0].marks.id, items[n - 1].marks.id };
  tt_render_full(engine, two, 2);
  tt_wait(engine);
  CHECK(full_pictures == 2, "%d", full_pictures);
  // also if the camera's own picture is smaller than the photo
  for(int k = 0; k < n; k++)
  {
    const int whole = items[k].width > items[k].height ? items[k].width : items[k].height;
    if(w_of[k] >= whole * 9 / 10 || full_pictures >= 5) continue;
    tt_render_full(engine, &items[k].marks.id, 1);
    tt_wait(engine);
    CHECK(full_width > whole * 9 / 10, "%s: %d of %d", name_of(items[k].path), full_width, whole);
  }
  free(w_of);
  void *data;
  size_t length;
  int32_t w, h;
  CHECK(!tt_preview("/nowhere/at all.arw", 320, &data, &length, &w, &h));
  tt_items_free(items, n);
}

int main(int argc, char **argv)
{
  if(argc < 5) return 2;
  char config[1100], cache[1100], file[1100];
  snprintf(config, sizeof(config), "%s/config", argv[2]);
  snprintf(cache, sizeof(cache), "%s/cache", argv[2]);
  snprintf(file, sizeof(file), "%s/library.db", argv[2]);
  const tt_config settings = { .engine_dir = argv[1], .config_dir = config, .cache_dir = cache, .library = file };
  const tt_callbacks callbacks = { .started = on_started, .opened = on_opened, .frame = on_frame,
                                   .saved = on_saved, .importing = on_importing,
                                   .thumbnail = on_thumbnail, .unsaved = on_unsaved };
  const char *part = argv[3], *folder = argv[4];
  engine = tt_start(&settings, &callbacks, NULL);
  if(!engine) return 2;
  tt_wait(engine);
  if(!trouble[0])
  {
    if(!strcmp(part, "write-sidecars")) write_sidecars(folder);
    else if(!strcmp(part, "import")) import(folder);
    else if(!strcmp(part, "mark")) mark(folder);
    else if(!strcmp(part, "edit") && argc > 5) edit(folder, argv[5]);
    else if(!strcmp(part, "restarted")) restarted(folder);
    else if(!strcmp(part, "killed")) killed(folder);
    else if(!strcmp(part, "stop-and-go-on")) stop_and_go_on(folder);
    else if(!strcmp(part, "remove")) remove_some(folder);
    else if(!strcmp(part, "removed")) removed(folder);
    else if(!strcmp(part, "cut-off")) cut_off(folder);
    else if(!strcmp(part, "previews")) previews(folder);
    else return 2;
  }
  tt_stop(engine);
  CHECK(!trouble[0], "%s", trouble);
  CHECK(!unsaved, "%d marks not stored", unsaved);
  printf("%s %s (%d checks)\n", failures ? "FAILED" : "ok    ", part, checks);
  return failures != 0;
}
