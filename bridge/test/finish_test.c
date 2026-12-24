/*
    Test program for the Timor bridge's curves and point colors. Uses only its public header.
    Copyright (C) 2026 the Timor Tenebrarum contributors.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version. See the LICENSE file.
*/
/* finish_test ENGINE_DIR DATA_DIR WORK_DIR [-v] suite...
 *
 *   look "VALUES" PHOTO OUT.half   one picture as the view gets it, VALUES as in the library and
 *                 "lut=FILE". VIEW="WIDTH HEIGHT ZOOM X Y" in the environment: which part
 *   screen PHOTO [VALUES]   whether the view at 100 % is the same as the export, with each control at a strong
 *                 setting or only with VALUES; and how long the export takes and how much memory
 *   lut PHOTO     files that can be used and others, the copy, and the strength
 *   film PHOTO    every film and paper, the settings, and the way back; needs the film data
 *   hdr PHOTO     what each step leaves of the highlights above white; needs HEADROOM
 *   drag CONTROL "VALUES" PHOTO   how long a slider's steps take, from setting it to having the picture
 *   save "VALUES" PHOTO OUT.tif OUT.xmp   an export and its settings, for darktable-cli
 */

#include "helpers.h"

#include <arpa/inet.h>
#include <fcntl.h>
#include <libproc.h>
#include <sys/mman.h>

static bool values_from(const char *text, tt_adjust *a)
{
  char *copy = strdup(text), *rest = copy, *word;
  bool good = true;
  while((word = strsep(&rest, " ")))
  {
    char *is = strchr(word, '=');
    if(!*word) continue;
    bool known = false;
    if(is) *is++ = 0;
    for(int c = 0; is && c < TT_CONTROLS; c++)
      if(!strcmp(word, tt_control_name(c, NULL, NULL))) { a->values[c] = atof(is); known = true; }
    if(is && !strcmp(word, "lens-name")) // with _ for spaces
    {
      snprintf(a->lens, sizeof(a->lens), "%s", is);
      for(char *c = a->lens; *c; c++) if(*c == '_') *c = ' ';
      continue;
    }
    if(is && !strcmp(word, "lut"))
    {
      const char *problem = tt_add_lut(e, is, a->lut);
      if(problem) printf("%s: %s\n", is, problem);
      known = !problem;
    }
    if(is && !strcmp(word, "film")) { snprintf(a->film, sizeof(a->film), "%s", is); known = true; }
    if(is && !strcmp(word, "paper")) { snprintf(a->paper, sizeof(a->paper), "%s", is); known = true; }
    if(!known) { printf("what is %s?\n", word); good = false; }
  }
  free(copy);
  return good;
}

static void look_at(const char *text, const char *path, const char *out)
{
  if(!open_photo(path)) { failures++; return; }
  tt_adjust a = photo.start;
  if(!values_from(text, &a)) failures++;
  set(&a);
  FILE *f = fopen(out, "wb");
  if(!f) { failures++; return; }
  fwrite(&(int32_t[]){ last->width, last->height }, sizeof(int32_t), 2, f);
  for(int y = 0; y < last->height; y++)
    fwrite((const char *)last->pixels + y * last->bytes_per_row, 8, last->width, f);
  fclose(f);
}

/* -------------------------------------------------------- view and export */

static double footprint(void) // in MB
{
  struct rusage_info_v4 info = { 0 };
  proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&info);
  return info.ri_phys_footprint / 1048576.0;
}

static volatile bool watching;
static double highest;
static void *watch(void *x)
{
  while(watching) { highest = fmax(highest, footprint()); usleep(2000); }
  return NULL;
}

static float encoded(const float v)
{
  const float c = fminf(fmaxf(v, 0.0f), 1.0f);
  return 255.0f * (c <= 0.0031308f ? 12.92f * c : 1.055f * powf(c, 1 / 2.4f) - 0.055f);
}

static int by_value(const void *a, const void *b)
{
  const float x = *(const float *)a, y = *(const float *)b;
  return (x > y) - (x < y);
}

static int RIM = 16;
/* How far the last picture is from the export, in the 256 steps of an ordinary picture:
 * what 999 of 1000 pixels stay under, first without a rim of the view and then in the rim */
