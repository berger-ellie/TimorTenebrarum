/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* Adjustments for parts of the photo: from the areas the user sees to modules of
 * darktable with masks. */

#ifndef TIMOR_AREAS_H
#define TIMOR_AREAS_H

#include "timor_bridge.h"

#include "develop/develop.h"
#include "develop/imageop.h"

struct adjust_t;
typedef struct areas_t areas_t; // one photo's

/* ---- all areas of a photo, and what is retouched in it. It owns its strokes and shapes */

typedef struct areas_list_t { int count; tt_area area[TT_AREAS]; tt_retouch retouch; } areas_list_t;

areas_list_t *areas_copy(const areas_list_t *list);
/* A copy without what makes no sense, in the order of the ids; or none for NULL. */
areas_list_t *areas_from(const tt_area *areas, int count);
void areas_free(areas_list_t *list);
gboolean areas_same(const areas_list_t *a, const areas_list_t *b);
gboolean areas_same_masks(const tt_area *a, const tt_area *b);
gboolean areas_same_area(const tt_area *a, const tt_area *b); // everything but the adjustments
/* whether it is on and has a mask */
gboolean areas_works(const tt_area *area);
gboolean areas_has_range(const tt_area *area);

/* ---- one photo's */

#define AREAS_RETOUCH "retouch" // the module for it, as bridge_module() knows it

areas_t *areas_begin(const struct adjust_t *a, dt_develop_t *dev);
void areas_end(areas_t *s);
const areas_list_t *areas_stored(const areas_t *s);

/* For adjust_apply(), which has the photo's values, and adjust_refine(). */
gboolean areas_apply(areas_t *s, const areas_list_t *list, const tt_adjust *effective);
gboolean areas_refines(const areas_t *s);
gboolean areas_refine(areas_t *s, gboolean fine);

/* Which areas' masks are drawn with fewer pixels, because a drag changes them: a bit for
 * each id. It counts from the next adjust_apply() on; returns whether that is new. */
gboolean areas_coarse(areas_t *s, uint32_t areas);
gboolean areas_is_coarse(const areas_t *s); // now

/* Into the library, for adjust_store(); returns whether it worked. */
gboolean areas_store(areas_t *s, const areas_list_t *list);
/* A photo's areas as they are in the library, or NULL, and to put them there, for a photo
 * that has the same edits. NULL is none; returns whether it worked. */
char *areas_text(dt_imgid_t id);
gboolean areas_set_text(dt_imgid_t id, const char *text);
gboolean areas_use_forms(const areas_t *s);
/* Without the masks of areas and spots in it: they are made anew. */
void areas_drop_forms(GList **forms);
/* The numbers of these masks in darktable's tables. */
void areas_forms_range(int *first, int *last);
/* What a module needs in the library, if that is something else than in the view, or NULL. */
void *areas_stored_params(const areas_t *s, const areas_list_t *list, dt_iop_module_t *m);

/* The areas' modules work in groups, and those of one area after those of another. */
typedef enum areas_group_t {
  AREAS_NOISE, AREAS_EARLY, AREAS_LUM_SAT, AREAS_LATE, AREAS_GROUPS
} areas_group_t;
/* the last one that is there, or NULL */
dt_iop_module_t *areas_last(const areas_t *s, areas_group_t group);
gboolean areas_has(const areas_t *s, const dt_iop_module_t *m);
/* The module that finds an area's mask for others, if this one needs that, or NULL. */
dt_iop_module_t *areas_mask_of(const areas_t *s, int id);
/* the module that removes haze in an area, or NULL */
dt_iop_module_t *areas_haze_of(const areas_t *s, int id);

/* As adjust_module(), for a part of an area, or for its mask if that is -1. */
void areas_module(const areas_t *s, const tt_area *area, int part, char name[64]);
/* as adjust_order(), for a curve of an area */
int areas_order(const areas_t *s, const tt_area *area, tt_curve curve);

/* As adjust_place(), for those of the areas. */
int areas_place(const areas_t *s, const char *name);

/* How far modules look around a pixel: at least so many pixels, and some a share of the photo's longer
 * side. The largest details are found relative to it. Shadows and the like smooth the brightness over
 * 5 % of it, several times: with less around the view, strong ones looked up to 30 of 256 steps unlike
 * the export (finish_test screen). */
#define AROUND_LEAST 40.0f
#define AROUND_DETAILS 0.04f
#define AROUND_TONES 0.075f

/* How far the areas' modules look, in pixels of a photo with this longer side; as adjust_around(). */
float areas_around(const areas_t *s, float side);

/* A mask over the whole photo as shown, where places tells what is where, for areas without
 * ranges. pixels has a byte for each pixel. */
void areas_picture(const areas_t *s, const tt_area *area, const tt_places *places, int width, int height, uint8_t *pixels);

/* For the library that is open now: darktable asks for the masks' pixels, which are not in
 * files of its own. */
void areas_begin_masks(void);

#endif
