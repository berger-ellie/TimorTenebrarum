/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/


/*
 * The photo library: darktable's own database, used through darktable's code.
 *
 * Marks live in memory while the program runs. A change is made there first,
 * so that it counts at once, and a thread of the library's own stores it. That
 * thread also imports and renders thumbnails, one photo at a time, and always
 * stores waiting marks first.
 */

#include "library.h"
#include "facts.h"
#include "looks.h"
#include "pairs.h"
#include "places.h"
#include "versions.h"

#include "common/collection.h"
#include "common/colorlabels.h"
#include "common/datetime.h"
#include "common/darktable.h"
#include "common/database.h"
#include "common/film.h"
#include "common/image_cache.h"
#include "common/mipmap_cache.h"
#include "common/ratings.h"
#include "common/tags.h"
#include "control/conf.h"
#include "imageio/imageio_common.h"

#include <pthread.h>
#include <sqlite3.h>
#include <sys/stat.h>
#include <unistd.h>

#define LABELS 5
#define REST_MS 2500 // after the last change to an open photo, or touch of a control
#define MARK_FLAGS (DT_IMAGE_REJECTED | DT_VIEW_RATINGS_MASK)
#define OWN_TAGS "darktable|" // the engine's, not the user's

typedef struct _step_t
{
  int count;
  struct { tt_marks before, after; } photos[];
} _step_t;

typedef struct _job_t
{
  void (*work)(void *context);
  void *context;
} _job_t;

typedef struct _wish_t
{
  dt_imgid_t id;
  int32_t at_least;
} _wish_t;

struct library_t
{
  const tt_callbacks *callbacks;
  void *context;
  pthread_t thread;
  gboolean running;

  pthread_mutex_t lock; // for the rest
  pthread_cond_t wake, idle;
  gboolean end, busy;
  GHashTable *marks;    // of each photo that was listed, by id
  GHashTable *unsaved;  // ids whose marks still have to be stored
  GHashTable *names;    // file names that were changed since the start, by id
  GPtrArray *steps;     // for undo and redo
  guint current;        // how many of them are in effect
  GQueue *jobs;         // for tt_between()
  GQueue *imports;      // folders
  gboolean stop_import;
  GQueue *wishes;       // thumbnails to render, the newest first
  GQueue *full;         // the same at full size, only ids, in order
  dt_imgid_t open;      // keeps its raw data
  gint64 rest_until;    // no pictures before this time, in microseconds
};

/* -------------------------------------------------------------- database */

static sqlite3 *_db(void)
{
  return dt_database_get(darktable.db);
}

static pthread_mutex_t database = PTHREAD_MUTEX_INITIALIZER;

void library_lock_database(void)
{
  pthread_mutex_lock(&database);
}

void library_unlock_database(void)
{
  pthread_mutex_unlock(&database);
}

static sqlite3_stmt *_query(const char *sql, const int id)
{
  sqlite3_stmt *stmt = NULL;
  if(sqlite3_prepare_v2(_db(), sql, -1, &stmt, NULL) != SQLITE_OK) return NULL;
  if(id) sqlite3_bind_int(stmt, 1, id);
  return stmt;
}

// one on each line, sorted
#define TAGS_OF(id)                                                               \
  "(SELECT GROUP_CONCAT(name, char(10)) FROM (SELECT t.name AS name"              \
  " FROM main.tagged_images AS ti JOIN data.tags AS t ON t.id = ti.tagid"         \
  " WHERE ti.imgid = " id " AND t.name NOT LIKE '" OWN_TAGS "%'"                  \
  " AND INSTR(t.name, char(10)) = 0 ORDER BY t.name))"
#define STACK_OF(id) "(SELECT stack FROM main.timor_stacks WHERE imgid = " id ")"
#define TEXT_OF(tagname)                                                          \
  "(SELECT value FROM main.meta_data WHERE id = i.id AND key ="                   \
  " (SELECT key FROM data.meta_data WHERE tagname = '" tagname "'))"
#define FIRST_NAME "Xmp.xmpMM.PreservedFileName" // where darktable keeps it too
#define VERSION_NAME "Xmp.darktable.version_name"
#define ITEM_COLUMNS                                                              \
  "SELECT i.id, r.folder, i.filename, i.flags, i.orientation, i.width, i.height," \
  " i.datetime_taken, i.exposure, i.aperture, i.iso, i.focal_length,"             \
  " TRIM(COALESCE(c.maker, '') || ' ' || COALESCE(c.model, '')),"                 \
  " COALESCE(l.name, ''),"                                                        \
  " (SELECT MIN(color) + 1 FROM main.color_labels WHERE imgid = i.id),"           \
  " " TAGS_OF("i.id") ", " TEXT_OF("Xmp.dc.title") ", "                           \
  TEXT_OF("Xmp.dc.description") ", i.import_timestamp, i.export_timestamp,"       \
  " (SELECT current_hash IS NOT basic_hash AND current_hash IS NOT auto_hash"     \
  "  FROM main.history_hash WHERE imgid = i.id),"                                 \
  " TRIM(COALESCE(c.maker, '')), " TEXT_OF(FIRST_NAME) ", i.version, "            \
  TEXT_OF(VERSION_NAME) ", " STACK_OF("i.id") ", i.latitude, i.longitude,"         \
  " EXISTS (SELECT * FROM main.timor_pairs WHERE imgid = i.id)"                   \
  " FROM main.images AS i JOIN main.film_rolls AS r ON r.id = i.film_id"          \
  " LEFT JOIN main.cameras AS c ON c.id = i.camera_id"                            \
  " LEFT JOIN main.lens AS l ON l.id = i.lens_id"

static float _number(sqlite3_stmt *stmt, const int column)
{
  const double v = sqlite3_column_double(stmt, column); // unknown ones can be negative
  return v > 0.0 && v < 1e9 ? v : 0.0f;
}

static char *_text(sqlite3_stmt *stmt, const int column)
{
  return g_strdup((const char *)sqlite3_column_text(stmt, column) ?: "");
}

static const char *_own(sqlite3_stmt *stmt, const int column)
{
  // the same tags or names are the same pointer, and stay
  return g_intern_string((const char *)sqlite3_column_text(stmt, column) ?: "");
}

static tt_marks _marks_of(const dt_imgid_t id, const int flags, const int label, const char *tags, const char *version,
                          const int stack)
{
  return (tt_marks){ .id = id, .stars = MIN(5, flags & DT_VIEW_RATINGS_MASK), .label = label,
                     .rejected = (flags & DT_IMAGE_REJECTED) != 0,
                     .removed = (flags & DT_IMAGE_REMOVE) != 0, .tags = tags, .version = version,
                     .stack = stack };
}

static gboolean _same(const tt_marks *a, const tt_marks *b)
{
  return a->stars == b->stars && a->label == b->label && a->rejected == b->rejected
    && a->removed == b->removed && a->tags == b->tags && a->version == b->version
    && a->stack == b->stack;
}

#define UNIX_EPOCH 62135596800 // darktable counts microseconds since the year 1

static int64_t _seconds(sqlite3_stmt *stmt, const int column)
{
  const int64_t time = sqlite3_column_int64(stmt, column);
  return time > 0 ? time / G_TIME_SPAN_SECOND - UNIX_EPOCH : 0;
}

