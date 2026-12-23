# Timor Tenebrarum

A photo editor for the Mac with darktable's engine and an interface of its own.

So far it can do Culling: import a folder; look at the photos in a grid, one by
one, two side by side, or several at once; mark them with stars, color labels,
tags and Reject; filter them; and rename them. Adjust, Edit and Export come later. A separate
test app shows one photo with one Exposure slider.

Photos stay where they are. Nothing in their folders is changed, with one
exception: Rename changes the names of files, and only when it is asked to. Marks
are kept in the app's own library. Sidecar files (`.xmp`) are neither read nor
written.

| Folder | What it holds |
| --- | --- |
| `patches/` | the changes to darktable, as small as possible |
| `bridge/` | a C library that runs darktable's engine without its GTK interface; Swift can import it. `include/timor_bridge.h` describes it |
| `mac/Timor/` | the app |
| `mac/Test/` | the test app: one slider, and a photo view drawn with Metal |
| `mac/Shared/` | the engine for Swift, used by both |

## Culling

| View | What it does | Key |
| --- | --- | --- |
| Grid | all photos | Cmd+1, Esc |
| Single | one photo, as large as fits | Cmd+2, Return |
| Compare | the favorite stays on the left, the arrow keys change the challenger | Cmd+3 |
| Survey | the selected photos next to each other | Cmd+4 |

Keys in all views: 0 to 5 for stars, X to reject, Delete to remove from the
library (never from the disk), Cmd+T to add a tag, Cmd+F to search, Cmd+Z to
undo. In the large views also Z or a click for 100 %, and P for focus peaking;
in Compare, F makes the challenger the favorite.

With several photos selected in the grid, Single and Compare go through those
only. Zoom and position are the same for all photos on screen, and stay when
the next one comes.

Filters under one heading and under different ones all have to match; several
values of the same kind, such as two cameras, mean either of them. A set of
filters can be saved as a smart album. Albums are in `smart-albums.json` in the
data folder.

## Renaming

Rename… (Cmd+R) is about the selected photos, or about all that are shown if only
one is selected. A new name is made of blocks with text between them: capture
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

`NamePattern.swift` makes names, `RenamePlan.swift` finds what stands in their way,
and `Renamer.swift` is the only code that changes anything in a photo folder.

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

**4. The bridge and the app**

```sh
bridge/build.sh
mac/build.sh        # or: mac/build.sh Test
open "$BUILD_DIR/Timor.app"
```

The app finds the engine and the libraries where they were built, so it only
runs on that Mac. Its settings, cache and library stay in `DATA_DIR`; it does
not touch an installed darktable.

## Testing

The library, without a window: import, marks, undo, a restart, a crash, and
that a folder with raw and `.xmp` files stays exactly as it was. It needs a
folder with a few raw files, which it copies, and a new folder to work in.

```sh
WORK_DIR=$WORK/library-test bridge/test/library-test.sh raw-files
```

The filters and smart albums, without a window and without the engine:

```sh
WORK_DIR=$WORK/filter-test mac/Tests/filter-test.sh
```

Renaming, on made-up files: patterns, clashes, swaps, undo, and forced quits at
every step. Then the same with real photos and the real library, on copies:

```sh
WORK_DIR=$WORK/rename-test mac/Tests/rename-test.sh
WORK_DIR=$WORK/shoot-test mac/Tests/shoot-test.sh raw-files
```

The app, in its window: it imports a folder, scrolls, presses keys that only the
app gets, checks the marks, writes a report, and closes. Use a new `TIMOR_DATA_DIR`,
and more than 200 photos for `--keys`, `--check` and `--speed`. `--views` and
`--filters` test the large views, the filters, tags and removal; `--cull 10`
works for ten minutes and watches the memory. `--rename` tries the window for new
names, and `--stage` culls, tags, renames and undoes a whole shoot: only for copies,
because the last rename stays until a start with `--undo-rename`. With `--compare` and the
`marks.txt` of an earlier run it checks that marks, tags and albums are still
there, also after a run that ended with `--kill`.

```sh
TIMOR_DATA_DIR=$WORK/test-data "$BUILD_DIR/Timor.app/Contents/MacOS/Timor" \
  --self-test report-folder --import photo-folder --scroll --keys 48 --check
```

Editing, without a window: speed, memory, errors, exports. The program's own text lists
its commands.

```sh
$BUILD_DIR/bridge_test $ENGINE_PREFIX $BUILD_DIR/test-data gpu view 3600 1932 0 .5 .5 \
  open photo.nef edit bridge/test/heavy.edit drag 120 8.3 memory export out.tif
```

Editing, in the test app: it opens for about a minute, moves the slider by itself with
events that only the app gets, writes a report, and closes.

```sh
"$BUILD_DIR/Timor test.app/Contents/MacOS/TimorTest" --self-test photo.nef report-folder \
  --edit bridge/test/heavy.edit --drags 6 --seconds 4
```

## How the grid stays fast

- Thumbnails are the previews that cameras put into their files. The engine
  only draws one if there is none. They can look different from the photo once
  it is opened for editing, which starts from the raw data.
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
- If a step at full size takes more than 45 ms, a drag is shown at half or a
  third of the size. The full size follows when the drag stops.
- Steps that are out of date leave darktable's cache at once. Otherwise they
  fill it and push out the picture that every step starts from.

## Known limits

- A raw file and a JPEG of the same photo appear as two photos.
- An import includes subfolders. If the end of a raw file is missing, the import
  says so. This can't be told for Panasonic's `.rw2` files.
- Photos can't be searched for after a move yet, or after another program renamed
  them.
- If a photo's folder is on a disk that can't be reached, a rename that was
  interrupted there waits for the next start with that disk.
- Removing a photo can be undone until the app is closed.
- Titles and descriptions come from the files and can't be changed yet.
- Survey shows at most 24 photos.
- Haze removal measures the haze in the part of the photo that is rendered. At
  100 % zoom it can therefore look different from the whole photo and from the
  export.
- Editing takes 1 to 2 GB of memory, opening a 46 megapixel photo up to 3 GB
  for a moment. An export with haze removal or noise reduction takes 5 to 7 GB
  for a few seconds, nearly all of it darktable's own need for those steps.
- HDR is for the view only. Exports use the colour profile in the photo's
  settings, normally sRGB.

## Licence

GPL 3 or later, like darktable. See `LICENSE`.
