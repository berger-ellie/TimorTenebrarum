#!/bin/zsh
# Fetches the data for the film looks and puts it where the app looks for it. The app
# itself never downloads anything; without this data it just has no films.
#   ENGINE_PREFIX  where the patched darktable is installed
#   DOWNLOADS      where the download is kept (default: build/film-data in this repository)
#
# The data is "spektrafilm" by Andrea Volpato, packed for darktable, under the
# Creative Commons license BY-SA 4.0. It is used as it is; its license stays beside it.
# See "Film data" in README.md.
set -e -o pipefail
here=${0:a:h}
: ${ENGINE_PREFIX:?set ENGINE_PREFIX, see README.md}
repository=https://github.com/darktable-org/darktable-spektrafilm.git
# There are no releases. This is main of August 19, 2026, with the pack that the
# darktable version in README.md expects. Git checks every file against this number.
commit=b15cfe18fb35ec15084f78c986b0ebc730338e6e
from=${DOWNLOADS:-$here/build/film-data}; mkdir -p $from; from=${from:a}
to=$ENGINE_PREFIX/share/timor-data/darktable/spektrafilm

if [[ $(git -C $from rev-parse -q --verify HEAD 2>/dev/null) != $commit || $(git -C $from rev-parse --show-toplevel) != $from ]]; then
  git init -q $from
  git -C $from fetch -q --depth 1 $repository $commit
  git -C $from -c advice.detachedHead=false checkout -q --force $commit
fi
[[ $(git -C $from rev-parse HEAD) == $commit ]]
git -C $from fsck --no-dangling --no-progress

# the pack that is meant for new edits, with the checksums that its makers give
python3 -I - $from $to <<'PYTHON'
import hashlib, json, pathlib, shutil, sys
source, target = map(pathlib.Path, sys.argv[1:])
packs = json.loads((source / "manifest.json").read_text())["packs"]
pack = next((p for p in packs if p.get("default")), packs[0])

def inside(folder, name):
    path = (folder / name).resolve()
    if folder.resolve() not in path.parents or path.is_symlink():
        sys.exit(f"{name} is not inside {folder}")
    return path

base, files = inside(source, pack["base"]), {}
for f in pack["files"]:
    data = inside(base, f["path"]).read_bytes()
    if len(data) != f["size"] or hashlib.sha256(data).hexdigest() != f["sha256"]:
        sys.exit(f"{f['path']} is not what its checksum says")
    files[f["path"]] = data
for name in "LICENSE", "README.md":  # the readme names the author and says what was packed
    files[name] = (source / name).read_bytes()

new = target.with_name(target.name + ".new")
shutil.rmtree(new, ignore_errors=True)
for name, data in files.items():
    path = new / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
if target.exists():
    shutil.rmtree(target)
new.rename(target)
print(f"{len(files)} files, {sum(map(len, files.values())) / 1e6:.1f} MB, all with the right checksum, in {target}")
PYTHON
