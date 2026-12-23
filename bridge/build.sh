#!/bin/zsh
# Builds the bridge library and its test program.
#   ENGINE_BUILD   the build folder of the patched darktable
#   ENGINE_PREFIX  where it is installed
#   DEPS_PREFIX    where its libraries are (the conda environment)
#   BUILD_DIR      where the results go (default: build/ in this repository)
set -e -o pipefail
here=${0:a:h}; cd $here
: ${ENGINE_BUILD:?set ENGINE_BUILD, see README.md} ${ENGINE_PREFIX:?set ENGINE_PREFIX, see README.md} ${DEPS_PREFIX:?set DEPS_PREFIX, see README.md}
out=${BUILD_DIR:-../build}; mkdir -p $out; out=${out:a}
# the same compiler settings as darktable's own code
line=$(ninja -C $ENGINE_BUILD -t commands darktable-mcp | grep -- '-c .*mcp/dt_bridge.c$')
flags=(${=${line%% -MD *}})
source_dir=${${line##* -c }%/mcp/dt_bridge.c}
( cd $ENGINE_BUILD && "${flags[@]}" -I$source_dir -I$here/include -o $out/timor_bridge.o -c $here/src/timor_bridge.c )
rpaths=(-Wl,-rpath,$ENGINE_PREFIX/lib/darktable -Wl,-rpath,$DEPS_PREFIX/lib)
xcrun clang -arch arm64 -dynamiclib -install_name @rpath/libtimorbridge.dylib $out/timor_bridge.o \
  -o $out/libtimorbridge.dylib $ENGINE_PREFIX/lib/darktable/libdarktable.dylib \
  -L$DEPS_PREFIX/lib -lglib-2.0 -lgobject-2.0 -lomp -lintl -lcairo $rpaths
xcrun clang -arch arm64 -O2 -Wall -Iinclude test/bridge_test.c -o $out/bridge_test \
  -L$out -ltimorbridge -Wl,-rpath,$out
echo "built $out/libtimorbridge.dylib and $out/bridge_test"
