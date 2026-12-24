/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/* From the controls the user sees to the settings of darktable's modules. */

#ifndef TIMOR_ADJUST_H
#define TIMOR_ADJUST_H

#include "timor_bridge.h"

#include "develop/blend.h"
#include "develop/develop.h"
#include "develop/imageop.h"

#include "areas.h"

typedef struct adjust_t adjust_t; // one photo's

/* For a photo that was just loaded: adds the user's changes from the library to
 * darktable's modules. Only once for each dev. */
adjust_t *adjust_begin(dt_develop_t *dev);
void adjust_end(adjust_t *a);

const tt_adjust *adjust_start(const adjust_t *a);  // changes nothing
const tt_adjust *adjust_stored(const adjust_t *a); // as the library has it

/* Write the values and the areas into the modules; returns whether that changed anything.
 * Without areas there are none. */
gboolean adjust_apply(adjust_t *a, const tt_adjust *values, const areas_list_t *areas);

/* Everything into the library, in one step: the values and the photo's history,
 * without what only the view uses. Returns what went wrong, or NULL. */
const char *adjust_store(adjust_t *a, const tt_adjust *values, const areas_list_t *areas, gboolean *edited);

/* Only the photo's history, with what the view uses now, for an HDR export. */
void adjust_write_as_shown(adjust_t *a);

/* The first part that is not the same in both, or -1. */
int adjust_first_difference(const tt_adjust *a, const tt_adjust *b);

/* The library's table for all this. */
void adjust_begin_library(void);

/* Values as text, see tt_copy_look(), and the other way round. The text of what is in the
 * library is NULL if nothing was changed. g_free() them. */
char *adjust_look(const adjust_t *a, const tt_adjust *values);
char *adjust_stored_look(dt_imgid_t id);
void adjust_from_look(const adjust_t *a, const char *look, tt_adjust *values);
/* now with these panels, one bit each, as they are in the look. */
void adjust_paste(const adjust_t *a, const tt_adjust *now, const char *look, uint32_t panels, tt_adjust *to);

/* Without numbers that make no sense. The two functions that follow need it so. */
void adjust_valid(tt_adjust *values);

/* What darktable calls a brightness that looks like this one, from black at 0 to white at 1. */
float adjust_as_Jz(float brightness);

/* Masks are blurred by this many pixels of the photo, so that noise does not decide for each
 * pixel whether it belongs. (A mask that follows the photo's edges, "feathering", leaves a
 * seam of the old color around things, and makes a step take twice as long.) In a picture
 * so small that this is less than a pixel, it can be left out: fine is FALSE for that. What
 * is saved must be fine. Returns whether that changed any module. */
#define ADJUST_MASK_BLUR 4.0f
gboolean adjust_refine(adjust_t *a, gboolean fine);
gboolean adjust_refines(const adjust_t *a); // whether there is any such mask

/* darktable leaves the perspective out of a photo that is straight, and takes another way
 * then. While the photo is being straightened it stays on, with an angle that moves no pixel
 * by more than a tenth. What is saved must be without. Returns whether that is new; it counts
 * from the next adjust_apply() on. */
#define ADJUST_LEAST_ANGLE 5e-4
gboolean adjust_lean(adjust_t *a, gboolean lean);
gboolean adjust_is_level(const adjust_t *a); // it is only on because of that

/* The names of the last entry that darktable gives a photo by itself: a raw one, and any other. */
#define OWN_TONE "_builtin_scene-referred default"
#define OWN_TURN "_builtin_auto"

/* What only the view needs: if it can be brighter than white, the point color whose
 * range is to be shown, or -1, and if it shows what is around the crop, too. Returns
 * whether that is new; it counts from the next adjust_apply() on. What is stored must be
 * without the last one. */
gboolean adjust_view(adjust_t *a, gboolean hdr, int shown, gboolean whole);
/* The photo before anything in Frame is done to it. */
const tt_sheet *adjust_sheet(const adjust_t *a);
/* A number that changes when a place in the picture is another place in the photo. */
uint64_t adjust_geometry(const adjust_t *a);
/* What to multiply the values with that the tone curves' modules get now. */
float adjust_scale(const adjust_t *a);

