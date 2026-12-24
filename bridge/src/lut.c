/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

#include "lut.h"

#include "imageio/imageio_png.h"

#include <math.h>
#include <string.h>

/* A copy lies in a folder of its own, named after what is in it: the same file is there
 * only once, and one that was changed since does not change the photos that use it. */
#define HASH 16
#define LARGEST 256 // steps a side, darktable's limit

static gboolean _is_number(const char *word)
{
  char *end = NULL;
  return strspn(word, "+-.0123456789eE") == strlen(word) && strlen(word) < 40
    && isfinite(g_ascii_strtod(word, &end)) && end != word && !*end;
}

/* The numbers of a .cube file as darktable reads them: its own reader stumbles over lines
 * that other programs write and that change nothing, so the copy is without them. */
static const char *_read_cube(const char *text, GString *copy)
{
  static _Thread_local char problem[160];
  size_t size = 0, found = 0;
  int number = 0;
  const char *wrong = NULL;
  char **lines = g_strsplit_set(text, "\n\r", -1);
  for(char **line = lines; *line && !wrong; line++)
  {
    number++;
    char *comment = strchr(*line, '#');
    if(comment) *comment = '\0';
    char *words[4] = { NULL };
    int count = 0;
    for(char *rest = NULL, *w = strtok_r(*line, " \t,", &rest); w; w = strtok_r(NULL, " \t,", &rest))
    {
      if(count < 4) words[count] = w;
      count++;
    }
    if(!count || !strcmp(words[0], "TITLE")) continue;
    if(!strcmp(words[0], "LUT_1D_SIZE"))
      wrong = "This LUT has a 1D part. Only plain 3D LUTs can be used.";
    else if(!strcmp(words[0], "LUT_3D_SIZE"))
    {
      const double given = count == 2 && _is_number(words[1]) ? g_ascii_strtod(words[1], NULL) : 0.0;
      if(given > LARGEST)
        wrong = "This LUT is too large. It can have up to 256 steps a side.";
      else if(given < 2.0 || given != floor(given) || size)
        wrong = "This file is damaged: it does not say how large the LUT is.";
      size = given;
      g_string_append_printf(copy, "LUT_3D_SIZE %zu\n", size);
    }
    else if(!strcmp(words[0], "DOMAIN_MIN") || !strcmp(words[0], "DOMAIN_MAX") || !strcmp(words[0], "LUT_3D_INPUT_RANGE"))
    {
      const gboolean range = words[0][0] == 'L';
      gboolean usual = count == (range ? 3 : 4);
      for(int k = 1; k < count && k < 4 && usual; k++)
        usual = _is_number(words[k]) && g_ascii_strtod(words[k], NULL) == (range ? k == 2 : words[0][8] == 'A');
      if(!usual) wrong = "This LUT is made for other brightnesses than those from black to white. It can't be used.";
    }
    else if(count == 3 && size && _is_number(words[0]) && _is_number(words[1]) && _is_number(words[2]))
    {
      g_string_append_printf(copy, "%s %s %s\n", words[0], words[1], words[2]);
      found++;
    }
    else if(size || found) // before that, it may say something about itself
    {
      snprintf(problem, sizeof(problem), "This file is damaged: line %d is not a color.", number);
      wrong = problem;
    }
  }
  g_strfreev(lines);
  if(!wrong && !size) wrong = "This is not a 3D LUT.";
  if(!wrong && found != size * size * size)
  {
    snprintf(problem, sizeof(problem), "This file is not complete: it has %zu colors, but should have %zu.",
             found, size * size * size);
    wrong = problem;
  }
  return wrong;
}

/* a picture that shows what becomes of every color, a "Hald CLUT" */
static const char *_check_png(const char *path)
{
  dt_imageio_png_t png;
  if(!dt_imageio_png_read_header(path, &png)) return "This PNG file can't be read.";
  int level = 2;
  while(level * level * level < (int)png.width) level++;
  const char *wrong = NULL;
  if(level * level * level != (int)png.width || png.height != png.width || !(png.color_type & PNG_COLOR_MASK_COLOR))
    wrong = "This picture is not a LUT. A LUT as PNG is a square with all colors, for example 512 by 512 pixels.";
  else if(level * level > LARGEST)
    wrong = "This LUT is too large. A PNG can have up to 4096 by 4096 pixels.";
  else if(png.bit_depth != 8 && png.bit_depth != 16)
    wrong = "This PNG file has too few colors. It needs 8 or 16 bits.";
  if(wrong)
  {
    fclose(png.f);
    png_destroy_read_struct(&png.png_ptr, &png.info_ptr, NULL);
    return wrong;
  }
  uint8_t *pixels = g_try_malloc((size_t)png.height * png_get_rowbytes(png.png_ptr, png.info_ptr));
  const gboolean good = pixels && dt_imageio_png_read_image(&png, pixels);
  g_free(pixels);
  return good ? NULL : "This PNG file is damaged.";
}

