#!/bin/zsh
# Fetches the names of towns and puts them where the app looks for them, so that photos can
# be found by where they were taken. The app itself never downloads anything, and asks nobody
# where a place is; without this data it only says something like "60° N, 11° E".
#   ENGINE_PREFIX  where the patched darktable is installed
#   DOWNLOADS      where the download is kept (default: build/place-data in this repository)
#
# The names are from GeoNames (https://www.geonames.org), under the Creative Commons license
# BY 4.0: all towns with more than 500 inhabitants. GeoNames changes its own files every day,
# so they come from a release of the Python package geonamescache, which stays as it is.
# See "Place names" in README.md.
set -e -o pipefail
here=${0:a:h}
: ${ENGINE_PREFIX:?set ENGINE_PREFIX, see README.md}
file=geonamescache-3.0.2-py3-none-any.whl
url=https://files.pythonhosted.org/packages/48/c2/52f1b29de8839b4b55cd2641dfd722a6a94953d74fa82514e26084a92318/$file
sum=b830e8942f2d58c7e68782dcf4dff2ffe8c4104a35ee881ed1ad4023cefcdba4
from=${DOWNLOADS:-$here/build/place-data}; mkdir -p $from; from=${from:a}

is_right() { [[ -f $from/$file && $(shasum -a 256 $from/$file) == $sum\ * ]] }
if ! is_right; then
  curl -fL --retry 3 -o $from/$file.new $url
  mv $from/$file.new $from/$file
fi
is_right || { echo "$from/$file is not what its checksum says" >&2; exit 1 }

mkdir -p $ENGINE_PREFIX/share/timor-data
python3 -I - $from/$file $ENGINE_PREFIX/share/timor-data/places.txt <<'PYTHON'
import bisect, json, math, os, sys, zipfile
package, target = sys.argv[1:]
with zipfile.ZipFile(package) as files:
    towns, states = (json.loads(files.read(f"geonamescache/data/{name}.json")) for name in ("cities500", "us_states"))

towns = sorted(towns.values(), key=lambda t: (t["latitude"], t["geonameid"]))
for town in towns:
    # the state only where people say it along with the town
    town["state"] = states.get(town["admin1code"], {}).get("name", "") if town["countrycode"] == "US" else ""

# Quarters of a city are on the list like towns. A photo from there should just say "Oslo", so
# what is near the middle of a city twenty times as large, or is called "Paris 13", is left out.
KM = 111.2  # in a degree of latitude
latitudes, quarters = [town["latitude"] for town in towns], set()
for city in towns:
    if city["population"] < 20 * 500:
        continue
    reach = min(0.012 * math.sqrt(city["population"]), 25) / 2  # half of what places.c takes for its size
    south, north = (bisect.bisect(latitudes, city["latitude"] + side * reach / KM) for side in (-1, 1))
    for town in towns[south:north]:
        east = (town["longitude"] - city["longitude"]) * math.cos(math.radians(city["latitude"]))
        if (math.hypot(east, town["latitude"] - city["latitude"]) * KM < reach
                and (town["countrycode"], town["state"]) == (city["countrycode"], city["state"])
                and (town["population"] * 20 <= city["population"] or town["name"].startswith(city["name"] + " "))):
            quarters.add(town["geonameid"])

def line(town):
    words = [town["countrycode"], town["state"], town["name"]]
    if any("\t" in word or "\n" in word for word in words):
        sys.exit(f"{words} can't be written as one line")
    return "\t".join([f"{town['latitude']:.4f}", f"{town['longitude']:.4f}", str(town["population"]), *words])

lines = [line(town) for town in towns if town["geonameid"] not in quarters]
with open(target + ".new", "w", encoding="utf-8") as file:
    file.write("# From GeoNames, https://www.geonames.org, Creative Commons BY 4.0, shortened to what is needed here.\n")
    file.write("# latitude, longitude, inhabitants, country, state (in the US), name; from south to north\n")
    file.write("\n".join(lines) + "\n")
os.replace(target + ".new", target)
print(f"{len(lines)} towns, {os.path.getsize(target) / 1e6:.1f} MB, in {target}")
PYTHON