static tt_item _item(sqlite3_stmt *stmt)
{
  const int flags = sqlite3_column_int(stmt, 3);
  tt_item item =
    { .marks = _marks_of(sqlite3_column_int(stmt, 0), flags, sqlite3_column_int(stmt, 14), _own(stmt, 15),
                         _own(stmt, 24), sqlite3_column_int(stmt, 25)),
      .path = g_build_filename((const char *)sqlite3_column_text(stmt, 1),
                               (const char *)sqlite3_column_text(stmt, 2), NULL),
      // by its name: the flags only know .dng files after the first full load
      .raw = pairs_is_raw((const char *)sqlite3_column_text(stmt, 2)),
      .orientation = 1,
      .width = sqlite3_column_int(stmt, 5), .height = sqlite3_column_int(stmt, 6),
      .exposure = _number(stmt, 8), .aperture = _number(stmt, 9), .iso = _number(stmt, 10),
      .focal_length = _number(stmt, 11),
      .taken = _seconds(stmt, 7),
      .camera = _text(stmt, 12), .lens = _text(stmt, 13),
      .maker = _text(stmt, 21), .original = _text(stmt, 22),
      .title = _text(stmt, 16), .description = _text(stmt, 17),
      .imported = _seconds(stmt, 18), .exported = sqlite3_column_int64(stmt, 19) > 0,
      .edited = sqlite3_column_int(stmt, 20) != 0,
      .version = sqlite3_column_int(stmt, 23), .paired = sqlite3_column_int(stmt, 28) != 0 };
  for(int k = 1; k <= 8; k++)
    if((int)dt_image_orientation_to_flip_bits(k) == sqlite3_column_int(stmt, 4)) item.orientation = k;
  place_t place = { "", "", "" };
  const double latitude = sqlite3_column_double(stmt, 26), longitude = sqlite3_column_double(stmt, 27);
  // a device that did not know writes two zeros, or nothing
  if(sqlite3_column_type(stmt, 26) != SQLITE_NULL && sqlite3_column_type(stmt, 27) != SQLITE_NULL && (latitude || longitude))
    place = places_near(latitude, longitude);
  item.place = place.name;
  item.region = place.region;
  item.country = place.country;
  return item;
}

static void _clear_item(tt_item *item)
{
  g_free((void *)item->path);
  g_free((void *)item->camera);
  g_free((void *)item->lens);
  g_free((void *)item->maker);
  g_free((void *)item->original);
  g_free((void *)item->title);
  g_free((void *)item->description);
}

/* ----------------------------------------------------------------- marks */

static tt_marks *_remember(library_t *l, const tt_marks *marks)
{
  tt_marks *own = g_malloc(sizeof(tt_marks));
  *own = *marks;
  g_hash_table_insert(l->marks, GINT_TO_POINTER(marks->id), own);
  return own;
}

/* the photo's marks, or NULL if there is no such photo; with the lock held */
static tt_marks *_marks(library_t *l, const dt_imgid_t id)
{
  tt_marks *marks = g_hash_table_lookup(l->marks, GINT_TO_POINTER(id));
  if(marks) return marks;
  sqlite3_stmt *stmt = _query(ITEM_COLUMNS " WHERE i.id = ?1", id);
  if(stmt && sqlite3_step(stmt) == SQLITE_ROW)
  {
    tt_item item = _item(stmt);
    marks = _remember(l, &item.marks);
    _clear_item(&item);
  }
  sqlite3_finalize(stmt);
  return marks;
}

static gboolean _stored(const tt_marks *marks)
{
  sqlite3_stmt *stmt = _query("SELECT flags, (SELECT TOTAL(1 << color) FROM main.color_labels"
                              " WHERE imgid = ?1), " TAGS_OF("?1") ", " TEXT_OF(VERSION_NAME) ", " STACK_OF("?1")
                              " FROM main.images AS i WHERE id = ?1", marks->id);
  gboolean same = FALSE;
  if(stmt && sqlite3_step(stmt) == SQLITE_ROW)
  {
    const tt_marks found = _marks_of(marks->id, sqlite3_column_int(stmt, 0), marks->label, _own(stmt, 2), _own(stmt, 3),
                                     sqlite3_column_int(stmt, 4));
    same = _same(&found, marks) && sqlite3_column_int(stmt, 1) == (marks->label ? 1 << (marks->label - 1) : 0);
  }
  sqlite3_finalize(stmt);
  return same;
}

static gboolean _has(char **tags, const char *tag)
{
  return tags && g_strv_contains((const char *const *)tags, tag);
}

static void _store_tags(const tt_marks *marks)
{
  sqlite3_stmt *stmt = _query("SELECT " TAGS_OF("?1"), marks->id);
  const char *stored = stmt && sqlite3_step(stmt) == SQLITE_ROW ? _own(stmt, 0) : "";
  sqlite3_finalize(stmt);
  if(stored == marks->tags) return;
  char **old = g_strsplit(stored, "\n", -1), **new = g_strsplit(marks->tags, "\n", -1);
  guint tag;
  for(char **t = old; *t; t++)
    if(!_has(new, *t) && dt_tag_exists(*t, &tag)) dt_tag_detach(tag, marks->id, FALSE, FALSE);
  for(char **t = new; *t; t++)
    if(!_has(old, *t) && dt_tag_new(*t, &tag)) dt_tag_attach(tag, marks->id, FALSE, FALSE);
  g_strfreev(old);
  g_strfreev(new);
}

static void _do_with(const char *sql, const dt_imgid_t id, const char *text)
{
  sqlite3_stmt *stmt = _query(sql, id);
  if(stmt && text) sqlite3_bind_text(stmt, 2, text, -1, SQLITE_STATIC);
  if(stmt) sqlite3_step(stmt);
  sqlite3_finalize(stmt);
}

static void _store_version_name(const tt_marks *marks)
{
  sqlite3_stmt *stmt = _query("SELECT " TEXT_OF(VERSION_NAME) " FROM main.images AS i WHERE id = ?1", marks->id);
  const char *stored = stmt && sqlite3_step(stmt) == SQLITE_ROW ? _own(stmt, 0) : "";
  sqlite3_finalize(stmt);
  if(stored == marks->version) return;
  _do_with("DELETE FROM main.meta_data WHERE id = ?1 AND key = (SELECT key FROM data.meta_data WHERE tagname = '"
           VERSION_NAME "')", marks->id, NULL);
  if(marks->version[0])
    _do_with("INSERT INTO main.meta_data (id, key, value) SELECT ?1, key, ?2 FROM data.meta_data WHERE tagname = '"
             VERSION_NAME "'", marks->id, marks->version);
}

static void _store_stack(const tt_marks *marks)
{
  sqlite3_stmt *known = _query("SELECT " STACK_OF("?1"), marks->id);
  const int stored = known && sqlite3_step(known) == SQLITE_ROW ? sqlite3_column_int(known, 0) : 0;
  sqlite3_finalize(known);
  if(stored == marks->stack) return;
  sqlite3_stmt *stmt = _query(marks->stack ? "INSERT OR REPLACE INTO main.timor_stacks (imgid, stack) VALUES (?1, ?2)"
                                           : "DELETE FROM main.timor_stacks WHERE imgid = ?1", marks->id);
  if(stmt && marks->stack) sqlite3_bind_int(stmt, 2, marks->stack);
  if(stmt) sqlite3_step(stmt);
  sqlite3_finalize(stmt);
}

/* into darktable's database. Goes around its functions for the lighttable,
 * which also write to the screen and to .xmp files. */
