/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

#include "versions.h"
#include "deliver.h"
#include "library.h"

#include "common/darktable.h"
#include "common/database.h"

#include <sqlite3.h>

static sqlite3 *_db(void)
{
  return dt_database_get(darktable.db);
}

static GArray *_ids(sqlite3_stmt *stmt)
{
  GArray *ids = g_array_new(FALSE, FALSE, sizeof(dt_imgid_t));
  while(stmt && sqlite3_step(stmt) == SQLITE_ROW)
  {
    const dt_imgid_t id = sqlite3_column_int(stmt, 0);
    g_array_append_val(ids, id);
  }
  sqlite3_finalize(stmt);
  return ids;
}

GArray *versions_of(const dt_imgid_t id)
{
  sqlite3_stmt *stmt = NULL;
  if(sqlite3_prepare_v2(_db(), "SELECT o.id FROM main.images AS i JOIN main.images AS o ON o.film_id = i.film_id"
                               " AND o.filename = i.filename WHERE i.id = ?1 ORDER BY o.version, o.id", -1, &stmt, NULL) == SQLITE_OK)
    sqlite3_bind_int(stmt, 1, id);
  return _ids(stmt);
}

GArray *versions_of_file(const char *path)
{
  gchar *folder = g_path_get_dirname(path), *name = g_path_get_basename(path);
  sqlite3_stmt *stmt = NULL;
  if(sqlite3_prepare_v2(_db(), "SELECT i.id FROM main.images AS i JOIN main.film_rolls AS r ON r.id = i.film_id"
                               " WHERE r.folder = ?1 AND i.filename = ?2 ORDER BY i.version, i.id", -1, &stmt, NULL) == SQLITE_OK)
  {
    sqlite3_bind_text(stmt, 1, folder, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 2, name, -1, SQLITE_TRANSIENT);
  }
  g_free(folder);
  g_free(name);
  return _ids(stmt);
}

/* ---------------------------------------------------------------- copying */

/* What a photo has in each table, and which column has its number. */
static const struct { const char *table, *number, *but; } HAS[] = {
  { "color_labels", "imgid", NULL },
  // the name of a version is only its own
  { "meta_data", "id", "key IS NOT (SELECT key FROM data.meta_data WHERE tagname = 'Xmp.darktable.version_name')" },
  { "tagged_images", "imgid", "tagid NOT IN (SELECT id FROM data.tags WHERE name IN ('darktable|changed', 'darktable|exported'))" },
  { "history", "imgid", NULL },
  { "masks_history", "imgid", NULL },
  { "module_order", "imgid", NULL },
  { "history_hash", "imgid", NULL },
  { "timor_edits", "imgid", NULL },
  { "timor_areas", "imgid", NULL },
  { "timor_again", "imgid", NULL },
  { "timor_stacks", "imgid", NULL }, // a version stays with its photo
};

/* Copy a photo's rows. Columns with other values than the photo's are in instead, as name and value
 * in turns. A table that is not there has nothing to copy. */
static gboolean _copy(const char *table, const char *number, const char *but, const char *const *instead,
                      const dt_imgid_t from, const dt_imgid_t to)
{
  char *all = g_strdup_printf("SELECT * FROM main.%s LIMIT 0", table);
  sqlite3_stmt *stmt = NULL;
  const gboolean there = sqlite3_prepare_v2(_db(), all, -1, &stmt, NULL) == SQLITE_OK;
  g_free(all);
  if(!there) return TRUE;
  GString *names = g_string_new(NULL), *values = g_string_new(NULL);
  for(int k = 0; k < sqlite3_column_count(stmt); k++)
  {
    const char *name = sqlite3_column_name(stmt, k), *value = name;
    if(!strcmp(name, number)) value = dt_is_valid_imgid(to) ? "?2" : "NULL";
    for(const char *const *i = instead; i && *i; i += 2)
      if(!strcmp(name, i[0])) value = i[1];
    g_string_append_printf(names, "%s%s", k ? ", " : "", name);
    g_string_append_printf(values, "%s%s", k ? ", " : "", value);
  }
  sqlite3_finalize(stmt);
  char *sql = g_strdup_printf("INSERT INTO main.%s (%s) SELECT %s FROM main.%s WHERE %s = ?1 AND %s", table, names->str,
                              values->str, table, number, but ? but : "1");
  stmt = NULL;
  gboolean good = sqlite3_prepare_v2(_db(), sql, -1, &stmt, NULL) == SQLITE_OK;
  if(good)
  {
    sqlite3_bind_int(stmt, 1, from);
    if(dt_is_valid_imgid(to)) sqlite3_bind_int(stmt, 2, to);
    good = sqlite3_step(stmt) == SQLITE_DONE;
  }
  sqlite3_finalize(stmt);
  g_free(sql);
  g_string_free(names, TRUE);
  g_string_free(values, TRUE);
  return good;
}