static void against(const float *file, const int width, const int height, const int by_x, const int by_y, float inside[2], float *rim)
{
  float *d[2] = { malloc(sizeof(float) * last->width * last->height), malloc(sizeof(float) * last->width * last->height) };
  size_t n[2] = { 0, 0 };
  for(int y = 0; y < last->height; y++)
  {
    const __fp16 *p = (const __fp16 *)((const char *)last->pixels + (size_t)y * last->bytes_per_row);
    for(int x = 0; x < last->width; x++, p += 4)
    {
      const int at_x = x + last->left + by_x, at_y = y + last->top + by_y;
      if(at_x < 0 || at_y < 0 || at_x >= width || at_y >= height) continue;
      const float *q = file + 3 * ((size_t)(height - 1 - at_y) * width + at_x);
      const float rgb[3] = { 1.660491f * p[0] - 0.587641f * p[1] - 0.072850f * p[2],
                            -0.124550f * p[0] + 1.132900f * p[1] - 0.008349f * p[2],
                            -0.018151f * p[0] - 0.100579f * p[1] + 1.118730f * p[2] };
      float most = 0;
      for(int c = 0; c < 3; c++) most = fmaxf(most, fabsf(encoded(rgb[c]) - 255.0f * fminf(fmaxf(q[c], 0.0f), 1.0f)));
      const bool in = x >= RIM && y >= RIM && x < last->width - RIM && y < last->height - RIM;
      d[!in][n[!in]++] = most;
    }
  }
  for(int k = 0; k < 2; k++) qsort(d[k], n[k], sizeof(float), by_value);
  inside[0] = fmaxf(inside[0], n[0] ? d[0][n[0] / 2] : 0);
  inside[1] = fmaxf(inside[1], n[0] ? d[0][n[0] - 1 - n[0] / 1000] : 0);
  *rim = fmaxf(*rim, n[1] ? d[1][n[1] - 1 - n[1] / 1000] : 0);
  free(d[0]);
  free(d[1]);
}

static void screen_at(const char *text)
{
  tt_adjust a = photo.start;
  if(!values_from(text, &a)) failures++;
  tt_set_view(e, &(tt_view){ 1500, 1000, 0, 0.5, 0.5 });
  set(&a);
  char path[1100];
  snprintf(path, sizeof(path), "%s/screen.pfm", work);
  unlink(path);
  pthread_t thread;
  watching = true;
  highest = 0;
  pthread_create(&thread, NULL, watch, NULL);
  const double before = footprint(), start = now_ms();
  tt_export(e, path);
  tt_wait(e);
  const double took = now_ms() - start;
  watching = false;
  pthread_join(thread, NULL);

  const int f = open(path, O_RDONLY);
  const off_t size = f >= 0 ? lseek(f, 0, SEEK_END) : 0;
  const char *content = size > 0 ? mmap(NULL, size, PROT_READ, MAP_PRIVATE, f, 0) : NULL;
  int width = 0, height = 0;
  if(f >= 0) close(f);
  if(!content || sscanf(content, "PF %d %d", &width, &height) != 2) { failures++; printf("  WRONG  no export\n"); return; }
  const float *file = (const float *)(content + size - (off_t)width * height * 12);
  float inside[2] = { 0, 0 }, rim = 0;
  // noise reduction goes by the contrast of what it gets, which is the view here and the
  // whole photo in the export: see the known limits in the README
  float most = a.values[TT_NOISE] > 0 ? 3.0f : 2.0f, half = 2.0f;
  // darktable makes the colors out of the sensor's pattern a little differently if it begins
  // at an odd column (tools/partdiff), as it may in the export of a part of the photo: other
  // values in the finest detail, as good as those of the view. What is one pixel beside its
  // place has half of them far off
  if(strstr(text, "crop") || strstr(text, "straighten") || strstr(text, "vertical=") || strstr(text, "horizontal="))
  {
    most = 25.0f;
    half = 1.5f;
  }
  // also the corners, and places right between two pixels
  static const float places[][2] = { { 0.5, 0.5 }, { 0.2, 0.3 }, { 0.8, 0.75 }, { 0, 1 }, { 1, 0 }, { 0.3, 0.7 }, { 0.6, 0.4 } };
  for(size_t k = 0; k < sizeof(places) / sizeof(*places); k++)
  {
    tt_set_view(e, &(tt_view){ 1500, 1000, 1, places[k][0], places[k][1] });
    tt_wait(e);
    float here[2] = { 0, 0 };
    against(file, width, height, 0, 0, here, &rim);
    if(verbose || here[1] > most || here[0] > half) printf("    at %.1f, %.1f: 999 of 1000 under %.2f\n", places[k][0], places[k][1], here[1]);
    for(int by = 0; (here[1] > most || here[0] > half) && by < 25; by++)
    {
      float moved[2] = { 0, 0 }, other = 0;
      against(file, width, height, by % 5 - 2, by / 5 - 2, moved, &other);
      if(moved[1] < here[1] / 2) printf("      but %.2f if it is moved by %d, %d\n", moved[1], by % 5 - 2, by / 5 - 2);
    }
    for(int i = 0; i < 2; i++) inside[i] = fmaxf(inside[i], here[i]);
  }
  munmap((void *)content, size);
  unlink(path);
  // straightening what a lens has bent can begin the whole photo's export at an odd column too
  // (darktable-cli -d pipe tells), and correcting its dark corners makes the difference that
  // noise reduction has there brighter. Without it the usual limits hold
  if((inside[1] > most || inside[0] > half) && a.values[TT_LENS] == 1)
  {
    most = 25.0f;
    half = 1.5f;
    char without[400];
    snprintf(without, sizeof(without), "%s%slens=0", text, text[0] ? " " : "");
    screen_at(without);
  }
  CHECK(inside[1] <= most && inside[0] <= half, "%s: %.2f steps away, half under %.2f", text, inside[1], inside[0]);
  printf("  %-50s half under %.2f, 999 of 1000 under %5.2f, at the rim %5.2f steps; export %4.1f s, memory %4.0f to %4.0f MB\n",
         text[0] ? text : "nothing", inside[0], inside[1], rim, took / 1000, before, highest);
}

