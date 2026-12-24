#!/bin/zsh
# Tests the files that Export makes: sizes, colors, metadata, and that they show what the
# engine exports by itself.
#   deliver-test.sh PHOTO      a raw file; it is copied
# Needs ENGINE_PREFIX, DEPS_PREFIX and BUILD_DIR as bridge/build.sh does. Work files go to
# WORK_DIR, a folder that does not exist yet.
set -u
: ${ENGINE_PREFIX:?set ENGINE_PREFIX, see README.md} ${DEPS_PREFIX:?set DEPS_PREFIX, see README.md} ${WORK_DIR:?set WORK_DIR to a new folder}
here=${0:a:h}; out=${BUILD_DIR:-$here/../../build}; out=${out:a}; source=${1:?a raw file}
[[ -e $WORK_DIR ]] && { echo "$WORK_DIR exists already"; exit 2 }
mkdir -p $WORK_DIR/{photos,edits,files,config,cache,locked}; work=${WORK_DIR:a}; failed=0
raw=$work/photos/photo.${source:e}; cp -c $source $raw 2>/dev/null || cp $source $raw
second=$work/photos/second.${source:e}; cp -c $source $second 2>/dev/null || cp $source $second
run() { $out/deliver_test $ENGINE_PREFIX $work "$@" 2>> $work/log; }
exiv() { $DEPS_PREFIX/bin/exiv2 "$@" 2>> $work/log; }
same() { # WHAT GOT EXPECTED
  if [[ $2 == $~3 ]]; then echo "ok     $1: $2"; else echo "FAILED $1: “$2”, expected “$3”"; failed=1; fi }
size() { sips -g pixelWidth -g pixelHeight $1 2>/dev/null | awk '/pixel/ { print $2 }' | paste -sd x -; }
both() { # A B: how many pixels are different
  $DEPS_PREFIX/bin/magick compare -metric AE $1 $2 null: 2>&1 | awk '{ print $1 }'; }

echo "- kinds of files: $(run types | tr -d '\n') (jpeg, tiff, png, avif, heif, jpegxl)"
kinds=($(run types | tail -1 | grep -o .)); all=(jpeg tiff png avif heif jpegxl); types=()
for k in {1..6}; do (( kinds[k] )) && types+=$all[k]; done

echo "- edits are kept, also those of the last moment"
id=$(run freeze "exposure=0.7 contrast=35 vibrance=30 shadows=40 clarity=30" $raw $work/edits $work/files/own.tif | awk '/frozen/ { print $2 }')
edits=$work/edits/$id.xmp
same "the edits are there" "$(ls $work/edits | sort | paste -sd ' ' -)" "$id.edit $id.xmp"

echo "- the picture"
run deliver $second $edits $work/files/full.tif "type=tiff bits=16 color=srgb metadata=all" \
    deliver $second - $work/files/plain.tif "type=tiff bits=16 color=srgb" \
    deliver $second $edits $work/files/again.tif "type=tiff bits=16 color=srgb"
