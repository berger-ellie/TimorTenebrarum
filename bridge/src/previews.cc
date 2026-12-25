/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* What a camera puts into its files beside the photo: smaller pictures, and when and with
 * what it was taken. */

#include "facts.h"
#include "timor_bridge.h"

#include <exiv2/exiv2.hpp>

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <memory>
#include <string>
#include <vector>

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include "common/darktable.h"

namespace
{

/* Exiv2 reads metadata in one thread at a time; darktable has a lock for it */
void read(Exiv2::Image &image)
{
  dt_pthread_mutex_lock(&darktable.exiv2_threadsafe);
  try
  {
    image.readMetadata();
  }
  catch(...)
  {
    dt_pthread_mutex_unlock(&darktable.exiv2_threadsafe);
    throw;
  }
  dt_pthread_mutex_unlock(&darktable.exiv2_threadsafe);
}

/* The beginning of a file, where nearly all cameras put what is asked for here. A card is
 * slow, and it may be pulled while something looks at a file that is mapped into memory. */
std::vector<uint8_t> beginning(const int file)
{
  std::vector<uint8_t> data(512 * 1024);
  const auto fill = [&](const off_t from) {
    size_t length = 0;
    for(ssize_t n; length < data.size() && (n = pread(file, data.data() + length, data.size() - length, from + length)) > 0;)
      length += n;
    return length;
  };
  size_t length = fill(0);
  // the camera's JPEG in Fujifilm's raw files knows everything
  if(length > 88 && !memcmp(data.data(), "FUJIFILMCCD-RAW", 15))
    length = fill(data[84] << 24 | data[85] << 16 | data[86] << 8 | data[87]);
  data.resize(length);
  return data;
}

struct Finder
{
  const Exiv2::ExifData &all;

  bool has(const char *key, Exiv2::ExifData::const_iterator &at) const
  {
    at = all.findKey(Exiv2::ExifKey(key));
    return at != all.end() && at->size() > 0;
  }
  std::string words(const Exiv2::ExifData::const_iterator &at) const
  {
    gchar *text = dt_util_foo_to_utf8(at->print(&all).c_str());
    const std::string words = text ? g_strstrip(text) : "";
    g_free(text);
    return words;
  }
  /* the first of these that is there */
  std::string text(const std::vector<const char *> &keys) const
  {
    Exiv2::ExifData::const_iterator at;
    for(const char *key : keys)
      if(has(key, at)) return words(at);
    return "";
  }