static void screen(const char *path, const char *text)
{
  if(!open_photo(path)) { failures++; return; }
  printf("%s, %s\n", photo.camera, text ? text : "the view at 100 % against the export");
  static const char *const all[] = { "", "texture=100", "texture=-100", "clarity=100", "clarity=-100", "dehaze=60", "dehaze=-60",
    "texture-highs=100 clarity-highs=100", "texture-mids=100 clarity-mids=-100", "texture-lows=100 clarity-lows=100",
    "noise=100", "sharpness=100", "grain=50", "vignette=80",
    "texture=40 clarity=30 dehaze=30 noise=50 sharpness=50 grain=30 vignette=30" };
  if(text) screen_at(text);
  else for(size_t k = 0; k < sizeof(all) / sizeof(all[0]); k++) screen_at(all[k]);
}

/* -------------------------------------------- highs, mids and lows */

static tt_frame *shown(const char *text)
{
  tt_adjust a = photo.start;
  if(!values_from(text, &a)) failures++;
  set(&a);
  return tt_frame_retain(last);
}

/* Texture and Clarity for a part of the brightnesses: the rest stays as it is, and the three parts
 * together do what the sliders for everything do. By how bright a pixel is before it, in stops. */
/* 0 for a pixel that is bright with everything around it, 1 for the middle, 2 for a dark one,
 * and -1 for others. Where one part of the photo ends the change fades out over a few pixels. */
static int part_of(const tt_frame *f, const int x, const int y)
{
  static const float from[] = { 0.88f, 0.47f, 0.0f }, to[] = { 0.99f, 0.53f, 0.15f };
  int in = -1;
  for(int dy = -8; dy <= 8; dy += 4)
    for(int dx = -8; dx <= 8; dx += 4)
    {
      const int at_x = x + dx, at_y = y + dy;
      if(at_x < 0 || at_y < 0 || at_x >= f->width || at_y >= f->height) return -1;
      const __fp16 *p = (const __fp16 *)((const char *)f->pixels + (size_t)at_y * f->bytes_per_row) + 4 * (size_t)at_x;
      const float bright = encoded(0.2627f * p[0] + 0.678f * p[1] + 0.0593f * p[2]) / 255.0f;
      if(in < 0) for(int k = 0; k < 3; k++) if(bright >= from[k] && bright <= to[k]) in = k;
      // the middle varies too much for all to be in it
      if(in < 0 || (in == 0 && bright < 0.8f) || (in == 1 && (bright < 0.35f || bright > 0.65f)) || (in == 2 && bright > 0.25f)) return -1;
    }
  return in;
}

static void parts(const char *path)
{
  static const char *const names[] = { "highs", "mids", "lows" };
  if(!open_photo(path)) { failures++; return; }
  printf("%s, Texture and Clarity by brightness\n", photo.camera);
  for(int clarity = 0; clarity < 2; clarity++)
    for(int amount = -80; amount <= 80; amount += 160)
    {
      const char *what = clarity ? "clarity" : "texture";
      char text[200];
      snprintf(text, sizeof(text), "%s=%d", what, amount);
      tt_frame *before = shown(""), *all = shown(text), *part[3], *sum;
      for(int k = 0; k < 3; k++)
      {
        snprintf(text, sizeof(text), "%s-%s=%d", what, names[k], amount);
        part[k] = shown(text);
      }
      snprintf(text, sizeof(text), "%s-highs=%d %s-mids=%d %s-lows=%d", what, amount, what, amount, what, amount);
      sum = shown(text);
      // how much changes in the darkest, the middle and the brightest pixels: all, each part, and what the sum leaves over
      double did[3][5] = { { 0 } };
      int count[3] = { 0 };
      for(int y = 0; y < before->height; y++)
        for(int x = 0; x < before->width; x++)
        {
          const size_t at = (size_t)y * before->bytes_per_row + 8 * (size_t)x;
          const int in = part_of(before, x, y);
          if(in < 0) continue;
          float value[6];
          const tt_frame *frames[6] = { before, all, part[0], part[1], part[2], sum };
          for(int k = 0; k < 6; k++)
          {
            const __fp16 *p = (const __fp16 *)((const char *)frames[k]->pixels + at);
            value[k] = encoded(0.2627f * p[0] + 0.678f * p[1] + 0.0593f * p[2]);
          }
          count[in]++;
          for(int k = 0; k < 4; k++) did[in][k] += fabsf(value[k + 1] - value[0]);
          did[in][4] += fabsf(value[5] - value[1]);
        }
      for(int in = 0; in < 3; in++)
      {
        if(count[in] < 2000) { printf("  (hardly any %s in this photo)\n", names[in]); continue; }
        for(int k = 0; k < 5; k++) did[in][k] /= count[in];
        const double own = did[in][1 + in], others = did[in][1] + did[in][2] + did[in][3] - own;
        const double limit = 0.12;
        CHECK(fabs(own - did[in][0]) < limit * did[in][0] + 0.02 && others < limit * did[in][0] + 0.02 && did[in][4] < 0.12 * did[in][0] + 0.02,
              "%s %d, %s: %.2f steps for everything, %.2f for these, %.2f for the others, %.2f left over with all three",
              what, amount, names[in], did[in][0], own, others, did[in][4]);
      }
      tt_frame_release(before); tt_frame_release(all); tt_frame_release(sum);
      for(int k = 0; k < 3; k++) tt_frame_release(part[k]);
    }
}

