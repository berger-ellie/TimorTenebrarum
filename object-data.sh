#!/bin/zsh
# Fetches the model that finds objects in photos and puts it where the app looks for it.
# The app itself never downloads anything; without this data there are just no objects to
# select, and all else works.
#   ENGINE_PREFIX  where the patched darktable is installed
#   DOWNLOADS      where the download is kept (default: build/object-data in this repository)
#
# The model is "Segment Anything 2.1" (Hiera Small) by Meta, packed for darktable, under the
# Apache License 2.0. It is used as it is. See "Objects" in README.md.
set -e -o pipefail
here=${0:a:h}
: ${ENGINE_PREFIX:?set ENGINE_PREFIX, see README.md}
name=mask-object-sam21-small
release=release-5.8.0
sum=b2de3a3902b1690eedcfa4e73303bfc471ce127ca3512b5df87307a7ab3fab5b
from=${DOWNLOADS:-$here/build/object-data}; mkdir -p $from; from=${from:a}
to=$ENGINE_PREFIX/share/timor-data/darktable/models
file=$from/$name.dtmodel

is_right() { [[ -f $file && $(python3 -I -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' $file) == $sum ]] }
if ! is_right; then
  curl -fL --retry 3 -o $file.new https://github.com/darktable-org/darktable-ai/releases/download/$release/$name.dtmodel
  mv $file.new $file
fi
is_right || { echo "$file is not what its checksum says" >&2; exit 1 }

python3 -I - $file $to $name <<'PYTHON'
import pathlib, shutil, sys, zipfile
archive, folder, name = zipfile.ZipFile(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3]
new = folder / f"{name}.new"
shutil.rmtree(new, ignore_errors=True)
new.mkdir(parents=True)
for part in "config.json", "encoder.onnx", "decoder.onnx":
    with archive.open(f"{name}/{part}") as source, open(new / part, "wb") as target:
        shutil.copyfileobj(source, target)
target = folder / name
if target.exists():
    shutil.rmtree(target)
new.rename(target)
print(f"{sum(f.stat().st_size for f in target.iterdir()) / 1e6:.0f} MB in {target}")
PYTHON
