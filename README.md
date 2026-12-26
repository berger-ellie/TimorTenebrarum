# Metus Obscura

A photo editor for the Mac with darktable's engine and an interface of its own. Timor Tenebrarum was the name it began with:
this repository, names in the code and the app's data folder still have it.

So far it can do Culling: import a folder, or copy the photos from a memory card; look at the photos in a grid, one by
one, two side by side, or several at once; put similar shots into stacks; mark them with stars, color labels,
tags and Reject; filter them, also by where they were taken; and rename them, already during the import if you like. And it can do Adjust: crop, straighten, perspective and lens
correction, white balance, light, presence, curves, color, black and white, noise, sharpness, film looks, LUTs, grain,
a vignette, scopes, and the look of one photo for many others. Edit does the same for a part of the photo, and removes what
should not be there. One photo can have several versions, and a look can be saved under a name. And it can export, with recipes and a queue that works in the background. A
separate test app shows one photo with one Exposure slider.

Photos stay where they are. Nothing in their folders is changed, with one
exception: Rename changes the names of files, and only when it is asked to. (Export and the import from a card can be told to put
files there, but they never replace one.) Nothing on a memory card is ever changed. Marks
and adjustments are kept in the app's own library. Sidecar files (`.xmp`) are neither read nor
written.

| Folder | What it holds |
| --- | --- |
| `patches/` | the changes to darktable, as small as possible |
| `bridge/` | a C library that runs darktable's engine without its GTK interface; Swift can import it. `include/timor_bridge.h` describes it |
| `mac/Timor/` | the app |
| `mac/Test/` | the test app: one slider |
| `mac/Shared/` | used by both: the engine for Swift, and the photo view, drawn with Metal |
| `mac/MetusObscura.icon` | the app's icon, from Icon Composer, which is a part of Xcode |
| `film-data.sh` | fetches the data for the film looks, once, before the app is built |
| `object-data.sh` | fetches the model that finds objects, in the same way |
| `place-data.sh` | fetches the names of towns for the filter Place, in the same way |

## Culling

| View | What it does | Key |
| --- | --- | --- |
| Grid | all photos | Cmd+1, Esc |
| Single | one photo, as large as fits | Cmd+2, Return |
| Compare | the favorite stays on the left, the arrow keys change the challenger | Cmd+3 |
| Survey | the selected photos next to each other | Cmd+4 |

Keys in all views: 0 to 5 for stars, X to reject, Delete to remove from the
library (never from the disk), Cmd+T to add a tag, Cmd+F to search, Cmd+Z to
undo. In the large views also Z or a click for 100 %, P for focus peaking, J for
"Show clipping" and O for "Show original", which is the photo without its adjustments, as the camera
made it; in Compare, F makes the challenger the favorite.

With several photos selected in the grid, Single and Compare go through those
only. Zoom and position are the same for all photos on screen, and stay when
the next one comes.

Filters under one heading and under different ones all have to match; several
values of the same kind, such as two cameras, mean either of them. A set of
filters can be saved as a smart album. Albums are in `smart-albums.json` in the
data folder.

"Name the colors…" gives the five color labels names, such as "To the client" for Red. The name is then used wherever the
label is: "To the client (red)". The names go for the whole library and are in `app.json` in the data folder.

### Raw files with a JPEG or HEIF

Many cameras can write a JPEG or a HEIF next to each raw file. The two are one photo here: they take one place in the grid, count as one, and have
one set of stars, labels and tags. What is shown, edited and exported is the raw file. The sidebar says so: `DSCF0042.RAF + HIF`. The same goes for
a raw file with both.

- They belong together if they are in the same folder, have the same name (ending `.jpg`, `.jpeg`, `.hif`, `.heic` or `.heif`), and were taken at the same
  moment. A JPEG or HEIF without its raw file is an ordinary photo, and a TIFF or PNG always is.
- Rename, the import from a card and "Remove from library" always take all of them.
- In a library from before this was so, the raw file gets the stars, label, tags and stack of the other file if it has none itself. The photo
  only stays rejected if both files were.
- A JPEG or HEIF that was edited before stays a photo of its own, so that no edits disappear. After "Reset all" and a restart it is one with the raw file.
- A JPEG or HEIF that another program, or this one, has made from the raw file into the same folder under the same name looks the same from outside, and is hidden too
  when that folder is imported. It is a photo of its own if it has another name or another folder.

The library knows these files too, in darktable's list of photos, and the table `main.timor_pairs` says which of them are not shown
(`bridge/src/pairs.c`, and `_pair` in `library.c`).

### Stacks

A stack is a group of photos that takes one place in the grid, for example a burst, or ten tries at one portrait. Select them and
press Cmd+G.

| Key in the grid | What it does |
| --- | --- |
| Cmd+G | makes one stack of the selected photos. A stack that is already among them grows, and keeps its top |
| S | opens or closes the stack. A click on its label does the same |
| T | puts the selected photo on top |
| Shift+Cmd+G | unstacks |

- The top is the photo that is shown when the stack is closed. A new stack takes the one with the most stars, and of a raw file and its
  JPEG the raw file. If the top is rejected while the filters hide rejected photos, or if it is removed, the next one is there instead.
- A closed stack counts as its top: stars, labels, tags, a pasted look and an export are for that one only. The bar says
  how many photos are inside stacks, and Export offers to take all of them. Rename always takes all.
- Filters look at every photo. A stack shows only those that match, and one that is alone then looks like any other photo.
- Compare and Survey on one closed stack show what is in it.
- A stack stays where its first photo is. All stacks are closed after a restart.
- Making and changing stacks are steps to undo.

"Stack similar shots…" finds them: photos of one camera that were taken at most 1 second to 5 minutes apart and, if you like, look
alike. The grid shows them on a lighter ground, and the bar says how many stacks that would be, before anything changes. A raw file, its JPEG and their versions count as one
shot. macOS compares the pictures (the Vision framework), on the Mac itself.

`Stacks.swift` has the rules, without a window or an engine. The library keeps the stacks in the table `main.timor_stacks`, and not in
darktable's own groups, which darktable also uses for a raw file with its JPEG and for duplicates.

### Place names

The filter Place knows the nearest town for photos that know where they were taken, for example "Bergen, Norway", and "Dayton, Ohio, United States".
Farther than 100 km from any town it only says about where on the globe that was: "79° N, 12° E". The app asks nobody on the internet:
the names are in a file that `place-data.sh` puts next to the engine once (see Building), and without it there are only
such numbers. A photo in a quarter of a large city belongs to the city.

### Versions

"New version" (Cmd+D, in Culling, Adjust and Edit) makes one more version of each selected photo, for example one in color
and one in black and white. It begins as the photo is now and then has its own adjustments, areas, retouching, stars, color label
and tags. There is still only one file, and nothing is written next to it.

- All versions of a photo are next to each other. They are called "Version 1", "Version 2" and so on, or by a name, which
  Search also finds. The menu under the photo's name goes from one to the other, also if the filters hide it.
- Making, naming and removing are steps to undo.
- "Remove" takes out only the selected versions, or all of them with "Remove all versions".
- Rename changes the file's name once, and all versions follow.
- A photo that was removed comes back when its folder is imported again before the app is closed, with the versions that went
  last. If one of its versions is still there, an import changes nothing.
- An exported file has the version at the end of its name: `IMG_0042 Black and white.jpg`, or `IMG_0042 version 2.jpg`. The
  first version has nothing unless it has a name.

In darktable's terms a version is a duplicate. `bridge/src/versions.c` copies what the library has about the photo, in one
transaction, and not darktable's own function: that one looks for `.xmp` files in the folder.

## Import