/* -------------------------------------------------------------------- lut */

static char *file_in_work(const char *name)
{
  static char paths[4][1200];
  static int next;
  char *path = paths[next++ % 4];
  snprintf(path, sizeof(paths[0]), "%s/%s", work, name);
  return path;
}

static const char *write_file(const char *name, const void *content, const size_t length)
{
  char *path = file_in_work(name);
  FILE *f = fopen(path, "wb");
  fwrite(content, 1, length, f);
  fclose(f);
  return path;
}

/* what the test's own look does: red and blue change places, all a little darker */
static void own_look(const float rgb[3], float out[3])
{
  out[0] = 0.9f * rgb[2];
  out[1] = 0.8f * rgb[1];
  out[2] = 0.9f * rgb[0];
}

static const char *cube(const char *name, const char *before, const int size, const int colors, const char *end)
{
  char *text = malloc(200 + strlen(before) + (size_t)size * size * size * 40);
  size_t n = sprintf(text, "%s", before);
  for(int k = 0; k < colors; k++)
  {
    const float in[3] = { k % size / (size - 1.0f), k / size % size / (size - 1.0f), k / size / size / (size - 1.0f) };
    float out[3];
    own_look(in, out);
    n += sprintf(text + n, "%.6f %.6f %.6f%s", out[0], out[1], out[2], end);
  }
  const char *path = write_file(name, text, n);
  free(text);
  return path;
}

static uint32_t crc(uint32_t c, const uint8_t *p, size_t n)
{
  for(c = ~c; n; n--)
  {
    c ^= *p++;
    for(int k = 0; k < 8; k++) c = c & 1 ? 0xedb88320u ^ (c >> 1) : c >> 1;
  }
  return ~c;
}

static size_t chunk(uint8_t *to, const char *type, const uint8_t *data, const uint32_t length)
{
  uint32_t n = htonl(length);
  memcpy(to, &n, 4);
  memcpy(to + 4, type, 4);
  if(length) memmove(to + 8, data, length);
  n = htonl(crc(0, to + 4, length + 4));
  memcpy(to + 8 + length, &n, 4);
  return length + 12;
}

/* the same look as a picture, not compressed */
static const char *png(const char *name, const int width, const int height, const int level)
{
  const size_t row = 1 + 3 * width, raw = row * height;
  uint8_t *pixels = calloc(raw, 1), *data = malloc(raw + raw / 60000 * 5 + 100), *file = malloc(raw + raw / 60000 * 5 + 300);
  const int size = level * level;
  for(int k = 0; k < width * height; k++)
  {
    const float in[3] = { k % size / (size - 1.0f), k / size % size / (size - 1.0f), k / size / size / (size - 1.0f) };
    float out[3];
    own_look(in, out);
    for(int c = 0; c < 3; c++) pixels[k / width * row + 1 + k % width * 3 + c] = lroundf(255 * fminf(out[c], 1));
  }
  size_t n = 0;
  uint32_t a = 1, b = 0;
  data[n++] = 0x78; data[n++] = 1;
  for(size_t at = 0; at < raw; at += 60000)
  {
    const uint16_t part = fmin(60000, raw - at), other = ~part;
    data[n++] = at + part == raw;
    memcpy(data + n, &part, 2); memcpy(data + n + 2, &other, 2); memcpy(data + n + 4, pixels + at, part);
    n += 4 + part;
  }
  for(size_t k = 0; k < raw; k++) { a = (a + pixels[k]) % 65521; b = (b + a) % 65521; }
  const uint32_t sum = htonl(b << 16 | a);
  memcpy(data + n, &sum, 4);
  n += 4;
  uint8_t head[13] = { 0, 0, width >> 8, width, 0, 0, height >> 8, height, 8, 2, 0, 0, 0 };
  memcpy(file, "\x89PNG\r\n\x1a\n", 8);
  size_t length = 8;
  length += chunk(file + length, "IHDR", head, 13);
  length += chunk(file + length, "IDAT", data, n);
  length += chunk(file + length, "IEND", head, 0);
  const char *path = write_file(name, file, length);
  free(pixels); free(data); free(file);
  return path;
}

