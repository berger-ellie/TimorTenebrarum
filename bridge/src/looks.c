/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

#include "looks.h"
#include "adjust.h"
#include "areas.h"
#include "library.h"

#include "common/darktable.h"
#include "common/database.h"

#include <sqlite3.h>

static const char *TABLES[] = { "history", "masks_history", "module_order", "history_hash", "timor_edits" };

static sqlite3 *_db(void)
{
  return dt_database_get(darktable.db);
}

/* ?1, ?2 and ?3 are the numbers, as far as the text has them */
static gboolean _do(const char *sql, const int a, const int b, const int c)
{
  sqlite3_stmt *stmt = NULL;
  if(sqlite3_prepare_v2(_db(), sql, -1, &stmt, NULL) != SQLITE_OK) return FALSE;
  const int numbers[] = { a, b, c };
  for(int k = 0; k < sqlite3_bind_parameter_count(stmt); k++) sqlite3_bind_int(stmt, k + 1, numbers[k]);
  const gboolean good = sqlite3_step(stmt) == SQLITE_DONE;
  sqlite3_finalize(stmt);
  return good;
}

static gboolean _do_for(const char *format, const char *table, const int a, const int b, const int c)
{
  // the columns by name, as the copies have two more
  static char *columns[G_N_ELEMENTS(TABLES)];
  size_t t = 0;
  while(strcmp(TABLES[t], table)) t++;
  if(!columns[t])
  {
    char *all = g_strdup_printf("SELECT * FROM main.%s LIMIT 0", table);
    sqlite3_stmt *stmt = NULL;
    GString *names = g_string_new(NULL);
    if(sqlite3_prepare_v2(_db(), all, -1, &stmt, NULL) == SQLITE_OK)
      for(int k = 0; k < sqlite3_column_count(stmt); k++)
        g_string_append_printf(names, "%s%s", k ? ", " : "", sqlite3_column_name(stmt, k));
    sqlite3_finalize(stmt);
    g_free(all);
    columns[t] = g_string_free(names, FALSE);
  }
  // T is the table, and C its columns
  GString *sql = g_string_new(NULL);
  for(const char *p = format; *p; p++)
    if(*p == '$') g_string_append(sql, *++p == 'T' ? table : columns[t]);
    else g_string_append_c(sql, *p);
  const gboolean good = _do(sql->str, a, b, c);
  g_string_free(sql, TRUE);
  return good;
}

static void _begin(void)
{
  static gboolean done;
  if(done) return;
  done = TRUE;
  adjust_begin_library();
  for(size_t t = 0; t < G_N_ELEMENTS(TABLES); t++)
  {
    _do_for("CREATE TABLE memory.kept_$T AS SELECT 0 AS step, 0 AS after, $C FROM main.$T LIMIT 0", TABLES[t], 0, 0, 0);
    _do_for("CREATE INDEX memory.kept_$T_index ON kept_$T (step, after, imgid)", TABLES[t], 0, 0, 0);
  }
  _do("CREATE TABLE memory.kept_photos (step INTEGER, after INTEGER, imgid INTEGER, history_end INTEGER)", 0, 0, 0);
}

gboolean looks_keep(const int step, const gboolean after, const dt_imgid_t id)
{
  _begin();
  library_lock_database();
  gboolean good = _do("INSERT INTO memory.kept_photos SELECT ?1, ?2, id, history_end FROM main.images WHERE id = ?3", step, after, id);
  for(size_t t = 0; t < G_N_ELEMENTS(TABLES) && good; t++)
    good = _do_for("INSERT INTO memory.kept_$T SELECT ?1, ?2, $C FROM main.$T WHERE imgid = ?3", TABLES[t], step, after, id);
  library_unlock_database();
  return good;
}

#define THESE "(SELECT imgid FROM memory.kept_photos WHERE step = ?1 AND after = ?2 AND imgid <> ?3)"
gboolean looks_restore(const int step, const gboolean after, const dt_imgid_t but)
{
  _begin();
  library_lock_database();
  // not darktable's own way to do it, as that does not tell whether it worked
  gboolean good = _do("SAVEPOINT timor_looks", 0, 0, 0);
  for(size_t t = 0; t < G_N_ELEMENTS(TABLES) && good; t++)
    good = _do_for("DELETE FROM main.$T WHERE imgid IN " THESE, TABLES[t], step, after, but)
      && _do_for("INSERT INTO main.$T ($C) SELECT $C FROM memory.kept_$T"
                 " WHERE step = ?1 AND after = ?2 AND imgid <> ?3 AND imgid IN (SELECT id FROM main.images)",
                 TABLES[t], step, after, but);
  good = good && _do("UPDATE main.images SET history_end = (SELECT k.history_end FROM memory.kept_photos AS k"
                     " WHERE k.step = ?1 AND k.after = ?2 AND k.imgid = main.images.id) WHERE id IN " THESE, step, after, but);
  if(!good) _do("ROLLBACK TO timor_looks", 0, 0, 0);
  good = _do("RELEASE timor_looks", 0, 0, 0) && good;
  library_unlock_database();
  return good;
}