static gboolean _store(const tt_marks *marks, const char *name)
{
  dt_image_t *image = dt_image_cache_get(marks->id, 'w');
  if(!image) return FALSE;
  image->flags = (image->flags & ~(MARK_FLAGS | DT_IMAGE_REMOVE)) | marks->stars
    | (marks->rejected ? DT_IMAGE_REJECTED : 0) | (marks->removed ? DT_IMAGE_REMOVE : 0);
  if(name) g_strlcpy(image->filename, name, sizeof(image->filename));
  dt_image_cache_write_release(image, DT_IMAGE_CACHE_RELAXED);
  const int old = dt_colorlabels_get_labels(marks->id);
  for(int k = 0; k < LABELS; k++)
  {
    const gboolean has = (old >> k) & 1, wanted = marks->label == k + 1;
    if(has && !wanted) dt_colorlabels_remove_label(marks->id, k);
    if(wanted && !has) dt_colorlabels_set_label(marks->id, k);
  }
  _store_tags(marks);
  _store_version_name(marks);
  _store_stack(marks);
  return _stored(marks);
}

void library_store_again(library_t *l, const dt_imgid_t id)
{
  pthread_mutex_lock(&l->lock);
  if(g_hash_table_contains(l->marks, GINT_TO_POINTER(id)))
  {
    g_hash_table_add(l->unsaved, GINT_TO_POINTER(id));
    pthread_cond_signal(&l->wake);
  }
  pthread_mutex_unlock(&l->lock);
}

/* put a step's marks in effect; with the lock held */
static tt_marks *_take_step(library_t *l, const _step_t *step, const gboolean forward,
                            int32_t *changed)
{
  tt_marks *result = malloc(step->count * sizeof(tt_marks));
  for(int k = 0; k < step->count; k++)
  {
    result[k] = forward ? step->photos[k].after : step->photos[k].before;
    tt_marks *marks = _marks(l, result[k].id);
    if(marks) *marks = result[k];
    g_hash_table_add(l->unsaved, GINT_TO_POINTER(result[k].id));
  }
  pthread_cond_signal(&l->wake);
  *changed = step->count;
  return result;
}

/* the tags with one more or one less, in order */
static const char *_with_tag(const char *tags, const char *tag, const gboolean on)
{
  char **all = g_strsplit(tags, "\n", -1);
  if(_has(all, tag) == on)
  {
    g_strfreev(all);
    return tags;
  }
  GPtrArray *names = g_ptr_array_new();
  for(char **t = all; *t; t++)
    if(strcmp(*t, tag)) g_ptr_array_add(names, *t);
  if(on)
  {
    guint at = 0; // as the database sorts them
    while(at < names->len && strcmp(g_ptr_array_index(names, at), tag) < 0) at++;
    g_ptr_array_insert(names, at, (char *)tag);
  }
  g_ptr_array_add(names, NULL);
  char *joined = g_strjoinv("\n", (char **)names->pdata);
  const char *result = g_intern_string(joined);
  g_free(joined);
  g_ptr_array_free(names, TRUE);
  g_strfreev(all);
  return result;
}

enum { _TAG_ON = TT_REJECTED + 1, _TAG_OFF, _REMOVED, _NAMED, _STACKED };

/* one more step, which is in effect; with the lock held */
static void _add_step(library_t *l, _step_t *step)
{
  g_ptr_array_set_size(l->steps, l->current); // what was undone cannot come back now
  g_ptr_array_add(l->steps, step);
  l->current++;
}

/* text is the tag or the name, and stacks has one for each photo */
static tt_marks *_change(library_t *l, const int32_t *ids, const int32_t count, const int kind,
                         const int32_t value, const char *text, const int32_t *stacks, int32_t *changed)
{
  _step_t *step = g_malloc(sizeof(_step_t) + count * sizeof(step->photos[0]));
  step->count = 0;
  tt_marks *result = NULL;
  pthread_mutex_lock(&l->lock);
  for(int k = 0; k < count; k++)
  {
    const tt_marks *marks = _marks(l, ids[k]);
    if(!marks) continue;
    tt_marks new = *marks;
    if(kind == TT_STARS) new.stars = value;
    if(kind == TT_LABEL) new.label = value;
    if(kind == TT_REJECTED) new.rejected = value;
    if(kind == _TAG_ON || kind == _TAG_OFF) new.tags = _with_tag(marks->tags, text, kind == _TAG_ON);
    if(kind == _REMOVED) new.removed = TRUE;
    if(kind == _NAMED) new.version = g_intern_string(text);
    if(kind == _STACKED) new.stack = stacks[k];
    if(_same(&new, marks)) continue;
    step->photos[step->count].before = *marks;
    step->photos[step->count++].after = new;
  }
  if(step->count)
  {
    _add_step(l, step);
    result = _take_step(l, step, TRUE, changed);
  }
  else
    g_free(step);
  pthread_mutex_unlock(&l->lock);
  return result;
}

tt_marks *tt_mark(tt_engine *e, const int32_t *ids, const int32_t count, const tt_mark_kind kind,
                  const int32_t value, int32_t *changed)
{
  *changed = 0;
  if(count <= 0 || value < 0 || value > (kind == TT_REJECTED ? 1 : 5)) return NULL;
  return _change(library_of(e), ids, count, kind, value, NULL, NULL, changed);
}

tt_marks *tt_tag(tt_engine *e, const int32_t *ids, const int32_t count, const char *tag,
                 const bool on, int32_t *changed)
{
  *changed = 0;
  if(count <= 0 || !tag[0] || strchr(tag, '\n') || !g_utf8_validate(tag, -1, NULL)
     || !g_ascii_strncasecmp(tag, OWN_TAGS, strlen(OWN_TAGS))) return NULL;
  return _change(library_of(e), ids, count, on ? _TAG_ON : _TAG_OFF, 0, tag, NULL, changed);
}

tt_marks *tt_remove(tt_engine *e, const int32_t *ids, const int32_t count, int32_t *changed)
{
  *changed = 0;
  return count > 0 ? _change(library_of(e), ids, count, _REMOVED, 0, NULL, NULL, changed) : NULL;
}

tt_marks *tt_name_version(tt_engine *e, const int32_t id, const char *name, int32_t *changed)
{
  *changed = 0;
  if(strchr(name, '\n') || !g_utf8_validate(name, -1, NULL)) return NULL;
  return _change(library_of(e), &id, 1, _NAMED, 0, name, NULL, changed);
}

tt_marks *tt_stack(tt_engine *e, const int32_t *ids, const int32_t *stacks, const int32_t count, int32_t *changed)
{
  *changed = 0;
  for(int k = 0; k < count; k++)
    if(stacks[k] < 0) return NULL;
  return count > 0 ? _change(library_of(e), ids, count, _STACKED, 0, NULL, stacks, changed) : NULL;
}

void library_made(library_t *l, const int32_t *ids, const int32_t count,
                  void (*made)(void *context, const tt_item *items, int32_t count), void *context)
{
  GArray *items = g_array_new(FALSE, FALSE, sizeof(tt_item));
  _step_t *step = g_malloc(sizeof(_step_t) + count * sizeof(step->photos[0]));
  step->count = 0;
  pthread_mutex_lock(&l->lock);
  for(int k = 0; k < count; k++)
  {
    const tt_marks *marks = _marks(l, ids[k]);
    sqlite3_stmt *stmt = _query(ITEM_COLUMNS " WHERE i.id = ?1", ids[k]);
    if(marks && !marks->removed && stmt && sqlite3_step(stmt) == SQLITE_ROW)
    {
      const tt_item item = _item(stmt);
      g_array_append_val(items, item);
      // undone they are like removed ones
      step->photos[step->count].before = step->photos[step->count].after = *marks;
      step->photos[step->count++].before.removed = TRUE;
    }
    sqlite3_finalize(stmt);
  }
  if(step->count) _add_step(l, step);
  else g_free(step);
  pthread_mutex_unlock(&l->lock);
  const int32_t all = items->len;
  tt_item *list = (tt_item *)g_array_free(items, FALSE);
  made(context, list, all);
  tt_items_free(list, all);
}

