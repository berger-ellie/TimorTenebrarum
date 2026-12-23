/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/*
 * Finds raw files whose end is missing. The files themselves list where their
 * parts are, so it is enough to read those lists and the file's length.
 */

#include "timor_bridge.h"

#include <fcntl.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

typedef struct _file_t
{
  int fd;
  uint64_t size;
  bool big_endian, cut;
} _file_t;

static bool _read(const _file_t *f, const uint64_t at, void *to, const size_t length)
{
  return at + length <= f->size && pread(f->fd, to, length, at) == (ssize_t)length;
}

static uint32_t _number(const uint8_t *p, const int bytes, const bool big_endian)
{
  uint32_t v = 0;
  for(int k = 0; k < bytes; k++) v |= (uint32_t)p[k] << 8 * (big_endian ? bytes - 1 - k : k);
  return v;
}

/* ------------------------------------------------- TIFF: most raw files */

#define MOST 4096 // strips or tiles in one list

typedef struct _list_t
{
  uint32_t values[MOST];
  uint32_t count;
} _list_t;

/* the values of an entry of 12 bytes: where they are if they do not fit in it */
static void _values(_file_t *f, const uint8_t *entry, _list_t *list)
{
  const uint32_t type = _number(entry + 2, 2, f->big_endian);
  const uint32_t count = _number(entry + 4, 4, f->big_endian);
  const int bytes = type == 3 ? 2 : type == 4 || type == 13 ? 4 : 0;
  list->count = 0;
  if(!bytes || !count || count > MOST) return;
  uint8_t data[MOST * 4];
  if(count * bytes <= 4)
    memcpy(data, entry + 8, 4);
  else if(!_read(f, _number(entry + 8, 4, f->big_endian), data, count * bytes))
  {
    f->cut = true;
    return;
  }
  for(uint32_t k = 0; k < count; k++) list->values[k] = _number(data + k * bytes, bytes, f->big_endian);
  list->count = count;
}

static void _directory(_file_t *f, const uint32_t at, const int depth, int *left)
{
  uint8_t head[2], entry[12], next[4];
  if(!at || f->cut || (*left)-- <= 0) return;
  if(!_read(f, at, head, 2))
  {
    f->cut = true;
    return;
  }
  const uint32_t entries = _number(head, 2, f->big_endian);
  if(entries > 1000) return; // not a directory
  // where parts begin and how long they are: strips, tiles, a JPEG
  static const uint32_t begin_tags[] = { 0x111, 0x144, 0x201 }, length_tags[] = { 0x117, 0x145, 0x202 };
  static _Thread_local _list_t begins[3], lengths[3];
  uint32_t inner[16], inner_count = 0;
  for(int k = 0; k < 3; k++) begins[k].count = lengths[k].count = 0;
  for(uint32_t k = 0; k < entries && !f->cut; k++)
  {
    if(!_read(f, (uint64_t)at + 2 + k * 12, entry, 12))
    {
      f->cut = true;
      return;
    }
    const uint32_t tag = _number(entry, 2, f->big_endian);
    for(int i = 0; i < 3; i++)
    {
      if(tag == begin_tags[i]) _values(f, entry, &begins[i]);
      if(tag == length_tags[i]) _values(f, entry, &lengths[i]);
    }
    if(tag == 0x14a && depth < 3) // directories inside this one
    {
      static _Thread_local _list_t list;
      _values(f, entry, &list);
      for(uint32_t i = 0; i < list.count && inner_count < 16; i++) inner[inner_count++] = list.values[i];
    }
  }
  for(int i = 0; i < 3; i++)
    for(uint32_t k = 0; k < begins[i].count && k < lengths[i].count; k++)
      if(begins[i].values[k] != UINT32_MAX // Panasonic: somewhere else
         && (uint64_t)begins[i].values[k] + lengths[i].values[k] > f->size) f->cut = true;
  const bool more = _read(f, (uint64_t)at + 2 + entries * 12, next, 4);
  for(uint32_t k = 0; k < inner_count; k++) _directory(f, inner[k], depth + 1, left);
  if(more && depth == 0) _directory(f, _number(next, 4, f->big_endian), 0, left);
}

/* ----------------------------------------------- the other kinds of file */

/* Canon's CR3 is a row of boxes, each with its length, as in a film */
static void _boxes(_file_t *f)
{
  uint8_t head[16];
  for(uint64_t at = 0; at < f->size;)
  {
    if(!_read(f, at, head, 8))
    {
      f->cut = true;
      return;
    }
    uint64_t length = _number(head, 4, true);
    if(length == 1)
    {
      if(!_read(f, at, head, 16))
      {
        f->cut = true;
        return;
      }
      length = (uint64_t)_number(head + 8, 4, true) << 32 | _number(head + 12, 4, true);
    }
    if(length < 8) return; // 0: up to the end, whatever that is
    at += length;
    if(at > f->size) f->cut = true;
  }
}

/* Fujifilm: a JPEG, a list of settings and the raw data */
static void _fuji(_file_t *f)
{
  uint8_t parts[24];
  if(!_read(f, 84, parts, sizeof(parts)))
    f->cut = true;
  else
    for(int k = 0; k < 24; k += 8)
      if((uint64_t)_number(parts + k, 4, true) + _number(parts + k + 4, 4, true) > f->size) f->cut = true;
}

bool tt_is_cut_off(const char *path)
{
  _file_t f = { .fd = open(path, O_RDONLY) };
  if(f.fd < 0) return false;
  struct stat info;
  uint8_t head[16];
  if(!fstat(f.fd, &info)) f.size = info.st_size;
  if(_read(&f, 0, head, sizeof(head)))
  {
    f.big_endian = head[0] == 'M';
    int left = 64; // directories, in case they go in circles
    if(!memcmp(head, "FUJIFILM", 8))
      _fuji(&f);
    else if(!memcmp(head + 4, "ftyp", 4))
      _boxes(&f);
    else if(!memcmp(head, "II", 2) || !memcmp(head, "MM", 2))
    {
      // 42, or what Olympus and Panasonic write in its place
      const uint32_t kind = _number(head + 2, 2, f.big_endian);
      if(kind == 42 || kind == 0x4f52 || kind == 0x5352 || kind == 0x55)
        _directory(&f, _number(head + 4, 4, f.big_endian), 0, &left);
    }
  }
  close(f.fd);
  return f.cut;
}
