/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

#include "film.h"

#include "common/darktable.h"
#include "common/spektra_fetch.h"
#include "common/spektra_sim.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

/* darktable's module looks for its data in the user's data folder, and only its own
 * window can start a download. The app brings the data along instead. */

typedef struct entry_t
{
  tt_stock stock; // first, so that one is also a pointer to the other
  char target[TT_STOCK];
  float minutes;
} entry_t;

static GArray *all;
static uint32_t pack_number, table_number;

void film_folder(const char *folder)
{
  g_setenv("XDG_DATA_HOME", folder, TRUE);
}

/* "Kodak Professional Portra 400" is known as Kodak Portra 400 */
static void _leave_out(char *name, const char *words)
{
  char *at = strstr(name, words);
  if(at) memmove(at, at + strlen(words), strlen(at + strlen(words)) + 1);
}

static gint _in_order(gconstpointer a, gconstpointer b)
{
  const tt_stock *one = a, *other = b;
  if(one->paper != other->paper) return one->paper ? 1 : -1;
  char *x = g_utf8_collate_key_for_filename(one->name, -1), *y = g_utf8_collate_key_for_filename(other->name, -1);
  const int order = strcmp(x, y); // 50 before 200
  g_free(x);
  g_free(y);
  return order ? order : strcmp(one->id, other->id);
}

static gboolean _read(const char *path, entry_t *e)
{
  char *problem = NULL;
  sf_profile_t *profile = sf_profile_load(path, 0.0f, &problem);
  free(problem);
  if(!profile) return FALSE;
  const char *id = sf_profile_stock(profile), *name = sf_profile_name(profile), *stage = sf_profile_stage(profile);
  const char *type = sf_profile_type(profile), *model = sf_profile_channel_model(profile), *target = sf_profile_target_print(profile);
  const gboolean good = id && id[0] && strlen(id) < TT_STOCK && !strpbrk(id, " =,");
  if(good)
  {
    g_strlcpy(e->stock.id, id, TT_STOCK);
    g_strlcpy(e->stock.name, name && name[0] ? name : id, TT_STOCK);
    _leave_out(e->stock.name, " Professional");
    _leave_out(e->stock.name, " Negative Film");
    _leave_out(e->stock.name, " Reversal Film");
    e->stock.paper = stage && !strcmp(stage, "printing");
    e->stock.slide = type && !strcmp(type, "positive");
    e->stock.gray = model && !strcmp(model, "bw");
    g_strlcpy(e->target, target ? target : "", TT_STOCK);
    double minutes[SF_MAX_DEV_TIMES];
    const int count = sf_profile_dev_times(profile, minutes, SF_MAX_DEV_TIMES);
    e->minutes = count > 1 ? minutes[(count - 1) / 2] : 0.0f; // as in the module's window
  }
  sf_profile_free(profile);
  return good;
}

void film_begin(void)
{
  all = g_array_new(FALSE, TRUE, sizeof(entry_t));
  char folder[2048];
  sf_table_info_t tables[SF_MAX_TABLES];
  if(!sf_fetch_resolve_pack_dir(0, folder, sizeof(folder), NULL)
     || sf_pack_peek_tables(folder, tables, SF_MAX_TABLES) <= 0) return;
  table_number = tables[0].lut_hash;
  pack_number = sf_fetch_peek_pack_hash(folder);
  char *profiles = g_build_filename(folder, "profiles", NULL);
  GDir *files = g_dir_open(profiles, 0, NULL);
  for(const char *name; files && (name = g_dir_read_name(files));)
  {
    char *path = g_build_filename(profiles, name, NULL);
    entry_t e = { 0 };
    if(g_str_has_suffix(name, ".json") && _read(path, &e)) g_array_append_val(all, e);
    g_free(path);
  }
  if(files) g_dir_close(files);
  g_free(profiles);
  g_array_sort(all, _in_order);
}

void film_end(void)
{
  if(all) g_array_unref(all);
  all = NULL;
}

const tt_stock *film_at(const int number)
{
  return all && number >= 0 && number < (int)all->len ? &g_array_index(all, entry_t, number).stock : NULL;
}

const tt_stock *film_find(const char *id, const gboolean paper)
{
  const tt_stock *s;
  for(int k = 0; (s = film_at(k)); k++)
    if(s->paper == paper && !strcmp(s->id, id)) return s;
  return NULL;
}

const tt_stock *film_paper(const tt_stock *film)
{
  // the module's own rule: the one it was made for, one of its kind, or any
  const tt_stock *own = film_find(((const entry_t *)film)->target, TRUE), *s, *first = NULL;
  if(own) return own;
  for(int k = 0; (s = film_at(k)); k++)
  {
    if(!s->paper) continue;
    if(s->gray == film->gray) return s;
    if(!first) first = s;
  }
  return first;
}

uint32_t film_number(const tt_stock *stock)
{
  const dt_hash_t hash = dt_hash(DT_INITHASH, stock->id, strlen(stock->id));
  const uint32_t number = hash ^ (hash >> 32);
  return number ? number : 1;
}

void film_data(uint32_t *pack, uint32_t *table)
{
  *pack = pack_number;
  *table = table_number;
}

float film_minutes(const tt_stock *stock)
{
  return ((const entry_t *)stock)->minutes;
}

/* Every blur of the module is so many micrometers wide on the film. darktable goes by the widest
 * one and takes four times that: 2.2 mm on each side, and 6.6 with the mist filter. A view at 100 %
 * then needs up to all of the photo, and so do the steps before this one. But the widest blurs are
 * very faint. Beyond these distances there is less than a thousandth of the light, even of the
 * strongest mist. The limit is there for films below 8 mm, where the whole photo is not much larger
 * than that. */
#define FILM_AROUND 700.0f // the glow, and what the dyes do to their neighbors
#define MIST_AROUND 1250.0f
#define MOST_AROUND 0.16f
#define LEAST_AROUND 16 // grain and sharpness go by pixels

int film_around(const float film, const gboolean mist, const float side)
{
  const float needed = fminf((mist ? MIST_AROUND : FILM_AROUND) / (film * 1000.0f), MOST_AROUND) * side;
  // in large steps: another size of the film mostly gets the same part of the photo, so that
  // the steps before this one don't have to work again
  float around = LEAST_AROUND;
  while(around < needed) around *= 1.25f;
  return ceilf(around);
}