void looks_forget(const int step)
{
  _begin();
  for(size_t t = 0; t < G_N_ELEMENTS(TABLES); t++) _do_for("DELETE FROM memory.kept_$T WHERE step = ?1", TABLES[t], step, 0, 0);
  _do("DELETE FROM memory.kept_photos WHERE step = ?1", step, 0, 0);
}

dt_imgid_t *looks_photos(const int step, const gboolean after, int *count)
{
  _begin();
  GArray *all = g_array_new(FALSE, FALSE, sizeof(dt_imgid_t));
  sqlite3_stmt *stmt = NULL;
  if(sqlite3_prepare_v2(_db(), "SELECT imgid FROM memory.kept_photos WHERE step = ?1 AND after = ?2"
                               " AND imgid IN (SELECT id FROM main.images)", -1, &stmt, NULL) == SQLITE_OK)
  {
    sqlite3_bind_int(stmt, 1, step);
    sqlite3_bind_int(stmt, 2, after);
    while(sqlite3_step(stmt) == SQLITE_ROW)
    {
      const dt_imgid_t id = sqlite3_column_int(stmt, 0);
      g_array_append_val(all, id);
    }
  }
  sqlite3_finalize(stmt);
  *count = all->len;
  return (dt_imgid_t *)g_array_free(all, FALSE);
}

char *looks_kept(const int step, const gboolean after, const dt_imgid_t id)
{
  _begin();
  char *look = NULL;
  sqlite3_stmt *stmt = NULL;
  if(sqlite3_prepare_v2(_db(), "SELECT controls FROM memory.kept_photos AS p LEFT JOIN memory.kept_timor_edits AS k"
                               " ON k.step = p.step AND k.after = p.after AND k.imgid = p.imgid"
                               " WHERE p.step = ?1 AND p.after = ?2 AND p.imgid = ?3", -1, &stmt, NULL) == SQLITE_OK)
  {
    sqlite3_bind_int(stmt, 1, step);
    sqlite3_bind_int(stmt, 2, after);
    sqlite3_bind_int(stmt, 3, id);
    if(sqlite3_step(stmt) == SQLITE_ROW)
    {
      const char *text = (const char *)sqlite3_column_text(stmt, 0);
      look = g_strdup(text ? text : "");
    }
  }
  sqlite3_finalize(stmt);
  return look;
}

#define CHANGED "current_hash IS NOT basic_hash AND current_hash IS NOT auto_hash"

gboolean looks_edited(const dt_imgid_t id)
{
  sqlite3_stmt *stmt = NULL;
  gboolean edited = FALSE;
  if(sqlite3_prepare_v2(_db(), "SELECT " CHANGED " FROM main.history_hash WHERE imgid = ?1", -1, &stmt, NULL) == SQLITE_OK)
  {
    sqlite3_bind_int(stmt, 1, id);
    edited = sqlite3_step(stmt) == SQLITE_ROW && sqlite3_column_int(stmt, 0);
  }
  sqlite3_finalize(stmt);
  return edited;
}

void looks_correct_unchanged(void)
{
  adjust_begin_library();
  _do("CREATE TABLE IF NOT EXISTS main.timor_done (what TEXT PRIMARY KEY)", 0, 0, 0);
  gboolean good = _do("SAVEPOINT timor_lenses", 0, 0, 0);
  _do("INSERT OR IGNORE INTO main.timor_done VALUES ('lenses')", 0, 0, 0);
  if(good && sqlite3_changes(_db()))
  {
    // they are as if nobody had ever opened them
    good = _do("CREATE TABLE memory.unchanged AS SELECT id FROM main.images WHERE flags & ?1 AND flags & ?2"
               " AND id NOT IN (SELECT imgid FROM main.timor_edits)"
               " AND id NOT IN (SELECT imgid FROM main.history_hash WHERE " CHANGED ")", DT_IMAGE_AUTO_PRESETS_APPLIED, DT_IMAGE_RAW, 0);
    for(size_t t = 0; t < G_N_ELEMENTS(TABLES) && good; t++)
      good = _do_for("DELETE FROM main.$T WHERE imgid IN (SELECT id FROM memory.unchanged)", TABLES[t], 0, 0, 0);
    good = good && _do("UPDATE main.images SET history_end = 0, flags = flags & ~?1 WHERE id IN (SELECT id FROM memory.unchanged)",
                       DT_IMAGE_AUTO_PRESETS_APPLIED, 0, 0);
    if(!good) _do("ROLLBACK TO timor_lenses", 0, 0, 0); // and the next start tries again
  }
  _do("RELEASE timor_lenses", 0, 0, 0);
  _do("DROP TABLE IF EXISTS memory.unchanged", 0, 0, 0);
}