/* Another entry with the photo's file, or NO_IMGID. darktable has a function for it, but that one goes by
 * the .xmp files in the folder, reads what the other thread has open, and does not tell what went wrong. */
static dt_imgid_t _copy_photo(const dt_imgid_t from)
{
  // darktable counts the versions of a file from 0, and all of them know the highest number
#define OF_FILE "FROM main.images AS o WHERE o.film_id = main.images.film_id AND o.filename = main.images.filename"
  static const char *const instead[] = {
    "version", "(SELECT MAX(o.version) + 1 " OF_FILE ")", "max_version", "(SELECT MAX(o.version) + 1 " OF_FILE ")",
    "export_timestamp", "-1", "print_timestamp", "-1", "change_timestamp", "-1", NULL };
  library_lock_database();
  dt_database_start_transaction(darktable.db); // the other thread may be loading a photo
  gboolean good = sqlite3_exec(_db(), "SAVEPOINT timor_version", NULL, NULL, NULL) == SQLITE_OK;
  good = good && _copy("images", "id", NULL, instead, from, NO_IMGID) && sqlite3_changes(_db()) == 1;
  const dt_imgid_t to = good ? sqlite3_last_insert_rowid(_db()) : NO_IMGID;
  for(size_t k = 0; k < G_N_ELEMENTS(HAS) && good; k++) good = _copy(HAS[k].table, HAS[k].number, HAS[k].but, NULL, from, to);
  sqlite3_stmt *stmt = NULL;
  good = good && sqlite3_prepare_v2(_db(), "UPDATE main.images SET max_version = (SELECT version FROM main.images WHERE id = ?1)"
                                           " WHERE id IN (SELECT o.id FROM main.images AS i JOIN main.images AS o"
                                           " ON o.film_id = i.film_id AND o.filename = i.filename WHERE i.id = ?1)",
                                    -1, &stmt, NULL) == SQLITE_OK;
  if(good)
  {
    sqlite3_bind_int(stmt, 1, to);
    good = sqlite3_step(stmt) == SQLITE_DONE;
  }
  sqlite3_finalize(stmt);
  if(!good) sqlite3_exec(_db(), "ROLLBACK TO timor_version", NULL, NULL, NULL);
  good = sqlite3_exec(_db(), "RELEASE timor_version", NULL, NULL, NULL) == SQLITE_OK && good;
  dt_database_release_transaction(darktable.db);
  library_unlock_database();
  return good ? to : NO_IMGID;
}

/* ----------------------------------------------------------------- making */

typedef struct _making_t
{
  tt_engine *engine;
  int32_t *ids, count;
  void (*made)(void *context, const tt_item *items, int32_t count);
  void *context;
} _making_t;

static void _free(_making_t *m)
{
  g_free(m->ids);
  g_free(m);
}

/* on the library's thread, after the marks are stored */
static void _make(void *context)
{
  _making_t *m = context;
  int32_t count = 0;
  for(int k = 0; k < m->count; k++)
  {
    const dt_imgid_t id = _copy_photo(m->ids[k]);
    if(dt_is_valid_imgid(id)) m->ids[count++] = id;
  }
  library_made(library_of(m->engine), m->ids, count, m->made, m->context);
  _free(m);
}

/* on the engine's: the open photo's last changes belong to the copy too */
static void _store_and_make(void *context)
{
  _making_t *m = context;
  engine_write_history(m->engine);
  if(tt_between(m->engine, _make, m)) return;
  m->made(m->context, NULL, 0);
  _free(m);
}

bool tt_new_versions(tt_engine *e, const int32_t *ids, const int32_t count,
                     void (*made)(void *context, const tt_item *items, int32_t count), void *context)
{
  _making_t *m = g_malloc(sizeof(_making_t));
  *m = (_making_t){ .engine = e, .ids = g_malloc(sizeof(int32_t) * MAX(count, 1)), .count = count, .made = made, .context = context };
  if(count > 0) memcpy(m->ids, ids, sizeof(int32_t) * count);
  if(engine_between(e, _store_and_make, m)) return true;
  _free(m);
  return false;
}
