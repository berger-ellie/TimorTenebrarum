# Timor Tenebrarum

A photo editor for the Mac with darktable's engine and an interface of its own.

So far it can do the first part of Culling: import a folder, show its photos in
a grid, and mark them with stars, color labels and Reject. Adjust, Edit and
Export come later. A separate test app shows one photo with one Exposure slider.

Photos stay where they are, and nothing in their folders is changed. Marks are
kept in the app's own library. Sidecar files (`.xmp`) are neither read nor
written, so an installed darktable and this app do not affect each other.

| Folder | What it holds |
| --- | --- |
| `patches/` | the changes to darktable, as small as possible |
| `bridge/` | a C library that runs darktable's engine without its GTK interface; Swift can import it. `include/timor_bridge.h` describes it |
| `mac/Timor/` | the app |
| `mac/Test/` | the test app: one slider, and a photo view drawn with Metal |
| `mac/Shared/` | the engine for Swift, used by both |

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

The app, in its window: it imports a folder, scrolls, presses keys that only the
app gets, checks the marks, writes a report, and closes. Use a new `TIMOR_DATA_DIR`,
and more than 200 photos for `--keys` and `--check`. With `--compare` and the
`marks.txt` of an earlier run it checks that the marks are still there.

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
- An import includes subfolders. A file that is cut off but has readable
  camera data is imported, and only fails when it is opened.
- Photos can't be removed from the library or searched for after a move yet.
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
