/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/*
 * What an exported file tells about the photo. darktable can leave out some of it, but not
 * for all kinds of files, and not all places that are named in words.
 */

#include "deliver.h"

#include <exiv2/exiv2.hpp>

#include <cstdlib>
#include <cstring>
#include <fstream>
#include <memory>
#include <set>
#include <sstream>
#include <string>
#include <vector>

namespace
{

bool begins(const std::string &text, const char *with)
{
  return text.compare(0, strlen(with), with) == 0;
}

bool any(const std::string &key, const std::vector<const char *> &beginnings)
{
  for(const char *b : beginnings)
    if(begins(key, b)) return true;
  return false;
}

const std::vector<const char *> EXIF_PLACE = { "Exif.GPSInfo.", "Exif.Image.GPSTag" };
// who made it, and what a program needs to show the picture right
const std::vector<const char *> EXIF_COPYRIGHT =
  { "Exif.Image.Artist", "Exif.Image.Copyright", "Exif.Image.Orientation", "Exif.Image.XResolution",
    "Exif.Image.YResolution", "Exif.Image.ResolutionUnit", "Exif.Photo.ColorSpace", "Exif.Image.ExifTag" };
const std::vector<const char *> XMP_PLACE =
  { "Xmp.exif.GPS", "Xmp.photoshop.City", "Xmp.photoshop.State", "Xmp.photoshop.Country", "Xmp.iptc.Location",
    "Xmp.iptc.CountryCode", "Xmp.iptcExt.LocationCreated", "Xmp.iptcExt.LocationShown" };
const std::vector<const char *> XMP_COPYRIGHT = { "Xmp.dc.creator", "Xmp.dc.rights", "Xmp.xmpRights." };
const std::vector<const char *> IPTC_PLACE =
  { "Iptc.Application2.City", "Iptc.Application2.SubLocation", "Iptc.Application2.ProvinceState",
    "Iptc.Application2.CountryCode", "Iptc.Application2.CountryName", "Iptc.Application2.LocationCode",
    "Iptc.Application2.LocationName" };

/* returns whether anything is gone */
template <typename Data, typename Wanted> bool keep(Data &data, const Wanted &wanted)
{
  bool changed = false;
  for(auto it = data.begin(); it != data.end();)
    if(wanted(*it))
      ++it;
    else
    {
      it = data.erase(it);
      changed = true;
    }
  return changed;
}

/* The words of the engine's own tags: the flat list of keywords has each of them by
 * itself, such as "format" and "jpg" of darktable|format|jpg. */
std::set<std::string> own_words(const Exiv2::XmpData &xmp)
{
  std::set<std::string> own, others;
  const auto it = xmp.findKey(Exiv2::XmpKey("Xmp.lr.hierarchicalSubject"));
  if(it == xmp.end()) return own;
  for(long k = 0; k < (long)it->count(); k++)
  {
    const std::string tag = it->toString(k);
    std::set<std::string> &to = begins(tag, "darktable") ? own : others;
    std::istringstream words(tag);
    for(std::string word; std::getline(words, word, '|');) to.insert(word);
  }
  for(const std::string &word : others) own.erase(word);
  return own;
}

/* the engine's own tags are not for others */
void drop_own_tags(Exiv2::XmpData &xmp, const char *key, const std::set<std::string> &own)
{
  const auto it = xmp.findKey(Exiv2::XmpKey(key));
  if(it == xmp.end()) return;
  const auto left = Exiv2::Value::create(Exiv2::xmpBag);
  const long count = (long)it->count();
  for(long k = 0; k < count; k++)
  {
    const std::string tag = it->toString(k);
    if(!begins(tag, "darktable") && !own.count(tag)) left->read(tag);
  }
  if((long)left->count() == count) return;
  xmp.erase(it);
  if(left->count()) xmp.add(Exiv2::XmpKey(key), left.get());
}

void filter(Exiv2::XmpData &xmp, const tt_recipe *r)
{
  const std::set<std::string> own = own_words(xmp);
  keep(xmp, [r](const Exiv2::Xmpdatum &d) {
    const std::string key = d.key();
    if(r->metadata != TT_METADATA_ALL) return any(key, XMP_COPYRIGHT);
    return !begins(key, "Xmp.darktable.") && (r->location || !any(key, XMP_PLACE));
  });
  drop_own_tags(xmp, "Xmp.dc.subject", own);
  drop_own_tags(xmp, "Xmp.lr.hierarchicalSubject", own);
}

/* AVIF, HEIF and JPEG XL: Exiv2 can't write these. Their XMP is plain text in the file, so
 * the wanted part can take its place, with spaces after it, as XMP allows. */
const char *finish_in_place(const char *path, const tt_recipe *r)
{
  static const char *const failed = "the metadata could not be taken out of the file";
  const std::string from = "<x:xmpmeta", to = "</x:xmpmeta>";
  std::fstream file(path, std::ios::in | std::ios::out | std::ios::binary);
  if(!file) return failed;
  const std::string all((std::istreambuf_iterator<char>(file)), std::istreambuf_iterator<char>());
  for(size_t at = all.find(from); at != std::string::npos; at = all.find(from, at + 1))
  {
    size_t end = all.find(to, at);
    if(end == std::string::npos) return failed;
    end += to.size();
    Exiv2::XmpData xmp;
    std::string text;
    if(Exiv2::XmpParser::decode(xmp, all.substr(at, end - at))) return failed;
    filter(xmp, r);
    if(Exiv2::XmpParser::encode(text, xmp, Exiv2::XmpParser::useCompactFormat | Exiv2::XmpParser::omitPacketWrapper)) return failed;
    if(text.size() > end - at) return failed;
    text.append(end - at - text.size(), ' ');
    file.clear();
    file.seekp((std::streamoff)at);
    file.write(text.data(), (std::streamsize)text.size());
  }
  file.flush();
  return file.good() || file.eof() ? NULL : failed;
}

const char *finish(const char *path, const tt_recipe *r)
{
  const auto image = Exiv2::ImageFactory::open(path);
  image->readMetadata();
  bool changed = false;
  if(r->metadata == TT_METADATA_COPYRIGHT)
  {
    // once more where newer programs look for it
    const Exiv2::ExifData &exif = image->exifData();
    Exiv2::XmpData &xmp = image->xmpData();
    const std::pair<const char *, const char *> same[] =
      { { "Exif.Image.Artist", "Xmp.dc.creator" }, { "Exif.Image.Copyright", "Xmp.dc.rights" } };
    for(const auto &[old_key, new_key] : same)
    {
      const auto it = exif.findKey(Exiv2::ExifKey(old_key));
      if(it == exif.end() || it->toString().empty()) continue;
      xmp[new_key] = it->toString();
      changed = true;
    }
  }
  else if(!r->location)
  {
    changed = keep(image->xmpData(), [](const Exiv2::Xmpdatum &d) { return !any(d.key(), XMP_PLACE); });
    changed |= keep(image->iptcData(), [](const Exiv2::Iptcdatum &d) { return !any(d.key(), IPTC_PLACE); });
  }
  if(changed) image->writeMetadata();
  return NULL;
}

} // namespace

