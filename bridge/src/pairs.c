/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

#include "pairs.h"

#include "common/darktable.h"
#include "common/database.h"
#include "common/datetime.h"
#include "imageio/imageio_common.h"

#include <sqlite3.h>

static sqlite3 *_db(void)
{
  return dt_database_get(darktable.db);
}

gboolean pairs_is_raw(const char *name)
{
  const char *ending = strrchr(name, '.');
  const int kind = ending ? dt_imageio_get_type_from_extension(ending) : 0;
  return !(kind & (DT_IMAGE_LDR | DT_IMAGE_HDR));
}

gboolean pairs_is_picture(const char *name)
{
  const char *ending = strrchr(name, '.');
  return ending && (!g_ascii_strcasecmp(ending, ".hif") || !g_ascii_strcasecmp(ending, ".heic") || !g_ascii_strcasecmp(ending, ".heif")
                    || !g_ascii_strcasecmp(ending, ".jpg") || !g_ascii_strcasecmp(ending, ".jpeg"));
}

gboolean pairs_same_name(const char *a, const char *b)
{
  const char *one = strrchr(a, '.'), *other = strrchr(b, '.');
  return one && other && one - a == other - b && !strncmp(a, b, one - a);
}

gboolean pairs_begin(void)
{
  return sqlite3_exec(_db(), "CREATE TABLE IF NOT EXISTS main.timor_pairs (imgid INTEGER PRIMARY KEY);"
                             "DELETE FROM main.timor_pairs WHERE imgid NOT IN (SELECT id FROM main.images)",
                      NULL, NULL, NULL) == SQLITE_OK;
}

GArray *pairs_pictures(void)
{
  GArray *ids = g_array_new(FALSE, FALSE, sizeof(dt_imgid_t));
  sqlite3_stmt *stmt = NULL;
  sqlite3_prepare_v2(_db(), "SELECT id FROM main.images WHERE filename LIKE '%.hif' OR filename LIKE '%.heic'"
                            " OR filename LIKE '%.heif' OR filename LIKE '%.jpg' OR filename LIKE '%.jpeg' ORDER BY id", -1, &stmt, NULL);
  while(stmt && sqlite3_step(stmt) == SQLITE_ROW)
  {
    const dt_imgid_t id = sqlite3_column_int(stmt, 0);
    g_array_append_val(ids, id);
  }
  sqlite3_finalize(stmt);
  return ids;
}

GArray *pairs_others(const dt_imgid_t id, const gboolean removed)
{
  GArray *ids = g_array_new(FALSE, FALSE, sizeof(dt_imgid_t));
  sqlite3_stmt *stmt = NULL;
  char *name = NULL;
  int film = 0;
  int64_t taken = 0;
  if(sqlite3_prepare_v2(_db(), "SELECT filename, film_id, datetime_taken FROM main.images WHERE id = ?1", -1, &stmt, NULL) == SQLITE_OK)
  {
    sqlite3_bind_int(stmt, 1, id);
    if(sqlite3_step(stmt) == SQLITE_ROW)
    {
      name = g_strdup((const char *)sqlite3_column_text(stmt, 0));
      film = sqlite3_column_int(stmt, 1);
      taken = sqlite3_column_int64(stmt, 2);
    }
  }
  sqlite3_finalize(stmt);
  const char *dot = name ? strrchr(name, '.') : NULL;
  const gboolean is_picture = dot && pairs_is_picture(name);
  if(!dot || (!is_picture && !pairs_is_raw(name)))
  {
    g_free(name);
    return ids;
  }
  // all that begin with the name and a dot, which the index finds: a slash comes right after a dot
  char *from = g_strndup(name, dot + 1 - name), *to = g_strdup(from);
  to[strlen(to) - 1] = '/';
  stmt = NULL;
  if(sqlite3_prepare_v2(_db(), "SELECT id, filename, datetime_taken FROM main.images WHERE filename > ?1 AND filename < ?2"
                               " AND film_id = ?3 AND (?4 OR NOT flags & ?5) ORDER BY version, id", -1, &stmt, NULL) == SQLITE_OK)
  {
    sqlite3_bind_text(stmt, 1, from, -1, SQLITE_STATIC);
    sqlite3_bind_text(stmt, 2, to, -1, SQLITE_STATIC);
    sqlite3_bind_int(stmt, 3, film);
    sqlite3_bind_int(stmt, 4, removed);
    sqlite3_bind_int(stmt, 5, DT_IMAGE_REMOVE);
    while(sqlite3_step(stmt) == SQLITE_ROW)
    {
      const dt_imgid_t other = sqlite3_column_int(stmt, 0);
      const char *other_name = (const char *)sqlite3_column_text(stmt, 1);
      const int64_t time = sqlite3_column_int64(stmt, 2);
      // not every file tells its time
      const gboolean same_time = taken <= 0 || time <= 0 || ABS(taken - time) <= 2 * G_TIME_SPAN_SECOND;
      if(same_time && pairs_same_name(name, other_name) && (is_picture ? pairs_is_raw(other_name) : pairs_is_picture(other_name)))
        g_array_append_val(ids, other);
    }
  }
  sqlite3_finalize(stmt);
  g_free(from);
  g_free(to);
  g_free(name);
  return ids;
}

static gboolean _is_true(const char *sql, const dt_imgid_t id)
{
  sqlite3_stmt *stmt = NULL;
  gboolean result = FALSE;
  if(sqlite3_prepare_v2(_db(), sql, -1, &stmt, NULL) == SQLITE_OK)
  {
    sqlite3_bind_int(stmt, 1, id);
    result = sqlite3_step(stmt) == SQLITE_ROW && sqlite3_column_int(stmt, 0);
  }
  sqlite3_finalize(stmt);
  return result;
}

gboolean pairs_is_edited(const dt_imgid_t id)
{
  return _is_true("SELECT current_hash IS NOT basic_hash AND current_hash IS NOT auto_hash FROM main.history_hash WHERE imgid = ?1", id);
}

gboolean pairs_has(const dt_imgid_t picture)
{
  return _is_true("SELECT COUNT(*) FROM main.timor_pairs WHERE imgid = ?1", picture);
}

gboolean pairs_set(const dt_imgid_t picture, const gboolean paired)
{
  sqlite3_stmt *stmt = NULL;
  gboolean good = sqlite3_prepare_v2(_db(), paired ? "INSERT OR IGNORE INTO main.timor_pairs (imgid) VALUES (?1)"
                                                   : "DELETE FROM main.timor_pairs WHERE imgid = ?1", -1, &stmt, NULL) == SQLITE_OK;
  if(good)
  {
    sqlite3_bind_int(stmt, 1, picture);
    good = sqlite3_step(stmt) == SQLITE_DONE;
  }
  sqlite3_finalize(stmt);
  return good;
}