tt_marks *tt_undo(tt_engine *e, int32_t *changed)
{
  library_t *l = library_of(e);
  tt_marks *result = NULL;
  *changed = 0;
  pthread_mutex_lock(&l->lock);
  if(l->current > 0)
    result = _take_step(l, g_ptr_array_index(l->steps, --l->current), FALSE, changed);
  pthread_mutex_unlock(&l->lock);
  return result;
}

tt_marks *tt_redo(tt_engine *e, int32_t *changed)
{
  library_t *l = library_of(e);
  tt_marks *result = NULL;
  *changed = 0;
  pthread_mutex_lock(&l->lock);
  if(l->current < l->steps->len)
    result = _take_step(l, g_ptr_array_index(l->steps, l->current++), TRUE, changed);
  pthread_mutex_unlock(&l->lock);
  return result;
}

/* --------------------------------------------------------------- listing */

tt_item *tt_library(tt_engine *e, int32_t *count)
{
  library_t *l = library_of(e);
  GArray *items = g_array_new(FALSE, FALSE, sizeof(tt_item));
  sqlite3_stmt *stmt = _query(ITEM_COLUMNS " ORDER BY i.id", 0);
  pthread_mutex_lock(&l->lock);
  while(stmt && sqlite3_step(stmt) == SQLITE_ROW)
  {
    tt_item item = _item(stmt);
    const tt_marks *known = g_hash_table_lookup(l->marks, GINT_TO_POINTER(item.marks.id));
    if(known) // may be newer than what is stored
      item.marks = *known;
    else
      _remember(l, &item.marks);
    if(item.marks.removed)
      _clear_item(&item);
    else
      g_array_append_val(items, item);
  }
  pthread_mutex_unlock(&l->lock);
  sqlite3_finalize(stmt);
  *count = items->len;
  return (tt_item *)g_array_free(items, FALSE);
}

void tt_items_free(tt_item *items, const int32_t count)
{
  for(int k = 0; k < count; k++) _clear_item(items + k);
  g_free(items);
}

tt_item *tt_look(const char *path)
{
  camera_facts_t facts;
  if(!camera_facts(path, &facts)) return NULL;
  char maker[64] = "", model[64] = "", alias[64] = "";
  if(facts.model[0])
    dt_imageio_lookup_makermodel(facts.maker, facts.model, maker, sizeof(maker), model, sizeof(model), alias, sizeof(alias));
  char *camera = g_strconcat(maker, " ", model, NULL);
  tt_item *item = g_malloc0(sizeof(tt_item));
  *item = (tt_item){ .marks = { .tags = "", .version = "" }, .path = g_strdup(path),
                     .raw = pairs_is_raw(path), .orientation = 1, .taken = facts.taken,
                     .camera = g_strstrip(camera), .lens = g_strdup(facts.lens), .maker = g_strdup(maker),
                     .original = g_strdup(""), .title = g_strdup(""), .description = g_strdup(""),
                     .place = "", .region = "", .country = "" };
  return item;
}

/* ---------------------------------------------------------------- import */

static gboolean _supported(const char *name)
{
  const char *dot = strrchr(name, '.');
  for(const char **s = dt_supported_extensions; dot && dot != name && *s; s++)
    if(!g_ascii_strcasecmp(dot + 1, *s)) return TRUE;
  return FALSE;
}

gboolean library_loaded(const dt_imgid_t id)
{
  const dt_image_t *image = dt_image_cache_get(id, 'r');
  const gboolean loaded = image && image->load_status == DT_IMAGEIO_OK;
  dt_image_cache_read_release(image);
  return loaded;
}

/* a full decode, for files whose metadata cannot be read */
static gboolean _has_picture(const dt_imgid_t id)
{
  dt_mipmap_buffer_t buffer;
  dt_mipmap_cache_get(&buffer, id, DT_MIPMAP_FULL, DT_MIPMAP_BLOCKING, 'r');
  dt_mipmap_cache_release(&buffer);
  dt_mipmap_cache_evict_at_size(id, DT_MIPMAP_FULL);
  return library_loaded(id);
}

/* Which of these versions went when the last of them was removed; with the lock held.
 * One whose making was undone did not go that way. */
static void _keep_last_removed(library_t *l, GArray *versions)
{
  for(guint k = l->current; k > 0; k--)
  {
    const _step_t *step = g_ptr_array_index(l->steps, k - 1);
    GArray *went = g_array_new(FALSE, FALSE, sizeof(dt_imgid_t));
    for(guint v = 0; v < versions->len; v++)
      for(int p = 0; p < step->count; p++)
        if(step->photos[p].after.id == g_array_index(versions, dt_imgid_t, v)
           && step->photos[p].after.removed && !step->photos[p].before.removed)
          g_array_append_val(went, step->photos[p].after.id);
    if(went->len)
    {
      g_array_set_size(versions, 0);
      g_array_append_vals(versions, went->data, went->len);
    }
    const gboolean found = went->len > 0;
    g_array_free(went, TRUE);
    if(found) return;
  }
  g_array_set_size(versions, 1); // that cannot be
}

/* Bring a photo back that was removed since the start, with the versions that were removed
 * together. Returns whether it was; if one of its versions is still there it was not. */
static gboolean _bring_back(library_t *l, GArray *versions, const GTimeSpan time)
{
  gboolean removed = TRUE;
  pthread_mutex_lock(&l->lock);
  for(guint k = 0; k < versions->len; k++)
  {
    const tt_marks *marks = _marks(l, g_array_index(versions, dt_imgid_t, k));
    removed = removed && marks && marks->removed;
  }
  if(removed) _keep_last_removed(l, versions);
  for(guint k = 0; k < versions->len && removed; k++)
  {
    const dt_imgid_t id = g_array_index(versions, dt_imgid_t, k);
    _marks(l, id)->removed = FALSE;
    g_hash_table_add(l->unsaved, GINT_TO_POINTER(id));
    pthread_cond_signal(&l->wake);
  }
  pthread_mutex_unlock(&l->lock);
  for(guint k = 0; k < versions->len && removed; k++)
  {
    dt_image_t *image = dt_image_cache_get(g_array_index(versions, dt_imgid_t, k), 'w');
    if(!image) continue;
    image->import_timestamp = time;
    dt_image_cache_write_release(image, DT_IMAGE_CACHE_RELAXED);
  }
  return removed;
}

/* the first version that was not removed */
static dt_imgid_t _there(library_t *l, const GArray *versions)
{
  dt_imgid_t id = NO_IMGID;
  pthread_mutex_lock(&l->lock);
  for(guint k = 0; k < versions->len && !dt_is_valid_imgid(id); k++)
  {
    const tt_marks *marks = _marks(l, g_array_index(versions, dt_imgid_t, k));
    if(marks && !marks->removed) id = marks->id;
  }
  pthread_mutex_unlock(&l->lock);
  return id;
}

/* A JPEG or HEIF that was marked before it was one photo with its raw file: the raw file gets what it doesn't
 * have itself. It only stays rejected if both are, because somebody wanted the other one. */