extern "C" uint8_t *metadata_filter(const uint8_t *data, const int length, const tt_recipe *r,
                                    const int width, const int height, int *left)
{
  *left = 0;
  if(!data || length <= 0 || r->metadata == TT_METADATA_NONE) return NULL;
  try
  {
    Exiv2::ExifData exif;
    const Exiv2::ByteOrder order = Exiv2::ExifParser::decode(exif, data, length);
    bool changed = keep(exif, [r](const Exiv2::Exifdatum &d) {
      const std::string key = d.key();
      if(r->metadata != TT_METADATA_ALL) return any(key, EXIF_COPYRIGHT) && !d.toString().empty();
      return r->location || !any(key, EXIF_PLACE);
    });
    // darktable tells the size of the picture without its border
    const std::pair<const char *, int> size_now[] = { { "Exif.Photo.PixelXDimension", width }, { "Exif.Photo.PixelYDimension", height } };
    for(const auto &[key, value] : size_now)
    {
      const auto it = exif.findKey(Exiv2::ExifKey(key));
      if(it == exif.end() || it->toInt64() == value) continue;
      *it = (uint32_t)value;
      changed = true;
    }
    Exiv2::Blob blob;
    if(changed) Exiv2::ExifParser::encode(blob, order, exif);
    const size_t size = changed ? blob.size() : length;
    uint8_t *result = size ? (uint8_t *)malloc(size) : NULL;
    if(!result) return NULL;
    memcpy(result, changed ? blob.data() : data, size);
    *left = (int)size;
    return result;
  }
  catch(const std::exception &)
  {
    return NULL; // rather nothing than too much
  }
}

extern "C" const char *metadata_finish(const char *path, const tt_recipe *r)
{
  if(r->metadata == TT_METADATA_NONE) return NULL; // darktable has put nothing there
  try
  {
    if(r->type >= TT_AVIF) return finish_in_place(path, r);
    return r->metadata == TT_METADATA_ALL && r->location ? NULL : finish(path, r);
  }
  catch(const std::exception &)
  {
    return "the metadata could not be written";
  }
}