static void refused(const char *path, const char *reason)
{
  char name[TT_NAME];
  const char *problem = tt_add_lut(e, path, name);
  CHECK(problem && strstr(problem, reason) && !name[0], "%s: %s", strrchr(path, '/') + 1, problem ? problem : "accepted");
  if(verbose) printf("         %s\n", problem ? problem : "accepted");
}

static float encoded_sRGB(const float v) { return encoded(v) / 255.0f; }

static void luts(const char *path)
{
  printf("LUT\n");
  if(!open_photo(path)) { failures++; return; }
  const int all = 17 * 17 * 17;
  refused(file_in_work("not there.cube"), "can't be opened");
  refused(write_file("notes.txt", "hello", 5), "Only .cube and .png");
  refused(write_file("words.cube", "hello\nworld\n", 12), "as a 3D LUT");
  refused(write_file("binary.cube", "LUT_3D_SIZE 2\n\0\0", 17), "not a text file");
  refused(cube("one.cube", "LUT_1D_SIZE 17\n", 17, 17, "\n"), "as a 3D LUT");
  refused(cube("huge.cube", "LUT_3D_SIZE 300\n", 17, 10, "\n"), "too large");
  refused(cube("short.cube", "LUT_3D_SIZE 17\n", 17, all - 5, "\n"), "not complete: it has 4908 colors, but should have 4913");
  refused(cube("log.cube", "LUT_3D_SIZE 17\nDOMAIN_MAX 4 4 4\n", 17, all, "\n"), "other brightnesses");
  refused(cube("damaged.cube", "LUT_3D_SIZE 17\n0.1 0.2 nan\n", 17, all - 1, "\n"), "line 2 is not a color");
  refused(png("photo.png", 300, 200, 8), "not a LUT");
  refused(png("narrow.png", 64, 32, 4), "not a LUT");
  refused(write_file("empty.png", "", 0), "can't be read");

  const char *good[] = {
    cube("My look (warm) æøå.cube", "TITLE \"My look\"\n# a comment\n\nLUT_3D_SIZE 17\nDOMAIN_MIN 0 0 0\nDOMAIN_MAX 1.0 1.0 1.0\n", 17, all, "\n"),
    cube("other lines.CUBE", "LUT_3D_SIZE 17\r\nLUT_3D_INPUT_RANGE 0.0000000000 1.0000000000\r\n\r\n", 17, all, " \r\n"),
    png("hald.PNG", 512, 512, 8) };
  tt_adjust a = photo.start;
  a.values[TT_EXPOSURE] = 1;
  set(&a);
  tt_frame *without = tt_frame_retain(last), *looks[3];
  for(int k = 0; k < 3; k++)
  {
    const char *problem = tt_add_lut(e, good[k], a.lut);
    CHECK(!problem, "%s: %s", good[k], problem);
    if(verbose) printf("         %s\n", a.lut);
    set(&a);
    looks[k] = tt_frame_retain(last);
    // against what the look should do with every pixel, as sRGB
    double most = 0, sum = 0;
    int n = 0;
    for(int y = 0; y < last->height; y += 3) for(int x = 0; x < last->width; x += 3)
    {
      const __fp16 *p = (const __fp16 *)((const char *)without->pixels + y * without->bytes_per_row) + 4 * x;
      const __fp16 *q = (const __fp16 *)((const char *)last->pixels + y * last->bytes_per_row) + 4 * x;
#define RGB(p) { encoded_sRGB(1.660491f * p[0] - 0.587641f * p[1] - 0.072850f * p[2]), encoded_sRGB(-0.124550f * p[0] + 1.132900f * p[1] - 0.008349f * p[2]), \
                 encoded_sRGB(-0.018151f * p[0] - 0.100579f * p[1] + 1.118730f * p[2]) }
      const float in[3] = RGB(p), is[3] = RGB(q);
      float out[3];
      own_look(in, out);
      for(int c = 0; c < 3; c++) { const double d = 255 * fabs(is[c] - out[c]); most = fmax(most, d); sum += d; n++; }
    }
    CHECK(sum / n < 1, "%s does what it says: %.2f steps away on average, %.1f at most", strrchr(good[k], '/') + 1, sum / n, most);
    if(verbose) printf("         %.2f steps away on average, %.1f at most\n", sum / n, most);
  }
  CHECK(difference(looks[0], looks[1], NULL) == 0, "two files with the same numbers are the same");

  // the copy is what counts
  for(int k = 0; k < 3; k++) unlink(good[k]);
  tt_close(e);
  tt_wait(e);
  open_photo(path);
  CHECK(!strcmp(photo.adjust.lut, a.lut), "the name is stored: %s", photo.adjust.lut);
  CHECK(difference(looks[2], last, NULL) == 0, "without the file the photo looks the same");
  CHECK(tt_has_lut(e, a.lut) && !tt_has_lut(e, "0123456789abcdef/gone.cube"), "whether a copy is there");

  char name[TT_NAME], before[TT_NAME] = "";
  int count = 0;
  bool sorted = true, own = false;
  for(; tt_lut(e, count, name); count++)
  {
    sorted = sorted && (!count || strcasecmp(strchr(before, '/') + 1, strchr(name, '/') + 1) <= 0);
    own = own || !strcmp(name, a.lut);
    strcpy(before, name);
  }
  CHECK(count == 3 && sorted && own && !name[0], "all %d of them are listed", count);

  a.values[TT_LUT_STRENGTH] = 0;
  set(&a);
  CHECK(difference(without, last, NULL) == 0, "at strength 0 it does nothing");
  a.values[TT_LUT_STRENGTH] = 50;
  set(&a);
  double whole, half;
  difference(without, looks[2], &whole);
  difference(without, last, &half);
  CHECK(half > 0.3 * whole && half < 0.7 * whole, "at 50 it does about half: %.4f of %.4f", half, whole);
  a.values[TT_LUT_STRENGTH] = 100;
  a.values[TT_FINISH] = 0;
  set(&a);
  CHECK(difference(without, last, NULL) == 0, "with the panel off it does nothing");
  a = photo.start;
  strcpy(a.lut, "../../somewhere/else.cube");
  set(&a);
  CHECK(edited == 0, "another folder is not accepted");
  tt_frame_release(without);
  for(int k = 0; k < 3; k++) tt_frame_release(looks[k]);
}