Import… (Cmd+I) takes one or more folders. Photos that are on the Mac or on another disk stay where they are, and the library
only remembers where that is.

If the folder is on a memory card, the photos are copied first. A card is a disk that can be taken out, or a folder as cameras make it: one
that is called `DCIM`, or has one in it. The window asks for a few things, and has them as they were the last time:

- **Copy to**: a folder. **Subfolder**: made for you, from the same blocks as new names, and usually from the date and the job name, such as
  `2026-12-24_Harbor`. Photos of two days go to two folders.
- **Names**: as on the card, or new ones with a pattern (see Renaming). Every folder has its own numbers, and they go on after the last one
  that is there. If a name is in use already, the photo gets a number after it.
- A list shows every photo with its new place before anything is copied, and the button says how many there are and how large.

"Add them where they are" is there too, for a folder that only looks like a card.

What one can rely on:

- The card is only read. Files that belong together, such as a raw file with its JPEG and its sound, go to the same folder with names that match.
- Each file is first written with a hidden name, read again from the disk, and compared with what the card gave (SHA-256). Only then it
  gets its name. No file is ever replaced: macOS itself refuses a name that is taken.
- The photos show in the grid while the others are still being copied. One can mark them at once. Rename waits until the copy is done.
- If the card is pulled out, the disk is full, or the app or the Mac stops halfway, all photos that have a name are whole, and the rest
  is still on the card. Importing the card again goes on there.
- Photos that are in the library already are left out, also when they have been renamed or moved to another folder since. The window says
  how many. They are recognized by the name they had on the card, their size, and both ends of the file.
- There has to be room for all photos, and 1 GB must stay free.
- Movies that don't belong to a photo stay on the card, because the app is for photos. The window says how many.

`Card.swift` looks at the card, `CopyPlan.swift` decides on folders and names, and `Copier.swift` copies. A list of what goes where is in
`copies/` in the data folder until the copy is done. The choices of the window are in `app.json`.

## Renaming

Rename… (Cmd+R) is about the selected photos, or about all that are shown if only
one is selected, with everything that is inside their stacks. A new name is made of blocks with text between them: capture
date and time, camera, lens, original name, sequence number, job name and stars.
Patterns can be saved; they are in `name-patterns.json` in the data folder.

- Files that belong together keep names that match: a raw file, its JPEG, what the
  camera wrote with it (`.wav`, `.mov`, `.thm` and others), and other programs' edits
  (`.xmp`, `.dtdata`, `.pp3`, `.arp`, `.dop`, `.on1`). darktable's second versions follow its own
  way: `name_01.ext.xmp`. Only the names of these files are looked at.
  `Sidecar.swift` is the one place that knows them.
- A darktable with its own library finds a photo by its name. It keeps the edits
  in the `.xmp` file, but has to import a renamed photo again.
- Endings never change. Characters that macOS, Windows or common servers don't
  accept become dashes. The window says so, and also what is used for values that a
  photo doesn't have.
- Everything is checked before the first file changes, and Rename is off while two
  files would get one name. No file is ever replaced: macOS itself refuses a name
  that is taken.
- A list of all old and new names is on the disk before the first file changes
  (`renames/` in the data folder). If the app or the Mac stops halfway, the next
  start finishes the rename, or goes back if that is not possible, and says what
  happened. The last ten renames can be undone, also after a restart.

Import has a checkbox for it: "Give the new photos other names". The same window then opens while the import runs. The names can be
chosen meanwhile, and the files change after the last photo is there. Photos that were in the library before keep their names. Without
the checkbox an import changes no file. Photos from a card get their new names while they are copied, and the card keeps the old ones.

`NamePattern.swift` makes names, `RenamePlan.swift` finds what stands in their way,
and `Renamer.swift` changes the names. Only this and `Copier.swift`, which adds files, change anything in a photo folder.

## Adjust

It opens the photo that is selected in Culling, and the row at the bottom goes
through the same photos: all that are shown, or only the selected ones if there are
several. Every change is stored at once.

| Key | What it does |
| --- | --- |
| ← → | the photo before, the next one |
| Z, or a click on the photo | 100 % and back; drag or scroll to move it |
| O | the original and back |
| J | show clipping |
| C, and Return when done | crop |
| Shift+Cmd+C, Shift+Cmd+V, Shift+Cmd+R | copy the look, paste it, reset all |
| Cmd+Z, Shift+Cmd+Z | undo and redo; one drag is one step |

A slider can be dragged (with Shift in smaller steps), its number can be typed, and
a double-click on its name sets it back. Undo works across Culling and Adjust and
goes to where the change can be seen. It lasts until the app is closed; the
adjustments stay.

**Frame.** While cropping, the whole photo is there: drag a corner, a side, or the photo itself. The crop never leaves the
picture, also after straightening and perspective, and it can be opened again at any time; the file stays as it is.
"Draw a level line" straightens by a line along something that should be level or upright. Under Perspective, "Auto"
looks for such lines itself, and says so if there are too few.

**Lens correction** names the lens that was found. It is on by itself only for raw photos that have no edits yet and whose lens is
known. JPEGs start without it, as most cameras have corrected them already, and photos that were
edited before Frame existed stay as they are. If the lens is not known, "Choose lens" has all that fit the camera, with and without
an adapter, and asks for the focal length if the file doesn't tell it.

**The look of one photo for others.** "Copy look" takes everything that was changed in a photo, and "Paste look" gives it to
all selected ones, here and in Culling. "Choose panels" says which parts; Frame and a white balance that is "As shot" are
off at first. A panel that is turned on but has no changes is set back in the other photos. "Reset all" takes the changes away.
Areas and retouching belong to one photo: all of this leaves them alone.
Each is one undo step, and can be stopped on the way.

**Saved looks.** "Save look…" keeps the changes of a photo under a name, with the panels one chooses. "Saved looks" lists them; a click gives one
to all selected photos in the same way as "Paste look", and the list stays open to try the next. They can be renamed, replaced and
deleted there. They are in `looks.json` in the data folder.

**Curves.** A click on the line adds a point, a drag moves it (with Shift in smaller
steps), a double-click or Delete removes it, and the numbers below can be typed. The end
points move too. "Pick from photo" puts a point where the clicked place lies on the
curve; while the pointer is over the photo, a mark shows that place. "Larger" gives the
curve more room. The gray shape behind it is the photo's own histogram on the same axis.

**Point color.** "Pick a color", then a click in the photo, makes a swatch with the color's name.
There can be eight. While the pointer is over Range, everything it leaves alone is gray.

**Show clipping** paints red what is too bright and blue what is too dark to have any detail left, in Culling, Adjust and Edit. It goes by the
finished picture, with everything that was changed, and never gets into a file or a small picture.

**LUTs.** "Choose a file…" takes a `.cube` file, or a `.png` that is a Hald CLUT. The app
keeps a copy of its own in the data folder (`config/luts/`), so the look stays if the file is moved.

### What the controls do in darktable

`bridge/src/adjust.c` turns the app's numbers into darktable's settings, and is the
only place that knows both. 0 is always what darktable does by itself.

**Frame**

| Control | darktable's module |
| --- | --- |
| Crop, Shape | crop |
| Straighten, Perspective | rotate and perspective: rotation, and the vertical and horizontal lens shift. 100 is a shift of 1 |
| Rotate, Flip | orientation, on top of what the camera wrote into the file |
| Lens correction | lens correction, with the Lensfun database, or with what the camera wrote into the file |

`crop.c` knows where each point of the file ends up, keeps the crop inside the picture, and works without the engine.
`upright.c` is Auto: it finds lines with the line detector that comes with darktable (LSD), and looks for the
smallest change that makes most of them upright or level. darktable's own search needs its window and starts from random
numbers. `lens.c` looks a lens up, and `looks.c` does the pasting.

