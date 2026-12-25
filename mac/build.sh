#!/bin/zsh
# Builds "Metus Obscura dev.app", or with "Test" as argument "Metus Obscura test.app", which
# shows one photo with one slider. Build the bridge first (bridge/build.sh).
#   RELEASE=1      for "Metus Obscura.app", the one that people use: only this has its name and
#                  identifier, so that macOS never opens a build that is being worked on instead
#   ENGINE_PREFIX  where the patched darktable is installed
#   DATA_DIR       where the app keeps its settings, cache and library
#   BUILD_DIR      where the results go (default: build/ in this repository)
set -e; system=$(sw_vers -productVersion)
here=${0:a:h}; cd $here
: ${ENGINE_PREFIX:?set ENGINE_PREFIX, see README.md} ${DATA_DIR:?set DATA_DIR, see README.md}
out=${BUILD_DIR:-../build}; out=${out:a}
case ${1:-Timor} in
  Timor) name="Metus Obscura dev"; id=timor.dev; program="Metus Obscura"; module=Timor
    if [[ $RELEASE == 1 ]]; then name="Metus Obscura"; id=timor; fi ;;
  Test) name="Metus Obscura test"; id=test; program="Metus Obscura test"; module=TimorTest ;;
  *) echo "Timor or Test?"; exit 2 ;;
esac
app="$out/$name.app"; id=org.timor-tenebrarum.$id
mkdir -p $app/Contents/{MacOS,Frameworks,Resources} $out/modules $DATA_DIR
xcrun swiftc -O -swift-version 5 -target arm64-apple-macosx$system -module-cache-path $out/modules \
  -parse-as-library -module-name $module -I ../bridge/include Shared/*.swift ${1:-Timor}/*.swift \
  -L $out -ltimorbridge -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  -o $app/Contents/MacOS/$program
cp $out/libtimorbridge.dylib $app/Contents/Frameworks/
# the icon is a file from Icon Composer: macOS itself shows the light, dark, clear or tinted one
xcrun actool MetusObscura.icon --compile $app/Contents/Resources --platform macosx --minimum-deployment-target $system \
  --app-icon MetusObscura --output-partial-info-plist $out/icon.plist --errors --warnings > $out/icon.log \
  || { cat $out/icon.log; exit 1 }
# MallocSpaceEfficient: macOS would otherwise keep the large blocks that the engine
# gives back, up to 3 GB after a few photos at full size
plist=$app/Contents/Info.plist; rm -f $plist
for entry in "CFBundleIdentifier string $id" "CFBundleName string $name" "CFBundleExecutable string $program" \
  "CFBundleIconFile string MetusObscura" "CFBundleIconName string MetusObscura" \
  "CFBundlePackageType string APPL" "CFBundleShortVersionString string 0.1" "CFBundleVersion string 1" \
  "LSMinimumSystemVersion string $system" "NSHighResolutionCapable bool true" "NSQuitAlwaysKeepsWindows bool false" \
  "LSEnvironment dict" "LSEnvironment:MallocSpaceEfficient string 1" \
  "TimorEngineDir string ${ENGINE_PREFIX:a}" "TimorDataDir string ${DATA_DIR:a}"; do
  /usr/libexec/PlistBuddy -c "Add :$entry" $plist > /dev/null
done
codesign --force --sign - $app/Contents/Frameworks/libtimorbridge.dylib $app 2>&1 | grep -v 'replacing existing signature' || true
echo "built $app"