/* ------------------------------------------------------------------- film */

typedef struct { double light, spread, warm, magenta, color; } tone_t;
/* of the last picture: how bright on average, how far apart dark and bright are, red to
 * blue, both to green, and how colorful */
static tone_t tone(void)
{
  double sum[3] = { 0 }, light = 0, squares = 0, color = 0;
  int n = 0;
  for(int y = 0; y < last->height; y += 2) for(int x = 0; x < last->width; x += 2, n++)
  {
    const __fp16 *p = (const __fp16 *)((const char *)last->pixels + y * last->bytes_per_row) + 4 * x;
    const double l = cbrt(fmax(0.2627 * p[0] + 0.678 * p[1] + 0.0593 * p[2], 0));
    for(int c = 0; c < 3; c++) sum[c] += p[c];
    light += l;
    squares += l * l;
    color += fmax(fmax(p[0], p[1]), p[2]) - fmin(fmin(p[0], p[1]), p[2]);
  }
  return (tone_t){ light / n, sqrt(fmax(squares / n - light * light / n / n, 0)), sum[0] / sum[2], (sum[0] + sum[2]) / sum[1], color / n };
}

static void films(const char *path)
{
  if(!open_photo(path)) { failures++; return; }
  printf("%s, films\n", photo.camera);
  tt_adjust a = photo.start;
  a.values[TT_CONTRAST] = 30;
  set(&a);
  tt_frame *without = tt_frame_retain(last), *before = NULL;
  const tone_t normal = tone();
  printf("  %-34s light %.3f  spread %.3f  red/blue %.2f  magenta %.2f  color %.3f\n", "none", normal.light, normal.spread, normal.warm, normal.magenta, normal.color);
  int count = 0, papers = 0;
  const tt_stock *s, *print = NULL, *slide = NULL;
  for(; (s = tt_film(e, count + papers)); s->paper ? papers++ : count++)
  {
    const tt_stock *paper = s->paper ? NULL : tt_film_paper(e, s->id);
    CHECK(!papers || s->paper, "films first");
    CHECK(s->paper || s->slide == !paper, "%s has a paper if it needs one", s->name);
    a = photo.start;
    a.values[TT_CONTRAST] = 30;
    if(!print && !s->paper && !s->slide && !s->gray) print = s;
    if(!slide && s->slide) slide = s;
    snprintf(a.film, sizeof(a.film), "%s", s->paper ? print->id : s->id);
    if(s->paper) snprintf(a.paper, sizeof(a.paper), "%s", s->id);
    set(&a);
    const tone_t is = tone();
    printf("  %-34s light %.3f  spread %.3f  red/blue %.2f  magenta %.2f  color %.3f  %s%s\n", s->name, is.light, is.spread, is.warm, is.magenta, is.color,
           s->slide ? "slide" : s->paper ? "paper" : paper ? paper->name : "", s->gray ? ", gray" : "");
    CHECK(is.light > 0.5 * normal.light && is.light < 1.6 * normal.light, "%s is neither black nor white", s->name);
    CHECK(difference(without, last, NULL) > 0.05 && (!before || difference(before, last, NULL) > 0.002), "%s has a look of its own", s->name);
    CHECK(!s->gray || s->paper || is.color < 0.3 * normal.color, "%s is black and white", s->name);
    if(before) tt_frame_release(before);
    before = tt_frame_retain(last);
  }
  CHECK(count && papers, "%d films and %d papers", count, papers);
  if(before) tt_frame_release(before);
  if(!print) { tt_frame_release(without); return; }

  for(int k = 0; k < 2; k++)
  {
    const tt_stock *film = k ? slide : print;
    if(!film) continue;
    a = photo.start;
    snprintf(a.film, sizeof(a.film), "%s", film->id);
    set(&a);
    tt_frame *plain = tt_frame_retain(last);
    const tone_t was = tone();
    static const struct { int control; float to; int what; } moves[] = {
      { TT_FILM_PUSH, 1, 1 }, { TT_FILM_GLOW, 200, -1 }, { TT_FILM_GRAIN, 200, -1 }, { TT_FILM_SIZE, 18, -1 },
      { TT_FILM_MIST, 60, -1 }, { TT_FILM_EXPOSURE, 1, -1 },
      { TT_PRINT_BRIGHTNESS, 50, 0 }, { TT_PRINT_CONTRAST, 50, 1 }, { TT_PRINT_WARMTH, 50, 2 }, { TT_PRINT_TINT, 50, 3 } };
    for(size_t m = 0; m < sizeof(moves) / sizeof(*moves) - (k ? 5 : 0); m++)
    {
      a.values[moves[m].control] = moves[m].to;
      set(&a);
      const tone_t is = tone();
      const double change[4] = { is.light - was.light, is.spread - was.spread, is.warm - was.warm, is.magenta - was.magenta };
      const char *name = tt_control_name(moves[m].control, NULL, NULL);
      printf("  %s %s %+.0f: light %+.3f  spread %+.3f  red/blue %+.2f  magenta %+.2f\n", film->name, name, moves[m].to, change[0], change[1], change[2], change[3]);
      CHECK(difference(plain, last, NULL) > 0.002, "%s does something", name);
      // contrast turns around middle gray, so a dark photo gets a little darker
      CHECK(moves[m].what == 0 || fabs(change[0]) < (moves[m].control == TT_PRINT_CONTRAST ? 0.05 : 0.03), "%s leaves the photo as bright as it was", name);
      CHECK(moves[m].what < 0 || change[moves[m].what] > 0, "%s goes the way its name says", name);
      a.values[moves[m].control] = photo.start.values[moves[m].control];
    }
    // the settings it replaces do nothing, and the ones after it do
    a.values[TT_CONTRAST] = 80;
    a.values[TT_TONE] = a.values[TT_TONE] == 2 ? 1 : 2;
    set(&a);
    CHECK(difference(plain, last, NULL) == 0, "tone mapping and contrast do nothing with %s", film->name);
    a.values[TT_FINISH] = 0;
    set(&a);
    CHECK(difference(plain, last, NULL) > 0.05, "with the panel off there is no film");
    tt_frame_release(plain);
  }

  // stored, and found again
  a = photo.start;
  a.values[TT_CONTRAST] = 30;
  snprintf(a.film, sizeof(a.film), "%s", print->id);
  snprintf(a.paper, sizeof(a.paper), "%s", tt_film(e, count)->id);
  set(&a);
  tt_frame *with = tt_frame_retain(last);
  a.values[TT_GRAIN] = 60;
  set(&a);
  CHECK(difference(with, last, NULL) == 0, "Grain does nothing on top of a film's own");
  a.values[TT_GRAIN] = 0;
  set(&a);
  tt_close(e);
  tt_wait(e);
  open_photo(path);
  CHECK(!strcmp(photo.adjust.film, a.film) && !strcmp(photo.adjust.paper, a.paper), "film and paper are stored");
  CHECK(difference(with, last, NULL) == 0, "and look the same");
  a.film[0] = 0;
  set(&a);
  CHECK(difference(without, last, NULL) == 0, "without a film everything is as before, bit for bit");
  strcpy(a.film, "no_such_film");
  set(&a);
  CHECK(difference(without, last, NULL) == 0, "a film without data does nothing");
  tt_frame_release(with);
  tt_frame_release(without);
}