**Light**

| Control | darktable's module |
| --- | --- |
| Tone mapping | Smooth: sigmoid; Filmic: filmic rgb; AgX: agx. Exactly one is on |
| Exposure | exposure, added to what darktable gives a raw photo |
| Contrast | the contrast setting of the chosen tone mapping. At 100 it is 1.87 times (sigmoid), 1.72 times (filmic rgb) or 1.79 times (agx) its default, which makes the slope at middle gray 1.7 times as steep in all three. At -100 it is that much smaller, but filmic rgb has a least contrast, which is reached there |
| Highlights, Shadows | tone equalizer, both together |
| Brightness in nine steps | the same tone equalizer, on top of these two |
| Whites, Blacks | a `rgb curve` of its own, right after the tone mapping or the film |

Highlights and Shadows are curves in stops from middle gray, which hardly moves (a tenth of a stop at most):

| Slider | begins at | all of it from | change at 100 |
| --- | --- | --- | --- |
| Highlights | -0.3 | +3.3 | 1.9 stops |
| Shadows | +0.3 | -3.3, and up to 40 % less from there to -6.3 | 1.9 stops |

The tone equalizer can't do more than 2. It gets the result at its nine points and follows edges, so there are no halos.

The nine steps are its nine points, one stop apart, from 4.8 stops below middle gray to 3.2 above it. What is darker than the first or
brighter than the last changes like it. 100 is 1.5 stops at the step's own brightness, about 1 stop one stop away, and 0.2 two
stops away. The module draws a smooth curve through its points, and through a single one that stands out it swings
as far to the other side next to it, by up to 1.8 stops. So each step also moves its neighbors a little (`_steps` in `adjust.c`): then nothing goes the
other way by more than 0.1 stops, and one step alone never makes something darker brighter than what was brighter before.

Whites and Blacks move the ends of the finished picture, here from 0 for black to 1 for white in even steps as
the eye sees them. Middle gray, everything on the other side of it, and the colors stay as they are:

| Slider | at -100 | at 100 |
| --- | --- | --- |
| Whites | white becomes 0.82 | 0.86 becomes white |
| Blacks | everything below 0.11 becomes black | 0.125 becomes 0.265, but black stays black |

In HDR what is brighter than white gets brighter or darker by the same factor as white.

Each of the four curves rises everywhere, so every combination of them does: what is brighter stays brighter, but for what
Whites and Blacks turn all white or black. Steps that go in opposite directions next to each other can turn that around.

In the first version all four were in the tone equalizer and did much less, Whites and Blacks at most 8 and
5 of 100 steps of brightness. Values from then are read as those that look the same now (`FIRST` in `adjust.c`), and at the first
start the photos that have them are stored again.

**White balance**

darktable's modern way has two steps: `white balance` stays at the camera's daylight
values, which the demosaicing and the highlights need, and `color calibration` adapts the colors to
the light. The app only changes the second one. Temperature and Tint are a point near the
curve of glowing bodies (CIE 1960, tint in units of 1/3000), as in other photo
programs. As shot is what the camera has measured, in these numbers.

| Light source | Temperature | Tint |
| --- | --- | --- |
| Daylight | 5500 | +10 |
| Cloudy | 6500 | +10 |
| Shade | 7500 | +10 |
| Tungsten | 2850 | 0 |
| Fluorescent | 3800 | +21 |
| Flash | 5500 | 0 |