void looks_correct_half(void)
{
  adjust_begin_library();
  _do("CREATE TABLE IF NOT EXISTS main.timor_done (what TEXT PRIMARY KEY)", 0, 0, 0);
  gboolean good = _do("SAVEPOINT timor_half", 0, 0, 0);
  _do("INSERT OR IGNORE INTO main.timor_done VALUES ('half')", 0, 0, 0);
  if(good && sqlite3_changes(_db()))
  {
    // the end is missing: some of all entries, or the last of the engine's own if the photo was stored again since
    good = _do("CREATE TABLE memory.half AS SELECT id FROM main.images AS i WHERE flags & ?1"
               " AND (history_end <> (SELECT COUNT(operation) FROM main.history AS h WHERE h.imgid = i.id)"
               "   OR NOT EXISTS (SELECT 1 FROM main.history AS h WHERE h.imgid = i.id AND multi_priority = 0"
               "                  AND operation = CASE WHEN flags & ?2 THEN 'sigmoid' ELSE 'flip' END"
               "                  AND num < IFNULL((SELECT basis FROM main.timor_edits AS e WHERE e.imgid = i.id), 1000000)))",
               DT_IMAGE_AUTO_PRESETS_APPLIED, DT_IMAGE_RAW, 0)
      // for adjust_begin(): how many entries of its own the engine had, if there was no lens correction among them
      && _do("UPDATE main.timor_edits SET basis = CASE WHEN EXISTS (SELECT 1 FROM main.history AS h"
             " WHERE h.imgid = timor_edits.imgid AND operation = 'lens') THEN 1000000 ELSE -1 - basis END"
             " WHERE basis >= 0 AND imgid IN (SELECT id FROM memory.half)", 0, 0, 0)
      && _do("CREATE TABLE IF NOT EXISTS main.timor_again (imgid INTEGER PRIMARY KEY)", 0, 0, 0)
      && _do("INSERT OR IGNORE INTO main.timor_again SELECT id FROM memory.half", 0, 0, 0);
    // then they are as if nobody had ever opened them, but the text with the user's changes is still there
    for(size_t t = 0; t < G_N_ELEMENTS(TABLES) - 1 && good; t++)
      good = _do_for("DELETE FROM main.$T WHERE imgid IN (SELECT id FROM memory.half)", TABLES[t], 0, 0, 0);
    good = good && _do("UPDATE main.images SET history_end = 0, flags = flags & ~?1 WHERE id IN (SELECT id FROM memory.half)",
                       DT_IMAGE_AUTO_PRESETS_APPLIED, 0, 0);
    if(!good) _do("ROLLBACK TO timor_half", 0, 0, 0); // and the next start tries again
  }
  _do("RELEASE timor_half", 0, 0, 0);
  _do("DROP TABLE IF EXISTS memory.half", 0, 0, 0);
}

void looks_correct_areas(void)
{
  adjust_begin_library();
  _do("CREATE TABLE IF NOT EXISTS main.timor_done (what TEXT PRIMARY KEY)", 0, 0, 0);
  int first, last;
  areas_forms_range(&first, &last);
  gboolean good = _do("SAVEPOINT timor_areas", 0, 0, 0);
  _do("INSERT OR IGNORE INTO main.timor_done VALUES ('areas')", 0, 0, 0);
  if(good && sqlite3_changes(_db()))
  {
    // nothing that belongs to an area is the engine's own, so the user's part begins there at the latest
    good = _do("CREATE TABLE memory.mixed AS SELECT imgid, MIN(num) AS first FROM main.history AS h"
               " WHERE (multi_priority > 0 AND multi_name LIKE 'area %') OR operation = 'retouch' GROUP BY imgid"
               " HAVING first < IFNULL((SELECT basis FROM main.timor_edits AS e WHERE e.imgid = h.imgid), 1000000)", 0, 0, 0)
      && _do("INSERT OR REPLACE INTO main.timor_edits (imgid, basis, controls) SELECT imgid, first,"
             " IFNULL((SELECT controls FROM main.timor_edits AS e WHERE e.imgid = m.imgid), '') FROM memory.mixed AS m", 0, 0, 0)
      && _do("CREATE TABLE IF NOT EXISTS main.timor_again (imgid INTEGER PRIMARY KEY)", 0, 0, 0)
      && _do("INSERT OR IGNORE INTO main.timor_again SELECT imgid FROM memory.mixed", 0, 0, 0)
      // and those with masks that nothing uses any more, as they count as edited
      && _do("INSERT OR IGNORE INTO main.timor_again SELECT imgid FROM main.masks_history AS k WHERE formid BETWEEN ?1 AND ?2"
             " AND NOT EXISTS (SELECT 1 FROM main.history AS h WHERE h.imgid = k.imgid"
             "                 AND ((multi_priority > 0 AND multi_name LIKE 'area %') OR operation = 'retouch'))", first, last, 0);
    if(!good) _do("ROLLBACK TO timor_areas", 0, 0, 0); // and the next start tries again
  }
  _do("RELEASE timor_areas", 0, 0, 0);
  _do("DROP TABLE IF EXISTS memory.mixed", 0, 0, 0);
}

