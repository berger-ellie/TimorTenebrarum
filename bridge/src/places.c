/*
    Timor bridge: darktable's image engine as a small C library.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/

/*
 * The nearest town to a place on the globe, from a list on this computer: nobody
 * is asked where the user's photos were taken. The list has one line for each town,
 * from south to north: latitude, longitude, inhabitants, country, region and name,
 * with tabs between them. Lines that begin with # are remarks.
 */

#include "places.h"

#include "common/darktable.h"

#include <math.h>
#include <pthread.h>

#define KM 111.2      // in a degree of latitude
#define FARTHEST 100. // km from the edge of a town that still gives its name to a photo
#define LARGEST 25.   // km from the middle of the largest city to its edge

typedef struct _town_t
{
  float latitude, longitude;
  float radius; // km
  place_t place;
} _town_t;

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER; // for all of these
static char *file, *text;
static GArray *towns; // NULL until somebody asks

void places_folder(const char *folder)
{
  pthread_mutex_lock(&lock);
  g_free(file);
  file = g_build_filename(folder, "places.txt", NULL);
  pthread_mutex_unlock(&lock);
}

static void _read(void)
{
  towns = g_array_new(FALSE, FALSE, sizeof(_town_t));
  if(!file || !g_file_get_contents(file, &text, NULL, NULL)) return; // then there are only numbers
  for(char *line = text, *next; line && *line; line = next)
  {
    next = strchr(line, '\n');
    if(next) *next++ = 0;
    char *part[6] = { line };
    int parts = 1;
    for(char *c = line; *c && parts < 6; c++)
      if(*c == '\t')
      {
        *c = 0;
        part[parts++] = c + 1;
      }
    if(line[0] == '#' || parts < 6) continue;
    // a city of a million is about 12 km from its middle to its edge
    const double radius = 0.012 * sqrt(g_ascii_strtod(part[2], NULL));
    const _town_t town = { .latitude = g_ascii_strtod(part[0], NULL), .longitude = g_ascii_strtod(part[1], NULL),
                           .radius = CLAMP(radius, 1., LARGEST),
                           .place = { .country = part[3], .region = part[4], .name = part[5] } };
    g_array_append_val(towns, town);
  }
}

/* the first town that is not south of this */
static guint _first(const double latitude)
{
  guint low = 0, high = towns->len;
  while(low < high)
  {
    const guint middle = (low + high) / 2;
    if(g_array_index(towns, _town_t, middle).latitude < latitude) low = middle + 1;
    else high = middle;
  }
  return low;
}

static const _town_t *_nearest(const double latitude, const double longitude, const double farthest)
{
  const double reach = (farthest + LARGEST) / KM, narrow = MAX(cos(latitude * M_PI / 180.), 0.01);
  const _town_t *best = NULL;
  double least = farthest;
  for(guint k = _first(latitude - reach); k < towns->len; k++)
  {
    const _town_t *town = &g_array_index(towns, _town_t, k);
    if(town->latitude > latitude + reach) break;
    double east = fabs(town->longitude - longitude);
    if(east > 180.) east = 360. - east; // around the date line
    east *= narrow;
    if(east > reach) continue;
    const double distance = KM * hypot(east, town->latitude - latitude);
    // Inside several of them it is the one whose middle is nearest for its size, so a suburb
    // can win against its city, but only close by. Outside of all it is the nearest edge.
    const double far = distance < town->radius ? distance / town->radius - 1. : distance - town->radius;
    if(far < least)
    {
      least = far;
      best = town;
    }
  }
  return best;
}

place_t places_near(const double latitude, const double longitude)
{
  place_t place = { "", "", "" };
  if(!(fabs(latitude) <= 90.) || !(fabs(longitude) <= 180.)) return place;
  pthread_mutex_lock(&lock);
  if(!towns) _read();
  // nearly always there is one close by, and that is found much faster
  const _town_t *town = _nearest(latitude, longitude, 5.) ?: _nearest(latitude, longitude, FARTHEST);
  pthread_mutex_unlock(&lock);
  if(town) return town->place;
  char numbers[64];
  snprintf(numbers, sizeof(numbers), "%.0f° %s, %.0f° %s", fabs(latitude), latitude < 0 ? "S" : "N",
           fabs(longitude), longitude < 0 ? "W" : "E");
  place.name = g_intern_string(numbers);
  return place;
}
