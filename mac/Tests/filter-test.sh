#!/bin/zsh
# Tests the filters, smart albums and stacks, without a window and without the engine.
#   BUILD_DIR  where the bridge was built; the test program goes there too
#   WORK_DIR   a new folder for the test's file
set -e; here=${0:a:h}; cd $here/..
: ${BUILD_DIR:?set BUILD_DIR, see README.md} ${WORK_DIR:?set WORK_DIR}
out=${BUILD_DIR:a}; mkdir -p $WORK_DIR; work=${WORK_DIR:a}
[[ ! -e $work/albums.json ]] || { echo "$work was used before: choose a new folder"; exit 2 }
xcrun swiftc -O -swift-version 5 -target arm64-apple-macosx$(sw_vers -productVersion) -module-cache-path $out/modules \
  -module-name FilterTest -I ../bridge/include Shared/{Engine,Area,Retouch}.swift Timor/{Filter,Stacks}.swift Tests/{main,StackRules}.swift \
  -L $out -ltimorbridge -Xlinker -rpath -Xlinker $out -o $out/filter_test
$out/filter_test $work/albums.json