void looks_correct_first(void)
{
  gboolean good = _do("SAVEPOINT timor_first", 0, 0, 0);
  _do("INSERT OR IGNORE INTO main.timor_done VALUES ('first')", 0, 0, 0);
  if(good && sqlite3_changes(_db()))
  {
    // adjust_begin() puts them right when they are stored again
    good = _do("CREATE TABLE IF NOT EXISTS main.timor_again (imgid INTEGER PRIMARY KEY)", 0, 0, 0)
      && _do("INSERT OR IGNORE INTO main.timor_again SELECT imgid FROM main.history AS h WHERE multi_priority = 0"
             " AND ((operation = 'sigmoid' AND (enabled = 0 OR IFNULL(multi_name, '') <> '" OWN_TONE "'))"
             "   OR (operation = 'flip' AND (enabled = 0 OR IFNULL(multi_name, '') <> '" OWN_TURN "')))"
             " AND num = IFNULL((SELECT basis FROM main.timor_edits AS e WHERE e.imgid = h.imgid),"
             "                  (SELECT MAX(num) + 1 FROM main.history AS o WHERE o.imgid = h.imgid)) - 1", 0, 0, 0);
    if(!good) _do("ROLLBACK TO timor_first", 0, 0, 0); // and the next start tries again
  }
  _do("RELEASE timor_first", 0, 0, 0);
}

void looks_correct_light(void)
{
  gboolean good = _do("SAVEPOINT timor_light", 0, 0, 0);
  _do("INSERT OR IGNORE INTO main.timor_done VALUES ('light')", 0, 0, 0);
  if(good && sqlite3_changes(_db()))
  {
    // the names of then, and film with the other grain on top: see adjust_from_text() and adjust_effective()
#define OLD_LIGHT(text) "' ' || " text " LIKE '% highlights=%' OR ' ' || " text " LIKE '% shadows=%'" \
                        " OR ' ' || " text " LIKE '% whites=%' OR ' ' || " text " LIKE '% blacks=%'"
    good = _do("CREATE TABLE IF NOT EXISTS main.timor_again (imgid INTEGER PRIMARY KEY)", 0, 0, 0)
      && _do("INSERT OR IGNORE INTO main.timor_again SELECT imgid FROM main.timor_edits WHERE " OLD_LIGHT("controls")
             " OR (' ' || controls LIKE '% film=%' AND ' ' || controls LIKE '% grain=%')", 0, 0, 0)
      && _do("INSERT OR IGNORE INTO main.timor_again SELECT imgid FROM main.timor_areas WHERE " OLD_LIGHT("areas"), 0, 0, 0);
    if(!good) _do("ROLLBACK TO timor_light", 0, 0, 0); // and the next start tries again
  }
  _do("RELEASE timor_light", 0, 0, 0);
}

dt_imgid_t *looks_again(int *count)
{
  GArray *all = g_array_new(FALSE, FALSE, sizeof(dt_imgid_t));
  sqlite3_stmt *stmt = NULL;
  // there is no such table in a library that never needed it
  if(sqlite3_prepare_v2(_db(), "SELECT imgid FROM main.timor_again WHERE imgid IN (SELECT id FROM main.images)",
                        -1, &stmt, NULL) == SQLITE_OK)
    while(sqlite3_step(stmt) == SQLITE_ROW)
    {
      const dt_imgid_t id = sqlite3_column_int(stmt, 0);
      g_array_append_val(all, id);
    }
  sqlite3_finalize(stmt);
  *count = all->len;
  return (dt_imgid_t *)g_array_free(all, FALSE);
}

void looks_stored_again(const dt_imgid_t id)
{
  library_lock_database();
  _do("DELETE FROM main.timor_again WHERE imgid = ?1", id, 0, 0);
  library_unlock_database();
}