  /* the rules are those of darktable's _exif_decode_exif_data() */
  std::string lens() const
  {
    Exiv2::ExifData::const_iterator at;
    const auto digits = [](const std::string &s) { return s.find_first_not_of(" 1234567890") == std::string::npos; };
    std::string lens;
    if(has("Exif.CanonCs.LensType", at) && at->toInt64() != 61182 && at->toInt64() != 0 && at->toInt64() != 65535)
      lens = words(at);
    else if(has("Exif.Canon.LensModel", at) || has("Exif.PentaxDng.LensType", at) || has("Exif.Panasonic.LensType", at))
      lens = words(at);
    else if(has("Exif.OlympusEq.LensType", at))
    {
      lens = words(at);
      if(at->toString() == "0 0 0 0 0 0") // one without electronics
      {
        if(has("Exif.Photo.LensModel", at)) lens = words(at);
      }
      else if(digits(lens) && (has("Exif.OlympusEq.LensModel", at) || has("Exif.Photo.LensModel", at)))
        lens = words(at);
    }
    else if(has("Exif.NikonLd4.LensID", at) && at->toInt64() == 0)
      lens = text({ "Exif.NikonLd4.LensIDNumber" });
    else if((at = Exiv2::lensName(all)) != all.end() && at->size())
      lens = words(at);
    const size_t open = lens.rfind('(');
    if(open != std::string::npos && lens.size() > open + 2 && lens.back() == ')' // not known to Exiv2
       && lens.find_first_not_of("0123456789", open + 1) == lens.size() - 1 && has("Exif.Photo.LensModel", at))
      lens = words(at);
    const auto begins = [&](const char *with) { return !lens.compare(0, strlen(with), with); };
    if(begins("RF-") && lens.size() > 4)
      lens = "Canon RF-S " + lens.substr(4);
    else if(begins("RF"))
      lens = "Canon RF " + lens.substr(2);
    if(begins("NIKKOR ") || begins("TAMRON ") || begins("VILTROX"))
      for(size_t k = 1; k <= 6; k++) lens[k] = g_ascii_tolower(lens[k]);
    if(has("Exif.Photo.LensMake", at) && at->toString() == "SIGMA" && g_ascii_strcasecmp(lens.c_str(), "Sigma"))
      lens = "Sigma " + lens;
    return lens;
  }
};

/* what is missing stays as it is; returns whether the file knows its camera */
bool look(Exiv2::Image &image, camera_facts_t *facts)
{
  read(image);
  const Finder find = { image.exifData() };
  int year, month, day, hour, minute, second;
  const std::string taken = find.text({ "Exif.Image.DateTimeOriginal", "Exif.Photo.DateTimeOriginal" });
  if(sscanf(taken.c_str(), "%4d:%2d:%2d %2d:%2d:%2d", &year, &month, &day, &hour, &minute, &second) == 6 && year > 0
     && month >= 1 && month <= 12 && day >= 1 && day <= 31 && hour < 24 && minute < 60 && second < 60)
  {
    struct tm t = {};
    t.tm_year = year - 1900;
    t.tm_mon = month - 1;
    t.tm_mday = day;
    t.tm_hour = hour;
    t.tm_min = minute;
    t.tm_sec = second;
    facts->taken = timegm(&t);
  }
  const std::string maker = find.text({ "Exif.Image.Make", "Exif.PanasonicRaw.Make" });
  const std::string model = find.text({ "Exif.Image.Model", "Exif.PanasonicRaw.Model" });
  if(model.empty()) return false;
  g_strlcpy(facts->maker, maker.c_str(), sizeof(facts->maker));
  g_strlcpy(facts->model, model.c_str(), sizeof(facts->model));
  g_strlcpy(facts->lens, find.lens().c_str(), sizeof(facts->lens));
  return true;
}

} // namespace

extern "C" bool camera_facts(const char *path, camera_facts_t *facts)
{
  memset(facts, 0, sizeof(*facts));
  const int file = open(path, O_RDONLY | O_CLOEXEC);
  struct stat info;
  if(file < 0 || fstat(file, &info))
  {
    if(file >= 0) close(file);
    return false;
  }
  const std::vector<uint8_t> data = beginning(file);
  close(file);
  if(data.empty()) return false;
  // without a date in the file, darktable takes the file's own, on the clock of this Mac
  struct tm t;
  localtime_r(&info.st_mtime, &t);
  facts->taken = timegm(&t);
  try
  {
    if(look(*Exiv2::ImageFactory::open(data.data(), data.size()), facts)) return true;
  }
  catch(const std::exception &)
  {
  }
  try
  {
    look(*Exiv2::ImageFactory::open(path), facts); // somewhere else in the file
  }
  catch(const std::exception &)
  {
  }
  return true;
}

extern "C" bool tt_preview(const char *path, int32_t at_least, void **data, size_t *length,
                           int32_t *width, int32_t *height)
{
  try
  {
    std::unique_ptr<Exiv2::Image> image(Exiv2::ImageFactory::open(path));
    read(*image);

    Exiv2::PreviewManager manager(*image);
    Exiv2::PreviewPropertiesList list = manager.getPreviewProperties(); // smallest first
    // some files also hold small uncompressed ones, not always with normal colors
    const auto is_jpeg = [](const Exiv2::PreviewProperties &p) { return p.mimeType_ == "image/jpeg"; };
    if(std::any_of(list.begin(), list.end(), is_jpeg))
      list.erase(std::remove_if(list.begin(), list.end(), [&](const auto &p) { return !is_jpeg(p); }), list.end());
    if(list.empty()) return false;
    const Exiv2::PreviewProperties *best = &list.back();
    for(const auto &p : list)
      if((int64_t)std::max(p.width_, p.height_) >= at_least)
      {
        best = &p;
        break;
      }
    const Exiv2::PreviewImage preview = manager.getPreviewImage(*best);
    if(!preview.size() || !(*data = malloc(preview.size()))) return false;
    memcpy(*data, preview.pData(), preview.size());
    *length = preview.size();
    *width = best->width_;
    *height = best->height_;
    return true;
  }
  catch(...)
  {
    return false;
  }
}