Auto takes the average of the photo in which bright colors count more ("shades of
gray"). darktable's own automatic method answered daylight for every photo tried.

**Color**

The wheels, Vibrance, Saturation, and "Where shadows and highlights begin" are `color
balance rgb`. A wheel at 100 goes as far as darktable's own sliders show.

**Tone curves**

RGB is one `rgb curve` with linked channels, Red, Green and Blue together are a second one
right behind it: one instance can only do one or the other. "Preserve color" is that
module's setting of the same name: "max RGB", the brightest of a color's three parts. By
luminance, as in the first version, dark reds and blues glowed when the shadows were lifted;
edits from then keep that look. `rgb curve` ends at white and only
guesses above it. When the view is HDR, the bridge therefore makes the picture darker before
and brighter after the curves (two instances of `exposure`), so nothing is cut off, and
above the last point everything gets brighter or darker by the same factor. The library and exports
always have the curves for SDR. Chroma is `saturation curve`: how colorful a color becomes, from how colorful it was.

**Color curves**

The three hue curves are one `color zones` in front of the tone mapping, with a mask that
leaves grays alone. `color equalizer` was compared with it on real photos: it has less color
noise, but only eight fixed places on the hue axis (a bump can't be narrower than about 60°),
broke saturated neon colors into flat and black areas, and takes 38 ms instead of 3. Sat vs Sat and Sat
vs Lum are one `saturation curve`; Lum vs Sat is `color zones` after the tone mapping, where
everything above SDR white follows the right end of the curve, as the tone curves do. Softness blurs a curve along its axis
and keeps its height; the line in the panel is the result.

**Point color**

Each color is one `color balance rgb` with a mask on hue, colorfulness and lightness. All
ranges look at the photo as it was before the first point color. Where an earlier point color
reaches the hues of a later one, the later one gets its mask from an instance of `exposure` that
changes nothing else; otherwise it finds its range itself, which is faster. So overlapping
points add up, in any order. The masks are blurred by 4 pixels of the photo, so noise does not
decide which pixels belong. Masks that follow the photo's edges ("feathering") were tried: they
leave a seam of the old color around things, and double the time of a step.

**Black and white**

Red, Green and Blue are the gray mix in `color calibration`. In photos that become black and white
from now on, the mix is a second instance after the color curves and Point color, so Hue vs Lum
and Point color work like a color filter. Photos from before keep the mix in the first instance, which White
balance uses too, and their look. Both ways give the same gray as long as no color is changed in between.
0 is as bright as the eye sees a color. At 100 red and green count 8 times
as much and blue 32 times, at -100 as many times less, and the three always add
up to the same, so gray things keep their brightness. Black and white
has a tone mapping and a contrast of its own.

**Presence**

Texture and Clarity each work on everything, and on highs, mids and lows alone.

| Control | darktable's module |
| --- | --- |
| Texture | contrast & texture, the medium and the fine band: details of about 20 and 3 pixels in a photo 7000 pixels wide |
| Clarity | contrast & texture, the coarse band, about 100 pixels and more, with a little of the medium one |
| Dehaze | haze removal, from -100 (more haze) to +100 |

Highs, Mids and Lows are three more instances of contrast & texture right after the first, each with darktable's own mask by
brightness (its Jz). The three masks add up to the whole photo, so the same number in all three is what "All" does. As seen
on screen, Lows end between 20 and 45 % of the way to white, and Highs begin between 55 and 80 %. The masks are blurred by 4
pixels of the photo, so noise does not decide what is bright. An instance only exists while its tab has a number that is not 0.

The bands follow edges, so there are no halos. Below 0 they are weaker than above, which softens
skin without making it look like wax.

Haze removal needs the haziest color of the photo and how far one can see in it, and darktable
measures both in the picture that is rendered, which on screen is a smaller one or only a part. The bridge looks
for them itself in all that is kept of the photo, at full size, and the fourth patch lets the module use them. So 100 %
looks like the export. The search goes through the photo in pieces of less than a tenth of a second while nothing else is
going on (`haze.c`), and finds what darktable does within a thousandth. A first, coarse one runs as soon as a photo
is open in Adjust, so the first drag of Dehaze has something to go by. During a drag nothing is searched.

**Detail and finish**

| Control | darktable's module |
| --- | --- |
| Noise reduction | denoise (profiled), wavelets, separately for brightness and color. How much noise there is comes from darktable's measurements of the camera at that ISO |
| Sharpening | sharpen; 100 is an amount of 1.5. Radius is in pixels of the photo |
| Film look | spektrafilm, in place of the tone mapping and its contrast |
| LUT | LUT 3D, after the tone mapping, for sRGB |
| Grain | grain. Size 0 to 100 is ISO 200 to 6400 on darktable's slider. Off with a film, which has its own |
| Vignette | vignetting, as wide and as high as the photo. Above 0 it is darker |

Noise and sharpness can only be judged at 100 %, and the panel says so. A LUT and a film only know
SDR, and the panel says that too.

A film look starts with the light in front of the camera: the film is exposed and developed, and
then printed on paper, or seen as it is if it is a slide. The tone mapping and Contrast are off
meanwhile and keep their values. Without the film data (see Building) the app has no film menu.

| Setting | What it is in spektrafilm |
| --- | --- |
| Print brightness, Print contrast | print exposure, the other way round, up to one stop; print contrast, up to twice or half |
| Print warmth, Print tint | the yellow and the magenta filter |
| Light on the film | film exposure. The print makes up for it ("auto print exposure"), so the look changes and the brightness does not. Slides have no print, and Exposure does the same for them |
| Development | push/pull, without the stop less light that belongs to it in darktable: only more or less contrast. With the missing light, strong reds became flat patches |
| Glow around lights, Grain of the film | halation and grain; 100 is what the film has |
| Film size | film format, the long side in millimeters. Grain and glow are larger in a photo from smaller film |
| Mist filter | diffusion filter: light parts glow softly into dark ones, as with a mist filter in front of the lens |

### Scopes

One or two are in the sidebar, or all four in a window of their own, which can be on a second screen. The app remembers which, and where
the window was. Closing it brings the scopes back.

Histogram, waveform, parade and vectorscope are calculated by darktable's own source
files (`src/libs/scopes/`), which the bridge compiles without changes. When nothing moves, they
show darktable's own preview picture, as in darktable; during a drag they show the
picture on screen. In HDR the scales use the PQ curve up to 16 times white,
and white is marked.

"Show clipping" has the limits of darktable's own warning in its mode "any RGB channel": too bright is a pixel with
red, green or blue at 99.99 %, and too dark is one with all three at 12.69 stops under white, in sRGB. darktable starts with
"full gamut", which also marks strong colors that are not bright at all. The bridge notes it for each pixel when it cuts the
finished picture for the screen, in the fourth value, and the window paints it. In HDR white is not the limit, but the
brightest that the picture can have: where Smooth and AgX end on this screen, or without a tone mapping what an HDR file can
hold. Filmic, a film and a LUT end at white in HDR, too. Smooth comes close to its end but hardly ever reaches it, so little is
marked with it even in a very bright photo; the same goes for darktable's warning.
Culling looks at the picture that it shows. For a photo without changes that is the camera's own, which can be brighter or darker than the one in Adjust.

## Edit

An area is a part of the photo with adjustments of its own, like a sky or a face. The list shows all of
them, the last one on top, with a small picture of the mask and what has been changed. A photo can
have 16. "Retouch" is always the last line: what is healed and cloned there happens before everything else.

| An area from | How |
| --- | --- |
| Object | click on it, or drag a box around it. More clicks add to it, and with Option they take away |
| Brush | paint; Option erases |
| Linear gradient | drag from where everything is selected to where nothing is |
| Radial gradient | drag from the middle outwards |
| Shape | click its corners, or draw around it |
| Color range, Brightness range | click a color, or set from where to where |

Up to eight of these can be one area: each adds to those before it, takes something away, or keeps only what is
in both. Every area has Feather, Opacity and Invert. Red shows where it is until something is adjusted, and
then when asked for.

| Key | What it does |
| --- | --- |
| M | shows the mask, or where the spots are, and hides it |
| Delete | removes the chosen area, the last corner of a shape, or the chosen spot |
| [ and ] | a smaller or larger brush |
| Esc | stops what the mouse is for, and then closes the area |

**Retouch.** Heal brings the texture of another place and keeps the light and color that are there; Clone brings
all of it. Click on a spot, or paint a line. Where the picture comes from is found automatically: a place nearby
that goes on well at the edge. Drag the dashed outline to choose another one, or press "Another place".

### What an area does in darktable

`bridge/src/areas.c` gives each area modules of its own for what it changes, all with the same mask. They are the same
modules that Adjust uses, with two exceptions: Contrast is the one of `color balance rgb`, because a photo can only
have one tone mapping, and areas have none of Adjust's black and white, film, grain and vignette. Each area sees the
colors of the photo and not what another area made of them, so color ranges don't depend on the others.

While a range is dragged, the mask shown over the photo is made from a smaller picture, so that it keeps up with the mouse;
the exact one follows as soon as the drag ends. The photo and the export always use the exact one.

darktable gets masks as pictures that the app draws (`masks.c`, and the patch 0005 for darktable). So a mask costs the
same however much was painted, and is the same in the export. All places are kept as parts of the picture that the camera
recorded; areas stay on their things if the photo is cropped or straightened later. Areas and spots are lines of text in a table
of the app's library (`timor_areas`), and in the export queue they are in a file next to the frozen edits.

`timor_edits` has a row for each photo that has areas, spots or changes in Adjust. It says how many entries of the photo's
history darktable made by itself; all others are made anew when the photo is opened. Until December 2026 a photo with nothing
but areas had no row, so areas that were switched off or deleted came back. Such photos are repaired once, at the first start
(`looks_correct_areas()`).

The entries that darktable made by itself must never change, as they are what the photo is without changes. darktable changes the
last entry in place if the same module changes again, so `adjust_commit()` closes the photo's own ones first. Until December 2026 it didn't:
where Contrast, the tone mapping, a film or the turn of a JPEG was changed first, that could not be taken back once the photo had been closed.
`adjust_begin()` puts such an entry right, and `looks_correct_first()` has these photos stored again once, at the first start.
They keep their look: opened again, a contrast of 45 had been added to a first one of 30, so it is 75 now. Only a contrast that
was set back to 0 is really 0 now.

darktable deletes and writes back a photo's history each time it loads it, and before the patch 0006 that was not one
transaction: a forced quit in between left a photo without the end of its history. `looks_correct_half()` finds such photos
once, at the first start: what is there does not fit `history_end`, or the last of the engine's own entries is missing. They become
photos that nobody has opened, get the engine's own entries anew, and the user's come from the text in `timor_edits` and
`timor_areas`, which has all of them. A photo from before there was lens correction stays without it.

Objects are found by "Segment Anything 2.1", a model that runs on this Mac and that darktable uses, too (`objects.c`). It looks at the
photo once, when Object is chosen. That takes about a second and 2 GB of memory on the CPU of an M4, where Apple's CoreML
took 5 to 15 seconds and 8 GB. What it finds is kept as a picture with the area, so neither opening the photo again nor an
export asks the model a second time. After a minute without a click its memory is free again.

Heal and Clone are darktable's `retouch` (`spots.c`).

| File | What it does |
| --- | --- |
| `Areas.swift` | which area is chosen, and what the mouse is for |
| `MaskTools.swift` | the red, the handles and the brush on the photo |
| `Retouching.swift` | the same for spots |
| `EditView.swift`, `RetouchView.swift` | the panels |

## Export

The tab has three columns: the photos, the recipes, and the queue. The photos are those that Culling
shows, or the selected ones if there are several. A recipe is everything about how photos are
delivered: the kind of file, size, quality, color, name, folder and metadata. Every ticked recipe
makes one file of every photo, and "Add to queue" makes one job for each recipe.

- A job keeps the recipe and the photos' edits as they were when it was added, so one can go on editing, and
  change recipes. "Export again" takes the edits as they are now.
- Jobs can be paused, moved, removed and tried again, and the whole queue can be paused. What is finished stays.
- Everything about the queue is on the disk before it is shown (`export/` in the data folder). After quitting, a crash or
  a power cut, the next start goes on with the photo that was not finished. No photo is
  left out or made twice.
- A file gets its name only when it is complete and has been opened once to look at its size. If the name is taken,
  the recipe says what happens; a photo from the library is never replaced.
- Purpose fills in the other settings. Color is sRGB for the web, Adobe RGB for prints, and ProPhoto RGB for
  TIFFs with 16 bits, unless the recipe says otherwise; the profile is in the file.
- A border is even, or fills the photo up to a shape such as 4:5. The size that a recipe asks for is the size with
  the border; at full size the photo keeps every pixel and the border is added around it.
- A watermark is a text or a picture. It is saved once and can be in many recipes; its size follows the photo's.
- HDR files (AVIF, HEIF, JPEG XL) hold highlights that are brighter than white, in Rec. 2020 with the PQ curve and white
  at 203 nits. They are made with the tone mapping of the HDR view.
- "Copyright only" keeps the creator and copyright, and "None" nothing at all. Where a photo was taken is left out
  unless the recipe asks for it. darktable's list of edits is never in a file.

The files are made by a second process, which is the same program, started with `--export-helper`
(`ExportHelper.swift`). It opens a library in memory, so it can't harm the real one, and makes one file at a time. If
a photo brings it down, or takes longer than ten minutes, the queue starts it once more for this photo, and
then goes on with the next one and says so. When there is nothing left to do it ends, and its memory is free again.
`deliver.c` in the bridge makes the file with darktable's own export, so the pixels are the same;
`border.c` works out the sizes, and `metadata.cc` takes out what a recipe does not want.

| File | What it does |
| --- | --- |
| `Recipe.swift` | the settings, what a purpose fills in, names and folders |
| `ExportQueue.swift` | the jobs, on the disk and one photo after the other |
| `ExportHelper.swift` | the second process, and the app's end of it |
| `ExportView.swift` | the tab |
| `RecipeLook.swift` | the preview, and the settings for borders and watermarks |
| `Watermark.swift` | draws a watermark, for the preview and for the files |

## Building

You need a Mac with Apple silicon, Xcode, and
[micromamba](https://mamba.readthedocs.io) or conda for the libraries that
darktable uses. Nothing is installed outside the folder you work in. The
commands are for zsh; start in this repository.

**1. Folders**

```sh
export WORK=$PWD/build
export DEPS_PREFIX=$WORK/deps ENGINE_BUILD=$WORK/engine-build ENGINE_PREFIX=$WORK/engine
export BUILD_DIR=$WORK/app DATA_DIR=$PWD/data
mkdir -p $WORK
```

**2. Libraries**

```sh
micromamba create -y -p $DEPS_PREFIX -c conda-forge --override-channels \
  gtk3 glib exiv2 json-glib libsecret librsvg sqlite lcms2 libjpeg-turbo libpng \
  libtiff libcurl libxml2-devel pugixml imath openexr libjxl libwebp libavif \
  libheif libraw openjpeg portmidi iso-codes imagemagick icu lua=5.4 sdl2 sdl3 \
  libarchive onnxruntime-cpp llvm-openmp cmake ninja pkg-config gettext perl \
  perl-xml-parser cmocka adwaita-icon-theme hicolor-icon-theme zlib dav1d
export PATH=$DEPS_PREFIX/bin:/usr/bin:/bin:/usr/sbin:/sbin
export PKG_CONFIG_LIBDIR=$DEPS_PREFIX/lib/pkgconfig:$DEPS_PREFIX/share/pkgconfig
export CC=/usr/bin/clang CXX=/usr/bin/clang++
```

Two more are built from their source: Lensfun, which also brings the lens database, and intltool.

```sh
mkdir -p $WORK/sources && cd $WORK/sources
curl -fLO https://github.com/lensfun/lensfun/archive/refs/tags/v0.3.4.tar.gz
curl -fLO https://launchpad.net/intltool/trunk/0.51.0/+download/intltool-0.51.0.tar.gz
shasum -a 256 -c <<'SUMS'
dafb39c08ef24a0e2abd00d05d7341b1bf1f0c38bfcd5a4c69cf5f0ecb6db112  v0.3.4.tar.gz
67c74d94196b153b774ab9f89b2fa6c6ba79352407037c8c14d5aeb334e959cd  intltool-0.51.0.tar.gz
SUMS
tar -xzf v0.3.4.tar.gz && tar -xzf intltool-0.51.0.tar.gz
cmake -G Ninja -S lensfun-0.3.4 -B lensfun-build -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX=$DEPS_PREFIX -DCMAKE_INSTALL_NAME_DIR=$DEPS_PREFIX/lib \
  -DCMAKE_INSTALL_RPATH=$DEPS_PREFIX/lib -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DPYTHON=OFF \
  -DINSTALL_PYTHON_MODULE=OFF -DINSTALL_HELPER_SCRIPTS=OFF -DBUILD_TESTS=OFF \
  -DBUILD_FOR_SSE=OFF -DBUILD_FOR_SSE2=OFF
cmake --build lensfun-build && cmake --install lensfun-build
( cd intltool-0.51.0 && ./configure --prefix=$DEPS_PREFIX PERL=$DEPS_PREFIX/bin/perl && make install )
cd -
```

**3. darktable, with the patches**

```sh
git clone https://github.com/darktable-org/darktable.git $WORK/darktable
cd $WORK/darktable
git checkout bc1c87af7a22fb3920799fa7f7a2e84f5dd9af70
git submodule update --init src/external
git apply ../../patches/*.patch
LDFLAGS="-L$DEPS_PREFIX/lib -Wl,-rpath,$DEPS_PREFIX/lib" ./build.sh --install \
  --build-generator Ninja --build-type Release \
  --build-dir $ENGINE_BUILD --prefix $ENGINE_PREFIX -- \
  -DCMAKE_PREFIX_PATH=$DEPS_PREFIX -DCMAKE_IGNORE_PREFIX_PATH=/opt/homebrew \
  -DUSE_GRAPHICSMAGICK=OFF -DUSE_IMAGEMAGICK=ON -DUSE_AI=ON -DUSE_MAP=OFF \
  -DUSE_GMIC=OFF -DUSE_OPENCV=OFF -DUSE_CAMERA_SUPPORT=OFF
cd -
```

**4. Film data** (optional; without it there are no film looks)

```sh
DOWNLOADS=$WORK/film-data ./film-data.sh
```

It downloads 8.5 MB from
[darktable-org/darktable-spektrafilm](https://github.com/darktable-org/darktable-spektrafilm) at commit
`b15cfe18fb35ec15084f78c986b0ebc730338e6e`, checks every file against the checksums there, and puts
them next to the engine. It is the only step that fetches film data: the app never downloads anything.
See Licence for what may be done with it.

**5. The model for objects** (optional; without it areas can't be made from objects)

```sh
DOWNLOADS=$WORK/object-data ./object-data.sh
```

It downloads 170 MB from [darktable-org/darktable-ai](https://github.com/darktable-org/darktable-ai), release 5.8.0, and
checks it against the checksum that is in the script. The app never downloads it by itself.

**6. Place names** (optional; without them the filter Place only knows degrees)

```sh
DOWNLOADS=$WORK/place-data ./place-data.sh
```

It downloads 35 MB, the release 3.0.2 of [geonamescache](https://pypi.org/project/geonamescache/), checks it against the
checksum that is in the script, and makes a list of 228,000 towns from it (8 MB).

**7. The bridge and the app**

```sh
bridge/build.sh
mac/build.sh        # or: mac/build.sh Test
open "$BUILD_DIR/Metus Obscura dev.app"
```

This app finds the engine and the libraries where they were built, so it needs
these folders. Its settings, cache and library stay in `DATA_DIR`; it does
not touch an installed darktable.

**8. An app that runs on its own** (optional)

```sh
RELEASE=1 mac/build.sh   # "Metus Obscura.app" and not "Metus Obscura dev.app", see there
mac/package.sh install
```

It puts the engine, the libraries and all data into a copy of the app, about half a gigabyte, and the
copy into `/Applications`, in place of an earlier one, also of one that was called Timor. If that is open, it waits
until you quit it. Without `install` the copy stays in `$BUILD_DIR/package`. This one keeps its settings, cache and library in
`~/Library/Application Support/Timor`, so tests of other builds can't reach them, and a newer version
finds them again. It is not signed by a known developer, so another Mac won't open it without asking.

## Testing

The library, without a window: import, marks, undo, a restart, a crash, and
that a folder with raw and `.xmp` files stays exactly as it was. It needs a
folder with a few raw files, which it copies, and a new folder to work in.

```sh
WORK_DIR=$WORK/library-test bridge/test/library-test.sh raw-files
```

That no photo is left with half of its edits when the program is stopped while it loads photos (which takes the patch 0006),
and that photos are mended that an earlier version left like that. One of the six should be a JPEG:

```sh
WORK_DIR=$WORK/half-test bridge/test/half-test.sh a.nef b.arw c.cr2 d.cr3 e.raf f.jpg
```

The filters, smart albums and the rules for stacks, without a window and without the engine:

```sh
WORK_DIR=$WORK/filter-test mac/Tests/filter-test.sh
```

Stacks and places in the library, without a window: undo, versions, removal, a restart, and the nearest town. It makes its own
pictures, in a new folder. The second run checks what the first one left, and the third needs the place names:

```sh
$BUILD_DIR/stacks_test $ENGINE_PREFIX $WORK/stacks-test first
$BUILD_DIR/stacks_test $ENGINE_PREFIX $WORK/stacks-test again
$BUILD_DIR/stacks_test $ENGINE_PREFIX $WORK/places-test places
```

Raw files with a JPEG or HEIF, without a window: import, marks, removal, and a library from before they were one photo. It makes its own files:

```sh
WORK_DIR=$WORK/pairs-test bridge/test/pairs-test.sh
```

Versions, without a window: that a copy has everything its photo has and then goes its own way, names, undo, renaming, import and a
restart. It makes its own pictures, in a new folder. The second run checks what the first one left:

```sh
$BUILD_DIR/versions_test $ENGINE_PREFIX $WORK/versions-test first
$BUILD_DIR/versions_test $ENGINE_PREFIX $WORK/versions-test again
```

Renaming, on made-up files: patterns, clashes, swaps, undo, and forced quits at
every step. Then the same with real photos and the real library, on copies:

```sh
WORK_DIR=$WORK/rename-test mac/Tests/rename-test.sh
WORK_DIR=$WORK/shoot-test mac/Tests/shoot-test.sh raw-files
```

Copying from a memory card, on made-up files: folders and names, photos that were copied before, cards and disks that fail, and
forced quits at every step. Plain folders stand in for the card, so macOS asks for nothing:

```sh
WORK_DIR=$WORK/copy-test mac/Tests/copy-test.sh
```

What the library does with copied photos, with a few raw files, which are only read, and a new folder:

```sh
$BUILD_DIR/card_test $ENGINE_PREFIX $WORK/card-test raw-files
```

The app, in its window: it imports a folder, scrolls, presses keys that only the
app gets, checks the marks, writes a report, and closes. Use a new `TIMOR_DATA_DIR`,
and more than 200 photos for `--keys`, `--check` and `--speed`. `--resize` makes the window
larger during the import, and then small, tall and narrow. `--views` and
`--filters` test the large views, the filters, tags and removal; `--cull 10`
works for ten minutes and watches the memory. `--rename` tries the window for new
names, and `--stage` culls, tags, renames and undoes a whole shoot: only for copies,
because the last rename stays until a start with `--undo-rename`. With `--compare` and the
`marks.txt` of an earlier run it checks that marks, tags and albums are still
there, also after a run that ended with `--kill`.

```sh
TIMOR_DATA_DIR=$WORK/test-data "$BUILD_DIR/Metus Obscura dev.app/Contents/MacOS/Metus Obscura" \
  --self-test report-folder --import photo-folder --scroll --keys 48 --check
```

Adjust, without a window: the curves of the sliders, white balance, black and
white, opening, storing, undoing, and scopes. `export` writes a picture and an
`.xmp` file with random settings, and `darktable-cli` has to make the same
picture from the file, bit for bit. The start of the program tells all its suites.

```sh
$BUILD_DIR/adjust_test $ENGINE_PREFIX $BUILD_DIR/test-data output-folder \
  curves contrast white gray photo photo.nef
```

Adjust, in the app: `--adjust` moves every slider and wheel with the mouse, `--adjust-speed`
measures the time from the mouse to the screen, `--adjust-many 50` edits
50 photos in a row, `--adjust-looks NAMES` writes pictures of every slider, and
`--adjusted edits.txt` checks after a restart, or after `--kill`, that every number is
still there. It finds a photo by its id and a number by its control's name; files that version 229 wrote have neither, and are still read. `--curves` tries every curve, the picker, and Point color, and `--curves-speed`
measures them, alone and with everything in use; `--only "one,RGB,Chroma"` or
`--only "all,RGB"` measures some of them. `--more-speed` measures where the most is going on: the third of four areas,
Highs with numbers in all tabs of Presence, a drag with the scopes in their window, and the mist filter. `--only areas,presence,scopes,mist`
picks some of these, and `--photos NAME,NAME` the photos.

Curves and Point color, without a window, on made-up gray scales and color fields. `speed`
and `clicks` need a photo:

```sh
$BUILD_DIR/curves_test $ENGINE_PREFIX $BUILD_DIR/test-data work-folder \
  tone color points gray places masks photo.nef speed photo.nef
```

`ONLY=0` measures only the first curve, with everything in use, and `TIMOR_TIMES=1` tells
what each picture took and why it was made.

Presence, and Detail and finish, without a window. `screen` compares what is on screen at 100 % with
the export and tells how much memory the export took; `lut` tries good and broken files; `hdr`
looks at what each step leaves of the highlights; `parts` checks that Highs, Mids and Lows change only their part of the photo:

```sh
$BUILD_DIR/finish_test $ENGINE_PREFIX $BUILD_DIR/test-data work-folder screen photo.nef
HEADROOM=4 $BUILD_DIR/finish_test $ENGINE_PREFIX $BUILD_DIR/test-data work-folder hdr photo.nef
$BUILD_DIR/finish_test $ENGINE_PREFIX $BUILD_DIR/test-data work-folder parts photo.nef
```

In the app, `--finish` tries the LUT files and `--finish-speed` measures these sliders: alone, with all of
them in use, and at 100 %.

Edit, without a window, mostly on pictures that the test makes: every kind of mask, that an area does what the same slider does to the
whole photo, that everything is the same when the photo is opened again and in the export, healing and cloning, and finding
objects. The program's own text lists its suites. `stored` makes up areas from a number, so another number is another test:

```sh
$BUILD_DIR/areas_test $ENGINE_PREFIX $BUILD_DIR/test-data work-folder \
  masks ranges follow photo.nef same photo.nef stored 1 photo.nef places photo.nef framed photo.nef alone photo.nef retouch spots photo.nef \
  paste photo.nef other.nef objects speed photo.nef
```

In the app, `--edit` makes areas and spots with the mouse and the keys, in the first photo of an import. It needs a second photo
to open in between.
Frame, and the look of many photos, without a window. `numbers` needs no photo; `sizes` compares the engine's pictures with what
`crop.c` says, `upright` tilts photos and lets Auto find it, `thin` makes long strips in small windows, and `paste` pastes,
undoes, stops and resets. One suite at a time, then its photos; `lens` and `choose` are the others:

```sh
$BUILD_DIR/frame_test $ENGINE_PREFIX $BUILD_DIR/test-data work-folder paste photo.nef other.nef
```

Show clipping, compared with darktable's own warning pixel by pixel, and in HDR. The first run writes darktable's pictures into the work folder:

```sh
TIMOR_CLIPPING=1 $BUILD_DIR/clipping_test $ENGINE_PREFIX $BUILD_DIR/test-data work-folder photo.nef
$BUILD_DIR/clipping_test $ENGINE_PREFIX $BUILD_DIR/test-data work-folder photo.nef
```

In the app, `--clipping` tries it in Adjust and Edit, and measures a drag with and without it.
In the app, `--frame` crops, turns and straightens with the mouse, `--frame-speed` measures that, `--lens` chooses lenses, `--looks` copies and pastes, and
`--looks-many 500` does it with 500 photos and watches the window meanwhile. `--saved-looks` saves, applies and replaces looks
with a name, `--stacks` makes, opens, changes and undoes stacks, names the color labels, and tries Show original if a photo is edited
(such as after `--adjust-many 3`), `--stacked stack.txt` checks after a
restart what that one left, `--similar` looks for similar shots and lists how different the pictures are, `--pairs` tries a folder of raw files with their
JPEGs or HEIFs, which it also renames and names back: only for copies, and `--import-rename FOLDER` imports
a folder with new names, which changes its files: only for copies. `--import-card FOLDER --copy-to FOLDER` takes a folder with `DCIM` in it
for a card and copies its photos to the other one, which should be empty: it stops halfway, goes on, and tries it once more when all are there.
`--leave-copying` is ended the hard way in the middle, and a start with `--go-on-copying` finishes what that one left. `--versions` makes, names, shows and removes versions, in Culling and Adjust. It leaves one, so that a
second start with `--compare` can see if it is still there.

Export, without a window: sizes, colors, borders, watermarks, HDR and metadata of all kinds of files, that the pixels are those of the
engine's own export, and what is said when something is wrong:

```sh
WORK_DIR=$WORK/deliver-test bridge/test/deliver-test.sh photo.nef
```

In the app, `--shoot` takes a whole shoot from the import to finished JPEGs: stars, one photo adjusted, its look for the
others, some crops, and two recipes. `--camera-speed` measures the same few things for an import of one camera, to compare
cameras.
In the app, `--export` tries recipes, borders, a watermark, HDR, names, pausing, trying again, edits that change meanwhile, a second process that
is killed, and a photo whose file is gone, with the first photos of an import. `--export-leave 6 --kill` pauses a batch with one photo missing and ends the app in the
middle, and a start with `--exported 6` and the same report folder checks that every file is there once.

Editing, without a window: speed, memory, errors, exports. The program's own text lists
its commands.

```sh
$BUILD_DIR/bridge_test $ENGINE_PREFIX $BUILD_DIR/test-data gpu view 3600 1932 0 .5 .5 \
  open photo.nef edit bridge/test/heavy.edit drag 120 8.3 memory export out.tif
```

Editing, in the test app: it opens for about a minute, moves the slider by itself with
events that only the app gets, writes a report, and closes.

```sh
"$BUILD_DIR/Metus Obscura test.app/Contents/MacOS/Metus Obscura test" --self-test photo.nef report-folder \
  --edit bridge/test/heavy.edit --drags 6 --seconds 4
```

## How the grid stays fast

- Thumbnails are the previews that cameras put into their files. The engine
  only draws one if there is none, or if the photo has adjustments. The camera's
  can look different from the photo once it is opened, which starts from the raw
  data, so a thumbnail can change more at the first adjustment than the slider does.
- A mark counts at once in memory and is written to the library behind that.
- Only the rows on screen exist as views. Pictures load in the background, the
  ones on screen first, and a fast scroll drops what it has passed.

## How the large views stay fast

- They show the picture that the camera put into the file, decoded by the Mac's
  JPEG hardware. The next photos are prepared ahead of time.
- Many cameras only store a small one. When a photo is shown at 100 % and there
  are not enough pixels, the engine makes a full picture from the raw data, which
  takes up to a second for 24 megapixels; until then the small one stays, with the words "Loading
  full detail…". The engine's picture can have other colors and contrast than
  the camera's, so it can visibly change at that moment.
- Pictures stay in graphics memory as they are; zooming only moves them.

## How a slider stays fast

- The engine has its own thread. A newer value replaces older ones that have
  not started, and the window never waits.
- The input of the module being changed stays in memory, so a step only
  repeats the work from there on.
- If a step at full size takes more than 32 ms, a drag is shown at half or a
  third of the size. The full size follows when the drag stops. The engine tries the sizes
  while the pointer rests on a control, and remembers what the photo needed.
- The engine doesn't wait for the GPU after every module. The third patch removes the waits that were left. But the
  memory for all modules can then be in use at once, which would be more than 11 GB for a photo of 46 megapixels. So
  exports wait, and so does every picture that begins with all of the photo's pixels (`bridge_large_picture()`):
  thumbnails, Single at full size, masks, and the sharp picture at 100 %.
- Single's full picture gets the graphics card first, and the search for the haze stops meanwhile (`bridge_whole_photo()`). Of two
  pictures that need the card at once, darktable makes the later one on the processor. With everything in use that took 16
  seconds and not 4.
- After a drag the sharp picture comes first, and then the exact scopes.
- The size that a drag needs is prepared first when the pointer rests on a control, before
  the sharp picture and the histogram. The bridge remembers what a step of each control took.
- Thumbnails in the background wait until nothing was changed for a while.
- Straightening and perspective need another part of the photo for each angle, and darktable would read the raw file
  again for each. A drag keeps one picture that is a little larger instead, and turns that.
- A change in an area only does again what comes after it. What is kept is checked by `areas_test steps`: after a drag
  the picture has to be the one that the photo has when it is opened again.
- Masks are not blurred in a drag's picture if it is so small that this can't be seen. What is saved
  and exported always has it.
- At 100 %, a film or the mist filter looks at less around the view than in darktable (`film_around()`), which leaves out
  only light too faint to be seen. With the mist filter on 36 mm film this is a quarter of the pixels, for every step before the
  film too, and saves as much memory.
- During a drag, a picture goes to the screen without waiting for its next refresh.
- Steps that are out of date leave darktable's cache at once. Otherwise they
  fill it and push out the picture that every step starts from.

## Known limits

- Movies are not copied from a memory card, except short ones that belong to a photo.
- An import includes subfolders. If the end of a raw file is missing, the import
  says so. This can't be told for Panasonic's `.rw2` files.
- Photos can't be searched for after a move yet, or after another program renamed
  them.
- If a photo's folder is on a disk that can't be reached, a rename that was
  interrupted there waits for the next start with that disk.
- Removing a photo can be undone until the app is closed.
- Titles and descriptions come from the files and can't be changed yet.
- Survey shows at most 24 photos.
- Next to the edge of the view at 100 %, Texture and Clarity can be up to one of 256 steps different from
  the export, because the photo beyond the edge is only looked at as far as needed.
- With the strongest mist filter on 8 mm film or smaller, the view at 100 % can be up to five of 256 steps brighter or darker than the
  export if there are very bright lights outside it. On 16 mm film it was up to 1.8, and on 36 mm less than one.
- With Noise reduction, the view at 100 % is not exactly the export: 999 of 1000 pixels are less than 1.6 of 256
  steps away, or 2.4 together with the other steps, and half of them less than 0.2. Nobody can see that. At 100 in a photo
  with a lot of noise (ISO 12800) it was up to 3.7 steps. darktable
  sets the strength by the contrast of the picture it works on, which is the view here and the whole photo there.
- Noise reduction is as good as darktable's measurements of the camera. The same number does about half
  as much for some cameras as for others.
- Noise reduction at 100 makes very fine foliage a little patchy. About 50 is better for it.
- Editing takes 1 to 2 GB of memory, opening a 46 megapixel photo up to 3 GB
  for a moment. With everything in use such a photo takes up to 4.3 GB at 100 %, and up to 6.6 GB
  while Single's full picture is made. An export needs, for the half second to six seconds it takes:

  | Highest memory of an export | 20 megapixels | 46 megapixels |
  | --- | --- | --- |
  | Without any of these | 1.4 GB | 2.8 GB |
  | Texture, Clarity, Grain or Vignette | 1.4 GB | 2.9 GB |
  | A film | 1.4 GB | 3.3 GB |
  | Sharpening | 1.7 GB | 3.5 GB |
  | Dehaze | 3.2 GB | 6.1 GB |
  | Noise reduction | 3.8 GB | 5.4 GB |
  | All of them | 3.5 GB | 6.1 GB |

  The steps run one after the other, so they don't add up. Nearly all of it is
  darktable's own need for these steps, and it varies from one export to the
  next, usually by some hundred MB and once by nearly 2 GB.
- Filmic can't become as flat as the other two: at -100 its contrast is 0.79 of
  the default, with Smooth 0.54 and with AgX 0.57.
- In black and white, Red, Green and Blue mix the three channels of the photo. Most
  real greens also have a lot of red, so Green darkens grass less than one may expect.
  Hue vs Lum and Point color can darken it.
- With one slider or curve in use, 99 % of the steps of a drag take less than 100 ms from the mouse to
  the screen, also at 100 % (Apple M4). With every curve, three point colors and every
  slider in use it is 95 %, and 82 % if the point colors overlap. Slowest is Noise reduction with everything else
  in use, about 100 ms on average. The drag then shows a third of the size.
- With a film, Exposure takes 60 ms, and only its first step 120. The film's own settings, such as Print brightness and Light on the film,
  take 80 to 90 ms, and one step in ten more than 100. At 100 % it is one in five. The drag already shows a third of the size, but darktable
  makes all of the film's tables again for each step, which takes as long at any size.
- At 100 % with the mist filter, a step takes about 100 ms with 46 megapixels.
- In an area, Highlights, Shadows, Whites and Blacks take 40 to 60 ms from the mouse to the screen, and 95 % of the steps less than 80 ms,
  with 30 and 46 megapixels, also at 100 %. With four areas that all have several
  sliders in use, a step in the third takes 85 to 105 ms, and 150 to 200 at 100 %. With numbers in all four tabs of Presence, Texture and
  Clarity take 70 to 95 ms, and 130 to 190 at 100 %.
- At 100 % the scopes wait until the mouse rests, if a picture for them takes too long.
- If a crop begins at an odd column of the sensor, the finest detail in the export is not quite the same as in the
  whole photo: half of one of 256 steps on average, and more at single edges. darktable reads the sensor's color pattern from the
  crop's corner, and its own exports do the same. Neither is better. With some lenses it is so without a crop too: once
  corrected, the photo begins a few columns further in.
- In a photo that is turned and fits the view, details can be up to two and a half pixels of the screen beside where they are in a
  smaller export. Exports of the same size are the same.
- A crop can be at most 30 times as long as it is wide. In small pictures of longer strips, darktable never came to an end.
- Lenses with an extender in their name can't be chosen, because the database can't find them by it.
- With Dehaze, a change to white balance, noise reduction, the lens or the crop is exact one to four seconds after the drag,
  when the haze has been looked for again. The picture can then change very slightly.
- With the whole photo in the window, strong Dehaze and Sharpness look a little different than in the export, because
  they then work on a smaller picture. This goes for Adjust and for areas. 100 % looks like the export. The scopes show
  the picture in the window: with Dehaze at 25 their histogram lies 1 to 4 of 256 steps beside the export's, at 100
  mostly 3 to 8 and once 21.
- A hue curve that darkens one color strongly leaves a lighter rim where that color fades
  into another, for example around treetops in front of the sky. Point color hardly does. A
  softer mask would remove it, but pale skin and leaves would then follow the curve less.
- Lifted blacks with "Preserve color" keep dark colors as strong as they were in relation to
  their brightness. Without it they turn gray, the usual matte look.
- Chroma and the saturation curves can shift a hue by up to 7°.
- The same hue on a color wheel looks redder in Shadows than in Mids, which is how `color
  balance rgb` works.
- A picture that is no raw file starts without a tone mapping ("As in the file"),
  and Contrast needs one.
- Highlights, Shadows and Dehaze in an area over the whole photo differ by up to a third of what they do from the same
  sliders in Adjust: they work after the photo's own light and white balance there, and not before.
- An object's edge is as fine as a picture of 2048 pixels, which is a quarter of a 46 megapixel photo's. Hair and twigs
  are selected only roughly.
- A click selects one thing. For a sky behind branches it may take a few, or a box over all of it.
- HDR files are AVIF, HEIF and JPEG XL. There is no JPEG with a gain map, which older programs could open too.
- AVIF, HEIF and JPEG XL files don't get a city or country that is written in the photo, because darktable
  puts only what it knows itself into these. Where it was taken as a position is in all of them.

## Licence

GPL 3 or later, like darktable. See `LICENSE`.

The film data is not part of this repository and has a license of its own:
[spektrafilm by Andrea Volpato](https://github.com/andreavolpato/spektrafilm), licensed
[CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/), as packed for darktable in
[darktable-spektrafilm](https://github.com/darktable-org/darktable-spektrafilm). It is used
unmodified, its `LICENSE` file is kept beside it, and the app names it under About. The author also asks that the data
is not repackaged as a paid product and not used to train commercial AI models.

The model for objects is not part of this repository either: [Segment Anything 2.1](https://github.com/facebookresearch/sam2)
(Hiera Small) by Meta, licensed Apache 2.0, as packed for darktable in
[darktable-ai](https://github.com/darktable-org/darktable-ai). It is used unmodified.
The place names are not part of this repository either: they come from [GeoNames](https://www.geonames.org), licensed
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), as packed in [geonamescache](https://github.com/yaph/geonamescache).
`place-data.sh` leaves out quarters of large cities and everything but names and positions. The app names GeoNames under About.
The lens database is not part of this repository either: it comes with [Lensfun](https://lensfun.github.io) 0.3.4 and is licensed
[CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/). It is used unmodified, and the app names it under About.
Auto uses LSD, a line segment detector by Rafael Grompone von Gioi and others, from darktable's source; its license, the
GNU AGPL 3 or later, is in `src/iop/ashift_lsd.c` there.