static void above_white(const char *path)
{
  static const char *steps[] = { "", "texture=60", "clarity=60", "clarity=-60", "dehaze=50", "dehaze=-50", "noise=80", "sharpness=80", "grain=60",
                                 "vignette=60", "vignette=-60", "lum-sat" };
  if(!open_photo(path)) { failures++; return; }
  printf("%s, brighter than white\n", photo.camera);
  float start = 0;
  double share = 0;
  for(size_t k = 0; k < sizeof(steps) / sizeof(*steps); k++)
  {
    char text[100];
    snprintf(text, sizeof(text), "hdr=1 exposure=2.5 %s", steps[k]);
    tt_adjust a = photo.start;
    // half as colorful in the brightest parts, and gray in none
    const bool is_curve = !strcmp(steps[k], "lum-sat");
    if(is_curve) { text[strlen(text) - strlen(steps[k])] = 0; a.curves[TT_LUM_SAT] = (tt_shape){ 3, { 0, 0.7f, 1 }, { 0, 0, -0.5f } }; }
    if(!values_from(text, &a)) failures++;
    set(&a);
    float most;
    double above;
    tt_frame_brightness(last, &most, &above);
    if(!k) { start = most; share = above; }
    bool numbers = true;
    for(int y = 0; y < last->height; y++)
      for(int x = 0; x < 4 * last->width; x++)
        numbers = numbers && isfinite(((const __fp16 *)((const char *)last->pixels + y * last->bytes_per_row))[x]);
    printf("  %-16s up to %.2f times white, %.1f %% of the photo above it\n", steps[k][0] ? steps[k] : "nothing", most, 100 * above);
    CHECK(numbers && most > 0.6 * start && above > 0.4 * share, "%s keeps the highlights", steps[k]);
  }
}

