/*
    Test program for the Timor bridge: edits that a forced quit left half written.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.

  usage: half_test ENGINE_DIR WORK_DIR make FOLDER   imports the photos and edits most of them
         half_test ENGINE_DIR WORK_DIR start         only starts, which mends what has to be mended
         half_test ENGINE_DIR WORK_DIR load          opens each photo
  half-test.sh runs it.
*/

#include "helpers.h"

static void edit(const int32_t id, const int which)
{
  tt_open_photo(e, id);
  tt_wait(e);
  if(!opened || which == 5) return; // the last one stays as it is
  tt_adjust a = photo.adjust;
  if(which != 3)
  {
    a.values[TT_EXPOSURE] = 0.3f;
    a.values[TT_CONTRAST] = 10.0f * which - 20.0f;
    a.values[TT_SHADOWS] = 40.0f;
    a.curves[TT_CURVE_RGB] = (tt_shape){ 3, { 0.0f, 0.4f, 1.0f }, { 0.0f, 0.5f, 1.0f } };
  }
  if(which == 1) a.values[TT_TURN] = 3;
  if(which == 2) a.values[TT_LENS] = 1.0f - photo.start.values[TT_LENS];
  if(which == 4) a.values[TT_STRAIGHTEN] = 5.0f;
  tt_set_adjust(e, id, &a);
  tt_wait(e);
  if(which < 2) return;
  tt_area area = { .id = 1, .on = true, .feather = 30, .opacity = 100, .name = "Sky", .mask_count = 1 };
  area.adjust = photo.start;
  area.adjust.values[TT_EXPOSURE] = -0.5f;
  area.masks[0] = (tt_mask){ .kind = TT_LINEAR, .use = TT_ADD, .values = { 0.5f, 0.1f, 0.5f, 0.45f } };
  tt_set_areas(e, id, &area, 1);
  tt_wait(e);
}

int main(int argc, char **argv)
{
  if(argc < 4) return 2;
  setlinebuf(stdout);
  char config[1024], cache[1024], library[1024];
  snprintf(config, sizeof(config), "%s/config", argv[2]);
  snprintf(cache, sizeof(cache), "%s/cache", argv[2]);
  snprintf(library, sizeof(library), "%s/library.db", argv[2]);
  // what darktable does with the library, for half-test.sh
  const char *options[] = { "-d", "sql", NULL };
  const tt_config settings = { .engine_dir = argv[1], .config_dir = config, .cache_dir = cache, .library = library,
                               .options = strcmp(argv[3], "load") ? NULL : options };
  const tt_callbacks callbacks = { .started = on_started, .opened = on_opened, .frame = on_frame, .adjusted = on_adjusted };
  e = tt_start(&settings, &callbacks, NULL);
  if(!e) return 2;
  tt_set_headroom(e, 1);
  tt_set_view(e, &(tt_view){ 900, 600, 0, 0.5, 0.5 });
  tt_wait(e);
  if(!strcmp(argv[3], "make") && argc > 4) tt_import(e, argv[4]);
  tt_wait(e);
  int32_t count;
  tt_item *items = tt_library(e, &count);
  for(int k = 0; k < count; k++)
  {
    if(!strcmp(argv[3], "make")) edit(items[k].marks.id, k);
    else if(!strcmp(argv[3], "load")) { tt_open_photo(e, items[k].marks.id); tt_wait(e); }
  }
  tt_items_free(items, count);
  tt_close(e);
  tt_wait(e);
  tt_frame_release(last);
  tt_stop(e);
  return 0;
}
