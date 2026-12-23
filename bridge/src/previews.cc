/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/


/* The pictures a camera puts into its raw files. */

#include "timor_bridge.h"

#include <exiv2/exiv2.hpp>

#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <memory>

#include "common/darktable.h"

extern "C" bool tt_preview(const char *path, int32_t at_least, void **data, size_t *length,
                           int32_t *width, int32_t *height)
{
  try
  {
    std::unique_ptr<Exiv2::Image> image(Exiv2::ImageFactory::open(path));
    // Exiv2 reads metadata in one thread at a time; darktable has a lock for it
    dt_pthread_mutex_lock(&darktable.exiv2_threadsafe);
    try
    {
      image->readMetadata();
    }
    catch(...)
    {
      dt_pthread_mutex_unlock(&darktable.exiv2_threadsafe);
      throw;
    }
    dt_pthread_mutex_unlock(&darktable.exiv2_threadsafe);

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
