#!/bin/zsh
# Builds the bridge library and its test programs.
#   ENGINE_BUILD   the build folder of the patched darktable
#   ENGINE_PREFIX  where it is installed
#   DEPS_PREFIX    where its libraries are (the conda environment)
#   BUILD_DIR      where the results go (default: build/ in this repository)
set -e -o pipefail
here=${0:a:h}; cd $here
: ${ENGINE_BUILD:?set ENGINE_BUILD, see README.md} ${ENGINE_PREFIX:?set ENGINE_PREFIX, see README.md} ${DEPS_PREFIX:?set DEPS_PREFIX, see README.md}
out=${BUILD_DIR:-../build}; mkdir -p $out; out=${out:a}
rm -f $out/libtimorbridge.dylib # or an app would get the old one after an error here
# the same compiler settings as darktable's own code
how=$(ninja -C $ENGINE_BUILD -t commands darktable-mcp)
compile() { # NAME LIKE: compile src/NAME as darktable compiles its LIKE
  local line=$(grep -- "-c .*/src/$2\$" <<< $how | head -1)
  local flags=(${=${line%% -MD *}}) source_dir=${${line##* -c }%/$2}
  ( cd $ENGINE_BUILD && "${flags[@]}" -I$source_dir -I$source_dir/libs -I$here/include -o $out/${1:r}.o -c $here/src/$1 )
}
compile timor_bridge.c mcp/dt_bridge.c
compile adjust.c mcp/dt_bridge.c
compile areas.c mcp/dt_bridge.c
compile crop.c mcp/dt_bridge.c
compile masks.c mcp/dt_bridge.c
compile spots.c mcp/dt_bridge.c
compile objects.c mcp/dt_bridge.c
compile curves.c mcp/dt_bridge.c
compile lens.c mcp/dt_bridge.c
compile library.c mcp/dt_bridge.c
compile looks.c mcp/dt_bridge.c
compile versions.c mcp/dt_bridge.c
compile pairs.c mcp/dt_bridge.c
compile places.c mcp/dt_bridge.c
compile lut.c mcp/dt_bridge.c
compile upright.c mcp/dt_bridge.c
compile film.c mcp/dt_bridge.c
compile haze.c mcp/dt_bridge.c
compile live_scopes.c gui/gtk.c
compile complete.c mcp/dt_bridge.c
compile deliver.c mcp/dt_bridge.c
compile border.c mcp/dt_bridge.c
compile previews.cc common/exif.cc
compile metadata.cc common/exif.cc
rpaths=(-Wl,-rpath,$ENGINE_PREFIX/lib/darktable -Wl,-rpath,$DEPS_PREFIX/lib)
xcrun clang++ -arch arm64 -dynamiclib -install_name @rpath/libtimorbridge.dylib \
  $out/timor_bridge.o $out/adjust.o $out/areas.o $out/masks.o $out/spots.o $out/objects.o $out/crop.o $out/curves.o $out/lens.o $out/library.o $out/looks.o $out/versions.o $out/pairs.o $out/places.o $out/lut.o $out/upright.o $out/film.o $out/haze.o $out/live_scopes.o $out/complete.o $out/previews.o $out/deliver.o $out/border.o $out/metadata.o \
  -o $out/libtimorbridge.dylib $ENGINE_PREFIX/lib/darktable/libdarktable.dylib \
  -L$DEPS_PREFIX/lib -lglib-2.0 -lgobject-2.0 -lomp -lintl -lcairo -lgtk-3 -lgdk-3 -lpangocairo-1.0 -lpango-1.0 -lsqlite3 -lz -lpng16 -lexiv2 -llensfun -llcms2 $rpaths
for test in bridge_test library_test adjust_test curves_test finish_test frame_test areas_test clipping_test deliver_test versions_test stacks_test card_test pairs_test half_test; do
  xcrun clang -arch arm64 -O2 -Wall -Wno-unused-function -Iinclude test/$test.c -o $out/$test -L$out -ltimorbridge -Wl,-rpath,$out
done
echo "built $out/libtimorbridge.dylib and its test programs"