/* How many pixels of the photo around it can change what a pixel becomes. */
float adjust_around(const adjust_t *a);

/* The module a part changes, as bridge_module() knows it. It may not be there yet. */
void adjust_module(const adjust_t *a, const tt_adjust *values, int part, char name[64]);

/* Whether a module uses another one's mask. Then darktable's cache only holds pictures
 * of one size from there on. */
gboolean adjust_uses_masks(const adjust_t *a);
/* The module to keep the input of, so that steps of this one are fast. darktable
 * drops the picture right behind a module that writes a mask. What comes next must
 * not begin there, or it would begin with the whole raw file every time: it begins
 * before the first of these masks. */
dt_iop_module_t *adjust_begins_at(const adjust_t *a, dt_iop_module_t *m);

/* Where a copy with this name would come in the order, or 0 if there is none such. */
int adjust_place(const adjust_t *a, const char *name);

/* A curve works on the picture as it is before all modules with this place in the
 * order or a later one. TT_CURVES is for point color. */
int adjust_order(const adjust_t *a, tt_curve curve);

/* What a slider in darktable's own darkroom does with a new value. basis is how
 * many entries at the beginning of the history have to stay as they are. */
void adjust_commit(dt_develop_t *dev, dt_iop_module_t *m, int basis);
int adjust_basis(const adjust_t *a);

/* The light in which a pixel, or a sum of pixels, would be neutral. rgb is linear,
 * with BT.2020 primaries. */
gboolean adjust_light_of(dt_develop_t *dev, const float rgb[3], float *x, float *y);
/* The light in a picture of 4 floats a pixel, from its brighter parts. */
gboolean adjust_find_light(dt_develop_t *dev, const float *rgb, int width, int height, float *x, float *y);

dt_iop_module_t *bridge_module(dt_develop_t *dev, const char *name);
/* The place of a parameter in params, or in the module's own if that is NULL. */
void *bridge_parameter(dt_iop_module_t *m, void *params, const char *name,
                       dt_introspection_type_t *type);
gboolean bridge_write(void *p, dt_introspection_type_t type, double value);

static inline void *bridge_copy(const void *memory, const size_t length)
{
  return memcpy(g_malloc(length), memory, length);
}

/* ---- for the areas */

areas_t *adjust_areas(const adjust_t *a);

/* What there is to do: panels that are switched off do nothing. */
void adjust_effective(const adjust_t *a, const tt_adjust *from, tt_adjust *to);

/* What a new copy of the module that bridge_module() knows by this name needs to do that.
 * params are its defaults and become its settings; without m and params it is only asked
 * whether there is anything to do. */
gboolean adjust_settings(const adjust_t *a, const char *name, const tt_adjust *effective, dt_iop_module_t *m, void *params);

/* The light in an area, for a module that corrects it. The photo has been corrected for its
 * own light already, so what is left is the difference between the two: the light that has as
 * much more of each cone's color than white as the area's has more than the photo's. Both are
 * the values of an adjust. */
void adjust_put_light(dt_iop_module_t *m, void *params, const float *area, const float *photo);

/* The module that those of the areas in this group come after. */
dt_iop_module_t *adjust_last(const adjust_t *a, areas_group_t group);

/* Another one of darktable's op module, with this name, right after a module. Only on the
 * engine's thread, and never during a render. */
dt_iop_module_t *bridge_new_copy(dt_develop_t *dev, const char *op, const char *name, dt_iop_module_t *after);

/* Masks: for the colors a point color reaches, softness times as soft as usual; for what is not
 * almost gray; and the same as another module's. */
void adjust_reach(dt_develop_blend_params_t *b, const tt_point *point, float softness);
void adjust_colorful(dt_develop_blend_params_t *b);
void adjust_same_mask(dt_develop_blend_params_t *b, const dt_iop_module_t *of, gboolean inverted);

/* From the text of adjust_look(), into values that have what it does not tell. */
void adjust_from_text(const char *text, tt_adjust *values);

#endif
