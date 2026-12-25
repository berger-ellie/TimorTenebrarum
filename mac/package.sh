#!/bin/zsh
# Makes a "Metus Obscura.app" that runs on its own: the engine, its libraries, the lens and film data
# and the model for objects are inside, so the folders they were built in can change or go.
# Build the bridge and the app first (bridge/build.sh, RELEASE=1 mac/build.sh).
#   package.sh           makes "BUILD_DIR/package/Metus Obscura.app"
#   package.sh install   and puts it into /Applications, in place of an older one, also of one from
#                        when the app was called Timor; while that is open, it waits
#   ENGINE_PREFIX  where the patched darktable is installed
#   DEPS_PREFIX    where its libraries are (the conda environment)
#   BUILD_DIR      where "Metus Obscura.app" was built (default: build/ in this repository)
# Its library is in ~/Library/Application Support/Timor, apart from those of other builds. That folder
# and the identifier keep the first name: this way the library is where it was, with full paths in
# it, and macOS knows it is the same app.
set -e -o pipefail
here=${0:a:h}; cd $here
: ${ENGINE_PREFIX:?set ENGINE_PREFIX, see README.md} ${DEPS_PREFIX:?set DEPS_PREFIX, see README.md}
out=${BUILD_DIR:-../build}; out=${out:a}
[[ -z $1 || $1 == install ]] || { echo "install or nothing?"; exit 2 }
name="Metus Obscura"; built=$out/$name.app
[[ -d $built ]] || { echo "$built is missing: run RELEASE=1 mac/build.sh first"; exit 2 }
# without RELEASE=1 another app is built, and this one can be an old one
newer=$(find $out/libtimorbridge.dylib Shared Timor -newer $built/Contents/MacOS/$name -type f -print -quit)
[[ -z $newer ]] || { echo "$built is older than $newer: run RELEASE=1 mac/build.sh again"; exit 2 }
id=org.timor-tenebrarum.app # not that of the other builds, so that macOS can't mix them up
app=$out/package/$name.app; engine=$app/Contents/Resources/engine

rm -rf $app; mkdir -p $out/package; cp -cR $built $app
rm -rf $app/Contents/_CodeSignature
mkdir -p $engine/lib $engine/share/locale # darktable would make a folder that is missing
cp -cR $ENGINE_PREFIX/lib/darktable $engine/lib/
cp -cR $ENGINE_PREFIX/share/darktable $engine/share/
[[ -d $ENGINE_PREFIX/share/timor-data ]] && cp -cR $ENGINE_PREFIX/share/timor-data $engine/share/
lenses=$ENGINE_PREFIX/share/lensfun; [[ -d $lenses ]] || lenses=$DEPS_PREFIX/share/lensfun
cp -RL $lenses $engine/share/lensfun
cp ../LICENSE ../README.md $app/Contents/Resources/ # who made what is inside, and the terms
# darktable also looks for a share folder beside the one that its program is in
ln -s Resources/engine/share $app/Contents/share

plist=$app/Contents/Info.plist
for entry in "CFBundleIdentifier $id" "CFBundleVersion $(git rev-list --count HEAD)" \
  "TimorEngineDir engine" "TimorDataDir ~/Library/Application Support/Timor"; do
  /usr/libexec/PlistBuddy -c "Set :$entry" $plist
done

# every library that something needs comes along, and is looked for only inside the app
python3 -I - $app $DEPS_PREFIX/lib <<'PYTHON'
import pathlib, re, shutil, subprocess, sys
app, libraries = map(pathlib.Path, sys.argv[1:])
frameworks, plugins = app / "Contents/Frameworks", app / "Contents/Resources/engine/lib/darktable"
PLACES = "@executable_path/../Frameworks", "@executable_path/../Resources/engine/lib/darktable"

def run(*command):
    done = subprocess.run(list(map(str, command)), capture_output=True, text=True)
    if done.returncode:
        sys.exit(f"{command[0]} failed for {command[-1]}: {done.stderr}")
    return done.stdout

