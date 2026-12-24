#!/bin/zsh
# Builds "Timor dev.app", or with "Test" as argument "Timor test.app", which shows one
# photo with one slider. Build the bridge first (bridge/build.sh).
#   RELEASE=1      for Timor.app, the one that people use: only this has its name and identifier,
#                  so that macOS never opens a build that is being worked on instead
#   ENGINE_PREFIX  where the patched darktable is installed
#   DATA_DIR       where the app keeps its settings, cache and library
#   BUILD_DIR      where the results go (default: build/ in this repository)
set -e; system=$(sw_vers -productVersion)
here=${0:a:h}; cd $here
: ${ENGINE_PREFIX:?set ENGINE_PREFIX, see README.md} ${DATA_DIR:?set DATA_DIR, see README.md}
out=${BUILD_DIR:-../build}; out=${out:a}
case ${1:-Timor} in
  Timor) name="Timor dev"; id=timor.dev; program=Timor
    if [[ $RELEASE == 1 ]]; then name=Timor; id=timor; fi ;;
  Test) name="Timor test"; id=test; program=TimorTest ;;
  *) echo "Timor or Test?"; exit 2 ;;
esac
app="$out/$name.app"; id=org.timor-tenebrarum.$id
mkdir -p $app/Contents/MacOS $app/Contents/Frameworks $out/modules $DATA_DIR
xcrun swiftc -O -swift-version 5 -target arm64-apple-macosx$system -module-cache-path $out/modules \
  -parse-as-library -module-name $program -I ../bridge/include Shared/*.swift ${1:-Timor}/*.swift \
  -L $out -ltimorbridge -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  -o $app/Contents/MacOS/$program
cp $out/libtimorbridge.dylib $app/Contents/Frameworks/
# MallocSpaceEfficient: macOS would otherwise keep the large blocks that the engine
# gives back, up to 3 GB after a few photos at full size
plist=$app/Contents/Info.plist; rm -f $plist
for entry in "CFBundleIdentifier string $id" "CFBundleName string $name" "CFBundleExecutable string $program" \
  "CFBundlePackageType string APPL" "CFBundleShortVersionString string 0.1" "CFBundleVersion string 1" \
  "LSMinimumSystemVersion string $system" "NSHighResolutionCapable bool true" "NSQuitAlwaysKeepsWindows bool false" \
  "LSEnvironment dict" "LSEnvironment:MallocSpaceEfficient string 1" \
  "TimorEngineDir string ${ENGINE_PREFIX:a}" "TimorDataDir string ${DATA_DIR:a}"; do
  /usr/libexec/PlistBuddy -c "Add :$entry" $plist > /dev/null
done
codesign --force --sign - $app/Contents/Frameworks/libtimorbridge.dylib $app 2>&1 | grep -v 'replacing existing signature' || true
echo "built $app"