full=$(size $work/files/full.tif); w=${full%x*} h=${full#*x}
same "pixels unlike those of the engine's own export" "$(both $work/files/own.tif $work/files/full.tif)" "0"
same "the same, after another photo without edits" "$(both $work/files/full.tif $work/files/again.tif)" "0"
[[ $(both $work/files/full.tif $work/files/plain.tif) == 0 ]] && { echo "FAILED the edits change nothing"; failed=1; }

echo "- sizes, of $full"
run deliver $second $edits $work/files/long.jpg "type=jpeg long=2048" \
    deliver $second $edits $work/files/short.jpg "type=jpeg short=1000" \
    deliver $second $edits $work/files/within.jpg "type=jpeg within=1080x1350" \
    deliver $second $edits $work/files/half.jpg "type=jpeg percent=50" \
    deliver $second $edits $work/files/same.jpg "type=jpeg long=90000" > $work/sizes; cat $work/sizes
max=$(( w > h ? w : h )) min=$(( w > h ? h : w ))
s=$(size $work/files/long.jpg); same "long edge 2048" $(( ${s%x*} > ${s#*x} ? ${s%x*} : ${s#*x} )) 2048
s=$(size $work/files/short.jpg); same "short edge 1000" $(( ${s%x*} > ${s#*x} ? ${s#*x} : ${s%x*} )) 1000
s=$(size $work/files/within.jpg); same "fits into 1080 x 1350" $(( ${s%x*} == 1080 && ${s#*x} <= 1350 || ${s#*x} == 1350 && ${s%x*} <= 1080 )) 1
same "half" "$(size $work/files/half.jpg)" "$(( w / 2 ))x$(( h / 2 ))"
same "no larger than it is" "$(size $work/files/same.jpg)" $full
sips -Z 600 $work/files/long.jpg --out $work/photos/small.jpg > /dev/null 2>&1
run deliver $work/photos/small.jpg - $work/files/enlarged.jpg "type=jpeg long=1500 enlarge" deliver $work/photos/small.jpg - $work/files/small.jpg "type=jpeg long=1500"
s=$(size $work/files/enlarged.jpg); same "enlarged" $(( ${s%x*} > ${s#*x} ? ${s%x*} : ${s#*x} )) 1500
same "not enlarged" "$(size $work/files/small.jpg)" "$(size $work/photos/small.jpg)"

echo "- colors"
for c in srgb p3 adobe prophoto; do
  run deliver $second $edits $work/files/$c.tif "type=tiff bits=16 long=1200 color=$c" > /dev/null
  echo "       $c: $(sips -g profile $work/files/$c.tif 2>/dev/null | awk -F': ' '/profile/ { print $2 }')"
done
# the same colors once a program has read the profile
for c in p3 adobe prophoto; do
  d=$($DEPS_PREFIX/bin/magick compare -metric MAE \( $work/files/srgb.tif -profile "/System/Library/ColorSync/Profiles/sRGB Profile.icc" \) \
    \( $work/files/$c.tif -profile "/System/Library/ColorSync/Profiles/sRGB Profile.icc" \) null: 2>&1 | sed 's/.*(\(.*\)).*/\1/')
  same "$c looks like sRGB, on average less than 2 of 256 steps away ($d)" $(( d < 0.008 )) 1
done

echo "- metadata"
fact=$work/photos/facts.jpg; cp $work/photos/small.jpg $fact
exiv -M"set Exif.Image.Artist Some Artist" -M"set Exif.Image.Copyright Some Owner" -M"set Exif.Image.Model TestCamera" -M"set Exif.Image.Make TestMaker" \
  -M"set Exif.GPSInfo.GPSLatitudeRef N" -M"set Exif.GPSInfo.GPSLatitude 59/1 54/1 30/1" -M"set Exif.GPSInfo.GPSLongitudeRef E" -M"set Exif.GPSInfo.GPSLongitude 10/1 45/1 0/1" \
  -M"set Xmp.dc.subject XmpBag boatword" -M"set Xmp.photoshop.City Placeword" -M"set Iptc.Application2.City Placeword" $fact
has() { # FILE: which of these facts it has
  local text="$(exiv -PEXIkt $1; strings -n 6 $1 | grep -E 'Some (Artist|Owner)|TestCamera|boatword|Placeword|GPSL|darktable:')"
  local found=()
  [[ $text == *"Some Artist"* ]] && found+=artist; [[ $text == *TestCamera* ]] && found+=camera; [[ $text == *boatword* ]] && found+=tag
  [[ $text == *Placeword* ]] && found+=city; [[ $text == *GPSL* ]] && found+=place; [[ $text == *"New Owner"* || $text == *New_Owner* ]] && found+=new
  [[ $text == *darktable:* || $text == *Xmp.darktable* || $text == *'darktable|'* ]] && found+=ENGINE
  grep -q 'Xmp\.dc\.subject.*format' <<< $text && found+=ENGINE-WORDS
  echo $found; }
run freeze "exposure=0.2" $fact $work/edits $work/files/fact.tif > $work/id; facts=$work/edits/$(awk '/frozen/ { print $2 }' $work/id).xmp
cp $facts $work/facts.xmp; cp $fact $work/photos/facts2.jpg
for t in $types; do
  f=$work/files/facts-$t
  run deliver $work/photos/facts2.jpg $work/facts.xmp $f-all "type=$t metadata=all location" deliver $work/photos/facts2.jpg $work/facts.xmp $f-noplace "type=$t metadata=all" \
    deliver $work/photos/facts2.jpg $work/facts.xmp $f-copyright "type=$t metadata=copyright copyright=New_Owner" deliver $work/photos/facts2.jpg $work/facts.xmp $f-none "type=$t metadata=none" | grep problem
  # darktable puts into the newer kinds only what it knows itself, and that is not the city
  case $t in jpeg|tiff|png) city=" city" ;; *) city= ;; esac
  same "$t, all with location" "$(has $f-all)" "artist camera tag$city place"
  same "$t, all" "$(has $f-noplace)" "artist camera tag"
  same "$t, copyright" "$(has $f-copyright)" "artist new"
  same "$t, none" "$(has $f-none)" ""
  same "$t, size" "$(size $f-all) $(size $f-none)" "$(size $fact) $(size $fact)"
done

echo "- what can go wrong"
head -c $(( $(stat -f %z $raw) / 3 )) $raw > $work/photos/cut.${source:e}; echo "no picture" > $work/photos/text.jpg; chmod 555 $work/locked
problem() { run "$@" | sed -n 's/.*problem: //p'; }
same "no photo" "$(problem deliver $work/photos/none.nef - $work/files/x.jpg type=jpeg)" "the photo’s file is not there"
same "no edits" "$(problem deliver $second $work/none.xmp $work/files/x.jpg type=jpeg)" "the photo’s edits could not be read"
same "not a photo" "$(problem deliver $work/photos/text.jpg - $work/files/x.jpg type=jpeg)" "?*"
same "a part is missing" "$(problem deliver $work/photos/cut.${source:e} - $work/files/x.jpg type=jpeg)" "*"
same "no folder" "$(problem deliver $second - $work/nowhere/x.jpg type=jpeg)" "the folder is not there"
same "a locked folder" "$(problem deliver $second - $work/locked/x.jpg type=jpeg)" "the folder can’t be written to"
[[ -e $work/files/x.jpg ]] && echo "       (the cut photo was exported as far as it goes)"
chmod 755 $work/locked

same "nothing new next to the photos" "$(ls $work/photos | grep -c xmp)" 0
(( failed )) && echo "SOME TESTS FAILED" || echo "ALL TESTS PASSED"
exit $failed