static void _take_marks(library_t *l, const dt_imgid_t picture, const dt_imgid_t raw)
{
  pthread_mutex_lock(&l->lock);
  const tt_marks *from = _marks(l, picture);
  tt_marks *to = _marks(l, raw), new;
  const gboolean differs = from && to;
  if(differs)
  {
    new = *to;
    if(!new.stars) new.stars = from->stars;
    if(!new.label) new.label = from->label;
    if(!new.stack) new.stack = from->stack;
    new.rejected = to->rejected && from->rejected;
    char **tags = g_strsplit(from->tags, "\n", -1);
    for(char **t = tags; *t; t++)
      if(**t) new.tags = _with_tag(new.tags, *t, TRUE);
    g_strfreev(tags);
  }
  const gboolean store = differs && !_same(&new, to);
  if(store) *to = new;
  pthread_mutex_unlock(&l->lock);
  // before the pair is stored, so that nothing is lost if the program is ended in between
  if(store && !_store(&new, NULL)) library_store_again(l, raw);
}

/* Find out whether this JPEG or HEIF is one photo with a raw file that is there. One that has been edited stays
 * a photo of its own, because nobody would see the edits any more. */
static void _pair(library_t *l, const dt_imgid_t picture, const gboolean at_start, const gboolean is_new)
{
  GArray *raws = pairs_others(picture, !at_start); // at the start the database knows what was removed
  const dt_imgid_t raw = !at_start ? _there(l, raws) : raws->len ? g_array_index(raws, dt_imgid_t, 0) : NO_IMGID;
  g_array_free(raws, TRUE);
  const gboolean known = pairs_has(picture);
  if(!dt_is_valid_imgid(raw))
  {
    if(known) pairs_set(picture, FALSE);
  }
  else if(!known && !pairs_is_edited(picture))
  {
    if(!is_new) _take_marks(l, picture, raw);
    pairs_set(picture, TRUE);
  }
}

/* the same for a photo that was just added */
static void _pair_added(library_t *l, const dt_imgid_t id, const char *path)
{
  if(pairs_is_picture(path)) return _pair(l, id, FALSE, TRUE);
  GArray *pictures = pairs_others(id, TRUE);
  for(guint k = 0; k < pictures->len; k++) _pair(l, g_array_index(pictures, dt_imgid_t, k), FALSE, FALSE);
  g_array_free(pictures, TRUE);
}

static void _pair_all(library_t *l)
{
  GArray *pictures = pairs_pictures();
  library_lock_database();
  dt_database_start_transaction(darktable.db); // quicker than one for each
  for(guint k = 0; k < pictures->len; k++) _pair(l, g_array_index(pictures, dt_imgid_t, k), TRUE, FALSE);
  dt_database_release_transaction(darktable.db);
  library_unlock_database();
  g_array_free(pictures, TRUE);
}

/* the versions of a photo that was added, and its JPEG or HEIF, which may have been photos of their own until now */
static GArray *_added(const dt_imgid_t id)
{
  GArray *all = versions_of(id), *pictures = pairs_others(id, TRUE);
  for(guint k = 0; k < pictures->len; k++)
    if(pairs_has(g_array_index(pictures, dt_imgid_t, k))) g_array_append_val(all, g_array_index(pictures, dt_imgid_t, k));
  g_array_free(pictures, TRUE);
  return all;
}

dt_imgid_t library_add(library_t *l, const char *path, GTimeSpan time, gboolean *added,
                       const char **problem)
{
  static pthread_mutex_t one_at_a_time = PTHREAD_MUTEX_INITIALIZER;
  if(added) *added = FALSE;
  if(access(path, R_OK))
  {
    *problem = "the file cannot be read";
    return NO_IMGID;
  }
  if(!_supported(path))
  {
    *problem = "this kind of file is not supported";
    return NO_IMGID;
  }
  pthread_mutex_lock(&one_at_a_time);
  if(!time) time = dt_datetime_now_to_gtimespan();
  GArray *versions = versions_of_file(path);
  dt_imgid_t id = NO_IMGID;
  gboolean is_new = FALSE;
  if(versions->len)
  {
    is_new = _bring_back(l, versions, time);
    id = _there(l, versions);
  }
  else
  {
    gchar *folder = g_path_get_dirname(path);
    dt_film_t film;
    dt_film_init(&film);
    const dt_filmid_t filmid = dt_film_new(&film, folder);
    dt_film_cleanup(&film);
    g_free(folder);
    id = dt_image_import(filmid, path, TRUE, FALSE);
    gboolean metadata = FALSE;
    dt_image_t *image = dt_is_valid_imgid(id) ? dt_image_cache_get(id, 'w') : NULL;
    if(image)
    {
      // darktable takes over ratings that a camera or a program put inside the
      // file, and gives one star to the others
      metadata = image->exif_inited;
      image->flags &= ~MARK_FLAGS;
      image->import_timestamp = time;
      dt_image_cache_write_release(image, DT_IMAGE_CACHE_RELAXED);
      dt_colorlabels_remove_all_labels(id);
    }
    if(!image)
      *problem = "the file is empty or could not be added";
    else if(!metadata && !_has_picture(id))
    {
      dt_image_remove(id); // from the library only
      *problem = "the file is damaged, or not what its name says";
    }
    else
      is_new = TRUE;
    if(*problem) id = NO_IMGID;
  }
  if(is_new && dt_is_valid_imgid(id)) _pair_added(l, id, path);
  if(added) *added = is_new;
  g_array_free(versions, TRUE);
  pthread_mutex_unlock(&one_at_a_time);
  return id;
}

typedef struct _import_t
{
  char *folder;
  GPtrArray *files; // in the order they are added
  GPtrArray *closed; // folders that cannot be read
  guint next;
  GTimeSpan time;
  tt_import_step step;
} _import_t;

bool tt_is_document(const char *name)
{
  static const char *endings[] = { ".photoslibrary", ".migratedphotolibrary", ".aplibrary",
                                   ".photolibrary", ".lrlibrary", ".lrdata", ".lrcat-data",
                                   ".cocatalog", ".cosessiondb", ".app", ".bundle", NULL };
  for(const char **s = endings; *s; s++)
  {
    const size_t length = strlen(name), end = strlen(*s);
    if(length > end && !g_ascii_strcasecmp(name + length - end, *s)) return TRUE;
  }
  return FALSE;
}

typedef struct _entry_t
{
  char *path, *key;
} _entry_t;

static int _by_name(const void *a, const void *b)
{
  return strcmp(((const _entry_t *)a)->key, ((const _entry_t *)b)->key);
}

/* A raw file before its JPEG or HEIF, which then is a part of it from the beginning. Others, such as
 * a PNG, can be between them. */
static void _raws_first(GArray *files)
{
  _entry_t *all = (_entry_t *)files->data;
  for(guint k = 1; k < files->len; k++)
  {
    const _entry_t raw = all[k];
    const char *name = strrchr(raw.path, '/'), *dot = strrchr(raw.path, '.');
    if(!name || !dot || dot < name || !pairs_is_raw(raw.path)) continue;
    // in a sorted list all that begin with the name and a dot are next to each other
    const size_t length = dot + 1 - raw.path;
    guint first = k;
    for(guint at = k; at > 0 && !g_ascii_strncasecmp(all[at - 1].path, raw.path, length); at--)
      if(pairs_is_picture(all[at - 1].path) && pairs_same_name(all[at - 1].path, raw.path)) first = at - 1;
    memmove(all + first + 1, all + first, (k - first) * sizeof(_entry_t));
    all[first] = raw;
  }
}