static void save(const char *text, const char *path, const char *tif, const char *xmp)
{
  if(!open_photo(path)) { failures++; return; }
  tt_adjust a = photo.start;
  if(!values_from(text, &a)) failures++;
  set(&a);
  tt_export(e, tif);
  tt_save_settings(e, xmp);
  tt_wait(e);
}

static void drag(const char *name, const char *text, const char *path)
{
  if(!open_photo(path)) { failures++; return; }
  tt_adjust a = photo.start;
  int control = 0;
  float low = 0, high = 0;
  for(int c = 0; c < TT_CONTROLS; c++)
    if(!strcmp(name, tt_control_name(c, NULL, NULL))) tt_control_name(control = c, &low, &high);
  if(!values_from(text, &a) || low == high) { failures++; return; }
  set(&a);
  tt_focus_control(e, control);
  tt_wait(e);
  tt_drag_began(e);
  float took[40];
  int smaller = 0;
  for(int k = 0; k < 40; k++)
  {
    a.values[control] = low + (high - low) * (0.4f + 0.2f * (k + 1) / 40);
    const double t = now_ms();
    set(&a);
    took[k] = now_ms() - t;
    smaller += last->reduced;
  }
  const double ended = now_ms();
  tt_drag_ended(e);
  tt_wait(e);
  const double sharp = now_ms() - ended;
  qsort(took, 40, sizeof(float), by_value);
  printf("  %-18s %-40s median %3.0f, 95 of 100 under %3.0f, worst %3.0f ms, %2d of 40 smaller, sharp after %3.0f ms\n", name, text, took[20], took[37], took[39], smaller, sharp);
}

static void on_saved(void *c, const char *path, const char *error)
{
  if(error) { failures++; printf("  WRONG  %s: %s\n", path, error); }
}

int main(int argc, char **argv)
{
  if(argc < 5) return 2;
  setlinebuf(stdout);
  char config[1024], cache[1024];
  const char *headroom = getenv("HEADROOM"), *part = getenv("VIEW");
  snprintf(config, sizeof(config), "%s/config", argv[2]);
  snprintf(cache, sizeof(cache), "%s/cache", argv[2]);
  snprintf(work, sizeof(work), "%s", argv[3]);
  const char *options[] = { "--conf", "plugins/imageio/format/tiff/bpp=32", getenv("DEBUG") ? "-d" : NULL, getenv("DEBUG"), NULL };
  const tt_config settings = { .engine_dir = argv[1], .config_dir = config, .cache_dir = cache, .options = options,
                               .library = ":memory:" };
  const tt_callbacks callbacks = { .started = on_started, .opened = on_opened, .frame = on_frame, .saved = on_saved,
                                   .adjusted = on_adjusted, .white = on_white };
  e = tt_start(&settings, &callbacks, NULL);
  if(!e) return 2;
  tt_view view = { 1500, 1000, 0, 0.5, 0.5 };
  if(part) sscanf(part, "%d %d %f %f %f", &view.width, &view.height, &view.zoom, &view.center_x, &view.center_y);
  if(getenv("RIM")) RIM = atoi(getenv("RIM"));
  tt_set_headroom(e, headroom ? atof(headroom) : 1);
  tt_set_view(e, &view);
  tt_wait(e);
  for(int k = 4; k < argc; k++)
  {
    if(!strcmp(argv[k], "-v")) verbose = true;
    else if(!strcmp(argv[k], "look") && k + 3 < argc) { look_at(argv[k + 1], argv[k + 2], argv[k + 3]); k += 3; }
    else if(!strcmp(argv[k], "screen") && k + 1 < argc)
    {
      const bool own = k + 2 < argc && strchr(argv[k + 2], '=');
      screen(argv[k + 1], own ? argv[k + 2] : NULL);
      k += 1 + own;
    }
    else if(!strcmp(argv[k], "parts") && k + 1 < argc) parts(argv[++k]);
    else if(!strcmp(argv[k], "lut") && k + 1 < argc) luts(argv[++k]);
    else if(!strcmp(argv[k], "film") && k + 1 < argc) films(argv[++k]);
    else if(!strcmp(argv[k], "hdr") && k + 1 < argc) above_white(argv[++k]);
    else if(!strcmp(argv[k], "drag") && k + 3 < argc) { drag(argv[k + 1], argv[k + 2], argv[k + 3]); k += 3; }
    else if(!strcmp(argv[k], "save") && k + 4 < argc) { save(argv[k + 1], argv[k + 2], argv[k + 3], argv[k + 4]); k += 4; }
    else { printf("unknown suite %s\n", argv[k]); failures++; }
  }
  tt_frame_release(last);
  tt_stop(e);
  printf("%d checks, %d wrong\n", checks, failures);
  return failures > 0;
}