def is_code(path):
    if path.is_symlink() or not path.is_file():
        return False
    with path.open("rb") as file:
        return file.read(4) in (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe")

def commands(path):
    """What it is called itself, the libraries it needs, and where it looks for them."""
    own, needs, places, kind = None, [], [], ""
    for line in run("otool", "-l", path).splitlines():
        word, _, rest = line.strip().partition(" ")
        if word == "cmd":
            kind = rest
        elif word in ("name", "path"):
            what = re.sub(r" \(offset \d+\)$", "", rest)
            if kind == "LC_ID_DYLIB":
                own = what
            elif kind in ("LC_LOAD_DYLIB", "LC_LOAD_WEAK_DYLIB", "LC_REEXPORT_DYLIB", "LC_LAZY_LOAD_DYLIB"):
                needs.append(what)
            elif kind == "LC_RPATH":
                places.append(what)
    return own, needs, places

def is_from_system(name):
    return name.startswith(("/usr/lib/", "/System/"))

there = {path.name for path in [*frameworks.iterdir(), *plugins.iterdir()] if is_code(path)}
names = {}  # a library's real file and what it is called in the app: some have several names
left = [path for path in app.rglob("*") if is_code(path)]
done = []
while left:
    path = left.pop()
    done.append(path)
    own, needs, places = commands(path)
    changes = []
    for need in needs:
        name = pathlib.PurePath(need).name
        if is_from_system(need):
            continue
        if name not in there:
            real = (libraries / name).resolve()
            if not real.is_file():
                sys.exit(f"{path.name} needs {need}, which is not in {libraries}")
            if real not in names:
                names[real] = name
                shutil.copyfile(real, frameworks / name)
                (frameworks / name).chmod(0o755)
                there.add(name)
                left.append(frameworks / name)
            name = names[real]
        if need != f"@rpath/{name}":
            changes += ["-change", need, f"@rpath/{name}"]
    if own and own != f"@rpath/{path.name}":
        changes += ["-id", f"@rpath/{path.name}"]
    for place in dict.fromkeys(places):
        if place not in PLACES:
            changes += ["-delete_rpath", place]
    for place in PLACES:
        if place not in places:
            changes += ["-add_rpath", place]
    if changes:
        run("install_name_tool", *changes, path)

for path in done:
    own, needs, places = commands(path)
    wrong = [n for n in needs if not is_from_system(n) and n.removeprefix("@rpath/") not in there] + [p for p in places if p not in PLACES]
    if wrong:
        sys.exit(f"{path.name} still looks outside the app: {', '.join(wrong)}")
    if path.parent.name != "MacOS":
        run("codesign", "--force", "--sign", "-", path)
size = sum(path.stat().st_size for path in app.rglob("*") if path.is_file() and not path.is_symlink())
print(f"{len(done)} programs and libraries, {size / 1e6:.0f} MB")
PYTHON
codesign --force --sign - $app
codesign --verify --deep --strict $app
echo "built $app"

[[ $1 == install ]] || exit 0
to=/Applications/$name.app; earlier=/Applications/Timor.app
is_ours() { [[ -d $1 && $(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" $1/Contents/Info.plist 2>/dev/null) == $id ]] }
[[ ! -e $to ]] || is_ours $to || { echo "$to is something else, so it stays"; exit 1 }
is_ours $earlier || earlier=
is_open() { pgrep -f "^/Applications/($name|Timor)\.app/Contents/MacOS/" > /dev/null }
if is_open; then
  echo "The app is open: the new version takes its place as soon as you quit it"
  while is_open; do sleep 1; done
fi
library="$HOME/Library/Application Support/Timor"
if [[ -f $library/library.db ]]; then # as it was before the newer version has it
  before=$library/before/$(date +%Y%m%d-%H%M%S); mkdir -p $before/config
  cp -c $library/library.db*(N) $library/*.json(N) $before/
  cp -c $library/config/*.db*(N.) $before/config/ 2>/dev/null || true
  echo "a copy of the library is in $before"
fi
new=/Applications/.MetusObscura.new.app; old=$out/package/before
rm -rf $new $old; mkdir $old; cp -cR $app $new
for there in $to $earlier; do
  [[ -e $there ]] || continue
  mv $there $old/ 2>/dev/null && continue
  if [[ -e $old/${to:t} ]]; then mv $old/${to:t} $to; fi # as it was
  rm -rf $new; echo "macOS doesn't let $there be replaced"; exit 1
done
mv $new $to; rm -rf $old
echo "installed $to"