static gboolean _import_wanted(library_t *l)
{
  pthread_mutex_lock(&l->lock);
  const gboolean wanted = !l->stop_import && !l->end;
  pthread_mutex_unlock(&l->lock);
  return wanted;
}

/* the photos of a folder by name, then those of the folders in it */
static void _find_files(library_t *l, _import_t *import, const char *folder)
{
  GDir *dir = g_dir_open(folder, 0, NULL);
  if(!dir)
  {
    g_ptr_array_add(import->closed, g_strdup(folder));
    return;
  }
  GArray *files = g_array_new(FALSE, FALSE, sizeof(_entry_t));
  GArray *folders = g_array_new(FALSE, FALSE, sizeof(_entry_t));
  for(const char *name = g_dir_read_name(dir); name; name = g_dir_read_name(dir))
  {
    if(name[0] == '.') continue;
    _entry_t entry = { .path = g_build_filename(folder, name, NULL) };
    struct stat info;
    const gboolean known = !lstat(entry.path, &info);
    const gboolean is_folder = known && S_ISDIR(info.st_mode); // links could go in circles
    if(is_folder ? !tt_is_document(name) : known && _supported(name))
    {
      entry.key = g_utf8_collate_key_for_filename(name, -1);
      g_array_append_val(is_folder ? folders : files, entry);
    }
    else
      g_free(entry.path);
  }
  g_dir_close(dir);
  g_array_sort(files, _by_name);
  _raws_first(files);
  g_array_sort(folders, _by_name);
  for(guint k = 0; k < files->len; k++)
  {
    const _entry_t *entry = &g_array_index(files, _entry_t, k);
    g_ptr_array_add(import->files, entry->path);
    g_free(entry->key);
  }
  for(guint k = 0; k < folders->len; k++)
  {
    const _entry_t *entry = &g_array_index(folders, _entry_t, k);
    if(_import_wanted(l)) _find_files(l, import, entry->path);
    g_free(entry->path);
    g_free(entry->key);
  }
  g_array_free(files, TRUE);
  g_array_free(folders, TRUE);
}

static void _tell(library_t *l, _import_t *import)
{
  if(l->callbacks->importing) l->callbacks->importing(l->context, &import->step);
  import->step.item = NULL;
  import->step.problem = import->step.problem_path = NULL;
}

static _import_t *_import_begin(library_t *l, char *folder, const GTimeSpan time)
{
  _import_t *import = g_malloc0(sizeof(_import_t));
  import->folder = folder;
  import->time = time;
  import->files = g_ptr_array_new_with_free_func(g_free);
  import->closed = g_ptr_array_new_with_free_func(g_free);
  import->step.folder = folder;
  // one name for each folder, whichever way it was chosen
  char *real = realpath(folder, NULL);
  _find_files(l, import, real ?: folder);
  free(real);
  import->step.total = import->files->len + import->closed->len;
  _tell(l, import);
  for(guint k = 0; k < import->closed->len; k++)
  {
    import->step.done++;
    import->step.failed++;
    import->step.problem_path = g_ptr_array_index(import->closed, k);
    import->step.problem = "the folder cannot be opened";
    _tell(l, import);
  }
  return import;
}

/* what the library has for a photo; false if there is none, or if this version was removed */
static gboolean _entry(library_t *l, const dt_imgid_t id, tt_item *item)
{
  sqlite3_stmt *stmt = _query(ITEM_COLUMNS " WHERE i.id = ?1", id);
  gboolean there = stmt && sqlite3_step(stmt) == SQLITE_ROW;
  if(there)
  {
    *item = _item(stmt);
    pthread_mutex_lock(&l->lock);
    const tt_marks *marks = _marks(l, id);
    if(marks) item->marks = *marks; // one that was brought back has some
    pthread_mutex_unlock(&l->lock);
    there = !item->marks.removed;
    if(!there) _clear_item(item);
  }
  sqlite3_finalize(stmt);
  return there;
}

/* one more photo is there */
static void _tell_photo(library_t *l, _import_t *import, const dt_imgid_t id, const char *path)
{
  tt_item item;
  if(!_entry(l, id, &item)) return;
  import->step.item = &item;
  if(item.raw && tt_is_cut_off(path))
  {
    import->step.problem = "the end of the file is missing, so a part of the photo may be too";
    import->step.problem_path = path;
  }
  _tell(l, import);
  _clear_item(&item);
}

/* the next photo, or the end; returns the import if there is more to do */
static _import_t *_import_next(library_t *l, _import_t *import)
{
  if(import->next < import->files->len && _import_wanted(l))
  {
    const char *path = g_ptr_array_index(import->files, import->next++);
    gboolean added;
    const char *problem = NULL;
    tt_import_step *step = &import->step;
    const dt_imgid_t id = library_add(l, path, import->time, &added, &problem);
    const gboolean paired = dt_is_valid_imgid(id) && pairs_has(id); // it counts with its raw file
    step->done++;
    step->added += added && !paired;
    step->failed += problem != NULL;
    step->skipped += !added && !problem && !paired;
    step->problem = problem;
    step->problem_path = problem ? path : NULL;
    // one that was brought back can have several versions
    GArray *versions = added ? _added(id) : g_array_new(FALSE, FALSE, sizeof(dt_imgid_t));
    for(guint k = 0; k < versions->len; k++) _tell_photo(l, import, g_array_index(versions, dt_imgid_t, k), path);
    if(!added) _tell(l, import);
    g_array_free(versions, TRUE);
    return import;
  }
  import->step.finished = TRUE;
  _tell(l, import);
  g_ptr_array_free(import->files, TRUE);
  g_ptr_array_free(import->closed, TRUE);
  g_free(import->folder);
  g_free(import);
  return NULL;
}

void tt_import(tt_engine *e, const char *folder)
{
  library_t *l = library_of(e);
  pthread_mutex_lock(&l->lock);
  l->stop_import = FALSE;
  g_queue_push_tail(l->imports, g_strdup(folder));
  pthread_cond_signal(&l->wake);
  pthread_mutex_unlock(&l->lock);
}

void tt_import_stop(tt_engine *e)
{
  library_t *l = library_of(e);
  pthread_mutex_lock(&l->lock);
  l->stop_import = TRUE;
  while(!g_queue_is_empty(l->imports)) g_free(g_queue_pop_head(l->imports));
  pthread_mutex_unlock(&l->lock);
}

/* ------------------------------------------------------------ thumbnails */

void library_set_open(library_t *l, const dt_imgid_t id)
{
  pthread_mutex_lock(&l->lock);
  l->open = id;
  if(!dt_is_valid_imgid(id)) l->rest_until = 0;
  pthread_cond_signal(&l->wake);
  pthread_mutex_unlock(&l->lock);
}

void library_rest(library_t *l)
{
  pthread_mutex_lock(&l->lock);
  l->rest_until = g_get_monotonic_time() + REST_MS * 1000;
  pthread_mutex_unlock(&l->lock);
}