/* The file's own name, short enough and with an ending that darktable knows. */
static char *_short_name(const char *path, const char *ending)
{
  char *name = g_path_get_basename(path);
  char *dot = strrchr(name, '.');
  if(dot) *dot = '\0';
  char *valid = g_utf8_make_valid(name, -1);
  const size_t room = TT_NAME - 1 - HASH - 1 - strlen(ending);
  if(strlen(valid) > room)
  {
    char *end = g_utf8_find_prev_char(valid, valid + room + 1);
    *(end ? end : valid) = '\0';
  }
  char *whole = g_strconcat(valid[0] ? valid : "LUT", ending, NULL);
  g_free(valid);
  g_free(name);
  return whole;
}

const char *lut_add(const char *folder, const char *path, char name[TT_NAME])
{
  name[0] = '\0';
  char *lower = g_ascii_strdown(path, -1);
  const gboolean cube = g_str_has_suffix(lower, ".cube"), png = g_str_has_suffix(lower, ".png");
  g_free(lower);
  if(!cube && !png) return "Only .cube and .png files can be used.";

  char *content = NULL;
  gsize length = 0;
  if(!g_file_get_contents(path, &content, &length, NULL)) return "This file can't be opened.";
  const char *wrong = NULL;
  if(cube)
  {
    GString *copy = g_string_sized_new(length);
    wrong = memchr(content, '\0', length) ? "This is not a LUT: it is not a text file." : _read_cube(content, copy);
    g_free(content);
    length = copy->len;
    content = g_string_free(copy, FALSE);
  }
  else
    wrong = _check_png(path);

  if(!wrong)
  {
    char *hash = g_compute_checksum_for_data(G_CHECKSUM_SHA256, (const guchar *)content, length);
    hash[HASH] = '\0';
    char *own = _short_name(path, cube ? ".cube" : ".png");
    char *place = g_build_filename(folder, hash, NULL), *file = g_build_filename(place, own, NULL);
    if(!g_file_test(file, G_FILE_TEST_EXISTS)
       && (g_mkdir_with_parents(place, 0755) || !g_file_set_contents(file, content, length, NULL)))
      wrong = "The LUT could not be copied. Is the disk full?";
    else
      snprintf(name, TT_NAME, "%s/%s", hash, own);
    g_free(file);
    g_free(place);
    g_free(own);
    g_free(hash);
  }
  g_free(content);
  return wrong;
}

gboolean lut_exists(const char *folder, const char *name)
{
  char *file = g_build_filename(folder, name, NULL);
  const gboolean there = g_file_test(file, G_FILE_TEST_IS_REGULAR);
  g_free(file);
  return there;
}

static gint _by_own_name(gconstpointer a, gconstpointer b)
{
  const char *one = *(const char *const *)a, *other = *(const char *const *)b;
  const int order = g_utf8_collate(one + HASH + 1, other + HASH + 1);
  return order ? order : strcmp(one, other);
}

gboolean lut_at(const char *folder, const int number, char name[TT_NAME])
{
  GPtrArray *names = g_ptr_array_new_with_free_func(g_free);
  GDir *all = g_dir_open(folder, 0, NULL);
  for(const char *hash; all && (hash = g_dir_read_name(all));)
  {
    char *place = g_build_filename(folder, hash, NULL);
    GDir *files = g_dir_open(place, 0, NULL);
    for(const char *own; files && (own = g_dir_read_name(files));)
    {
      char valid[TT_NAME] = { 0 };
      if(snprintf(valid, TT_NAME, "%s/%s", hash, own) < TT_NAME) lut_valid(valid);
      else valid[0] = '\0';
      if(valid[0]) g_ptr_array_add(names, g_strdup(valid));
    }
    if(files) g_dir_close(files);
    g_free(place);
  }
  if(all) g_dir_close(all);
  g_ptr_array_sort(names, _by_own_name);
  const gboolean there = number >= 0 && number < (int)names->len;
  memset(name, 0, TT_NAME);
  if(there) g_strlcpy(name, g_ptr_array_index(names, number), TT_NAME);
  g_ptr_array_unref(names);
  return there;
}

void lut_valid(char name[TT_NAME])
{
  name[TT_NAME - 1] = '\0';
  const char *own = name + HASH + 1;
  if(strspn(name, "0123456789abcdef") != HASH || name[HASH] != '/' || strchr(own, '/') || !strcmp(own, "..")
     || !(g_str_has_suffix(own, ".cube") || g_str_has_suffix(own, ".png")))
    memset(name, 0, TT_NAME);
}