static void _render(library_t *l, const _wish_t *wish)
{
  dt_mipmap_buffer_t buffer;
  const gboolean full = wish->at_least == INT32_MAX;
  const dt_mipmap_size_t size =
    full ? DT_MIPMAP_LDR_MAX : dt_mipmap_cache_get_matching_size(wish->at_least, wish->at_least);
  // The photo's adjustments may be on their way in. The lock covers the whole picture, not only the reading of
  // them: whoever stores a change then throws the photo's old pictures away, and darktable cannot do that with
  // one that is being made, so an outdated picture would stay. A shorter lock does not make storing faster
  // either, as a change has to wait for the graphics chip and not for this
  if(full) bridge_whole_photo(TRUE);
  library_lock_database();
  bridge_large_picture(1);
  dt_mipmap_cache_get(&buffer, wish->id, size, DT_MIPMAP_BLOCKING, 'r');
  bridge_large_picture(-1);
  library_unlock_database();
  if(full) bridge_whole_photo(FALSE);
  tt_thumbnail thumbnail = { .id = wish->id, .full = full };
  if(buffer.buf && buffer.width > 8 && buffer.height > 8) // smaller ones stand for an error
  {
    thumbnail.pixels = buffer.buf;
    thumbnail.width = buffer.width;
    thumbnail.height = buffer.height;
    thumbnail.adobe_rgb = buffer.color_space == DT_COLORSPACE_ADOBERGB;
  }
  if(l->callbacks->thumbnail) l->callbacks->thumbnail(l->context, &thumbnail);
  dt_mipmap_cache_release(&buffer);
  pthread_mutex_lock(&l->lock);
  const gboolean open = wish->id == l->open;
  pthread_mutex_unlock(&l->lock);
  if(!open) dt_mipmap_cache_evict_at_size(wish->id, DT_MIPMAP_FULL);
  if(full) dt_mipmap_cache_evict_at_size(wish->id, size); // the program has its own copy
  library_store_again(l, wish->id);
}

void tt_render_full(tt_engine *e, const int32_t *ids, const int32_t count)
{
  library_t *l = library_of(e);
  pthread_mutex_lock(&l->lock);
  g_queue_clear(l->full);
  for(int k = 0; k < count; k++) g_queue_push_tail(l->full, GINT_TO_POINTER(ids[k]));
  pthread_cond_signal(&l->wake);
  pthread_mutex_unlock(&l->lock);
}

void tt_render_thumbnail(tt_engine *e, const int32_t id, const int32_t at_least)
{
  library_t *l = library_of(e);
  _wish_t *wish = g_malloc(sizeof(_wish_t));
  *wish = (_wish_t){ .id = id, .at_least = at_least };
  pthread_mutex_lock(&l->lock);
  g_queue_push_head(l->wishes, wish);
  pthread_cond_signal(&l->wake);
  pthread_mutex_unlock(&l->lock);
}

/* -------------------------------------------------------------- renaming */

const char *const *tt_photo_endings(void)
{
  return (const char *const *)dt_supported_extensions;
}

bool tt_between(tt_engine *e, void (*work)(void *context), void *context)
{
  library_t *l = library_of(e);
  pthread_mutex_lock(&l->lock);
  const gboolean open = l->running && !l->end;
  if(open)
  {
    _job_t *job = g_malloc(sizeof(_job_t));
    *job = (_job_t){ .work = work, .context = context };
    g_queue_push_tail(l->jobs, job);
    pthread_cond_signal(&l->wake);
  }
  pthread_mutex_unlock(&l->lock);
  return open;
}

/* what the library has for the photo, or NULL if there is no such photo */
static char *_stored_name(const dt_imgid_t id)
{
  sqlite3_stmt *stmt = _query("SELECT filename FROM main.images WHERE id = ?1", id);
  char *name = stmt && sqlite3_step(stmt) == SQLITE_ROW ? _text(stmt, 0) : NULL;
  sqlite3_finalize(stmt);
  return name;
}

static void _set_name(const dt_imgid_t id, const char *name)
{
  dt_image_t *image = dt_image_cache_get(id, 'w');
  if(!image) return;
  g_strlcpy(image->filename, name, sizeof(image->filename));
  dt_image_cache_write_release(image, DT_IMAGE_CACHE_RELAXED);
}

static void _keep_first_name(const dt_imgid_t id, const char *name)
{
  _do_with("INSERT INTO main.meta_data (id, key, value) SELECT ?1, key, ?2 FROM data.meta_data"
           " WHERE tagname = '" FIRST_NAME "' AND NOT EXISTS"
           " (SELECT * FROM main.meta_data AS m WHERE m.id = ?1 AND m.key = data.meta_data.key)", id, name);
}

tt_item *tt_add(tt_engine *e, const char *path, const char *original, const int64_t imported, int32_t *count,
                const char **problem)
{
  library_t *l = library_of(e);
  gboolean added;
  *problem = NULL;
  const dt_imgid_t id = library_add(l, path, (imported + UNIX_EPOCH) * G_TIME_SPAN_SECOND, &added, problem);
  GArray *items = g_array_new(FALSE, FALSE, sizeof(tt_item));
  GArray *versions = dt_is_valid_imgid(id) ? versions_of(id) : g_array_new(FALSE, FALSE, sizeof(dt_imgid_t));
  const guint own = versions->len;
  if(added)
  {
    g_array_free(versions, TRUE);
    versions = _added(id);
  }
  gchar *name = g_path_get_basename(path);
  for(guint k = 0; k < versions->len; k++)
  {
    const dt_imgid_t version = g_array_index(versions, dt_imgid_t, k);
    tt_item item;
    if(k < own && strcmp(name, original)) _keep_first_name(version, original);
    if(added && _entry(l, version, &item)) g_array_append_val(items, item);
  }
  g_free(name);
  g_array_free(versions, TRUE);
  *count = items->len;
  return (tt_item *)g_array_free(items, !items->len);
}

typedef struct _naming_t
{
  dt_imgid_t id;
  char *old;
  const char *new;
} _naming_t;

bool tt_set_names(tt_engine *e, const tt_name *names, const int32_t count)
{
  library_t *l = library_of(e);
  gboolean good = TRUE;
  // a file has its name for all versions of the photo; which these are must be known before one changes
  GArray *all = g_array_new(FALSE, FALSE, sizeof(_naming_t));
  GHashTable *known = g_hash_table_new(NULL, NULL);
  for(int k = 0; k < count; k++)
  {
    good = good && names[k].name[0] && !strchr(names[k].name, '/') && strlen(names[k].name) < DT_MAX_FILENAME_LEN;
    GArray *versions = versions_of(names[k].id);
    for(guint v = 0; v < versions->len; v++)
    {
      const _naming_t n = { .id = g_array_index(versions, dt_imgid_t, v), .new = names[k].name };
      if(g_hash_table_add(known, GINT_TO_POINTER(n.id))) g_array_append_val(all, n);
    }
    g_array_free(versions, TRUE);
  }
  g_hash_table_destroy(known);
  _naming_t *const naming = (_naming_t *)all->data, *const end = naming + all->len;
  for(_naming_t *n = naming; n < end; n++) n->old = _stored_name(n->id);
  if(good)
  {
    library_lock_database();
    dt_database_start_transaction(darktable.db);
    for(const _naming_t *n = naming; n < end; n++)
    {
      if(strcmp(n->old, n->new)) _keep_first_name(n->id, n->old);
      _set_name(n->id, n->new);
    }
    dt_database_release_transaction(darktable.db);
    library_unlock_database();
    // none of darktable's functions tells whether it worked
    for(const _naming_t *n = naming; n < end; n++)
    {
      char *stored = _stored_name(n->id);
      good = good && !g_strcmp0(stored, n->new);
      g_free(stored);
    }
    if(!good)
      for(const _naming_t *n = naming; n < end; n++) _set_name(n->id, n->old);
  }
  if(good)
  {
    pthread_mutex_lock(&l->lock);
    for(const _naming_t *n = naming; n < end; n++)
      g_hash_table_insert(l->names, GINT_TO_POINTER(n->id), (void *)g_intern_string(n->new));
    pthread_mutex_unlock(&l->lock);
  }
  for(_naming_t *n = naming; n < end; n++) g_free(n->old);
  g_array_free(all, TRUE);
  return good;
}

/* ---------------------------------------------------------------- thread */

/* what was removed before this start; only from the database */
static void _forget_removed(void)
{
  GArray *ids = g_array_new(FALSE, FALSE, sizeof(int));
  sqlite3_stmt *stmt = _query("SELECT id FROM main.images WHERE flags & ?1", DT_IMAGE_REMOVE);
  while(stmt && sqlite3_step(stmt) == SQLITE_ROW)
  {
    const int id = sqlite3_column_int(stmt, 0);
    g_array_append_val(ids, id);
  }
  sqlite3_finalize(stmt);
  for(guint k = 0; k < ids->len; k++) dt_image_remove(g_array_index(ids, int, k));
  g_array_free(ids, TRUE);
  sqlite3_exec(_db(), "DELETE FROM main.timor_stacks WHERE imgid NOT IN (SELECT id FROM main.images)", NULL, NULL, NULL);
  pairs_begin();
}

static void *_run(void *data)
{
  library_t *l = data;
  _import_t *import = NULL;
  GTimeSpan import_time = 0; // one for all folders that were chosen together
  pthread_setname_np("timor library");
  pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0);
  _forget_removed();
  pthread_mutex_lock(&l->lock);
  while(!l->end || import || g_hash_table_size(l->unsaved) || !g_queue_is_empty(l->jobs))
  {
    GHashTableIter iter;
    gpointer id;
    const gint64 rest = l->rest_until - g_get_monotonic_time(); // microseconds
    const gboolean pictures = !l->end && (!g_queue_is_empty(l->wishes) || !g_queue_is_empty(l->full));
    g_hash_table_iter_init(&iter, l->unsaved);
    if(g_hash_table_iter_next(&iter, &id, NULL))
    {
      g_hash_table_iter_remove(&iter);
      const tt_marks marks = *_marks(l, GPOINTER_TO_INT(id));
      const char *name = g_hash_table_lookup(l->names, id);
      pthread_mutex_unlock(&l->lock);
      if(!_store(&marks, name) && l->callbacks->unsaved) l->callbacks->unsaved(l->context, marks.id);
    }
    else if(!g_queue_is_empty(l->jobs))
    {
      _job_t *job = g_queue_pop_head(l->jobs);
      pthread_mutex_unlock(&l->lock);
      job->work(job->context);
      g_free(job);
    }
    else if(!import && !l->end && !g_queue_is_empty(l->imports))
    {
      char *folder = g_queue_pop_head(l->imports);
      pthread_mutex_unlock(&l->lock);
      if(!import_time) import_time = dt_datetime_now_to_gtimespan();
      import = _import_begin(l, folder, import_time);
    }
    else if(pictures && rest <= 0 && !g_queue_is_empty(l->wishes))
    {
      _wish_t *wish = g_queue_pop_head(l->wishes);
      pthread_mutex_unlock(&l->lock);
      _render(l, wish);
      g_free(wish);
    }
    else if(pictures && rest <= 0)
    {
      const _wish_t wish = { .id = GPOINTER_TO_INT(g_queue_pop_head(l->full)), .at_least = INT32_MAX };
      pthread_mutex_unlock(&l->lock);
      _render(l, &wish);
    }
    else if(import)
    {
      pthread_mutex_unlock(&l->lock);
      import = _import_next(l, import);
    }
    else if(pictures)
    {
      const struct timespec time = { .tv_sec = rest / 1000000, .tv_nsec = rest % 1000000 * 1000 };
      pthread_cond_timedwait_relative_np(&l->wake, &l->lock, &time);
      continue;
    }
    else
    {
      l->busy = FALSE;
      import_time = 0;
      pthread_cond_broadcast(&l->idle);
      pthread_cond_wait(&l->wake, &l->lock);
      l->busy = TRUE;
      continue;
    }
    pthread_mutex_lock(&l->lock);
  }
  l->busy = FALSE;
  pthread_cond_broadcast(&l->idle);
  pthread_mutex_unlock(&l->lock);
  return NULL;
}

library_t *library_new(const tt_callbacks *callbacks, void *context)
{
  library_t *l = g_malloc0(sizeof(library_t));
  l->callbacks = callbacks;
  l->context = context;
  pthread_mutex_init(&l->lock, NULL);
  pthread_cond_init(&l->wake, NULL);
  pthread_cond_init(&l->idle, NULL);
  l->marks = g_hash_table_new_full(NULL, NULL, NULL, g_free);
  l->unsaved = g_hash_table_new(NULL, NULL);
  l->names = g_hash_table_new(NULL, NULL);
  l->steps = g_ptr_array_new_with_free_func(g_free);
  l->jobs = g_queue_new();
  l->imports = g_queue_new();
  l->wishes = g_queue_new();
  l->full = g_queue_new();
  return l;
}

void library_free(library_t *l)
{
  g_hash_table_destroy(l->marks);
  g_hash_table_destroy(l->unsaved);
  g_hash_table_destroy(l->names);
  g_ptr_array_free(l->steps, TRUE);
  g_queue_free_full(l->jobs, g_free);
  g_queue_free_full(l->imports, g_free);
  g_queue_free_full(l->wishes, g_free);
  g_queue_free(l->full);
  pthread_mutex_destroy(&l->lock);
  pthread_cond_destroy(&l->wake);
  pthread_cond_destroy(&l->idle);
  g_free(l);
}

const char *library_begin(library_t *l)
{
  if(dt_image_get_xmp_mode() != DT_WRITE_XMP_NEVER || !dt_image_ignore_sidecars())
    return "Edits by other programs would be used, so the library stays closed.";
  // darktable's own setting can lose the whole library if the program is ended
  // while it writes. data holds the names of the tags.
  sqlite3_exec(_db(), "PRAGMA main.journal_mode = WAL; PRAGMA main.synchronous = NORMAL;"
                      "PRAGMA data.journal_mode = WAL; PRAGMA data.synchronous = NORMAL",
               NULL, NULL, NULL);
  if(sqlite3_exec(_db(), "CREATE TABLE IF NOT EXISTS main.timor_stacks (imgid INTEGER PRIMARY KEY, stack INTEGER NOT NULL)",
                  NULL, NULL, NULL) != SQLITE_OK)
    return "The library can’t be changed. Is the disk full?";
  if(!pairs_begin()) return "The library can’t be changed. Is the disk full?";
  looks_correct_half();
  looks_correct_unchanged();
  looks_correct_areas();
  looks_correct_first();
  looks_correct_light();
  _pair_all(l);
  l->busy = l->running = TRUE;
  dt_pthread_create(&l->thread, _run, l);
  return NULL;
}

void library_end(library_t *l)
{
  if(!l->running) return;
  pthread_mutex_lock(&l->lock);
  l->end = TRUE;
  pthread_cond_signal(&l->wake);
  pthread_mutex_unlock(&l->lock);
  pthread_join(l->thread, NULL);
  l->running = FALSE;
}

void library_wait(library_t *l)
{
  pthread_mutex_lock(&l->lock);
  while(l->running && (l->busy || g_hash_table_size(l->unsaved) || !g_queue_is_empty(l->jobs)
                       || !g_queue_is_empty(l->imports)
                       || !g_queue_is_empty(l->wishes) || !g_queue_is_empty(l->full)) && !l->end)
    pthread_cond_wait(&l->idle, &l->lock);
  pthread_mutex_unlock(&l->lock);
}
