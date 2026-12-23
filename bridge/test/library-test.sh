#!/bin/zsh
# Tests the bridge's library functions, and that photo folders stay as they are.
#   library-test.sh PHOTO_FOLDER    a folder with six or more raw files; it is copied
# Needs ENGINE_PREFIX and BUILD_DIR as bridge/build.sh does. Work files go to
# WORK_DIR, a folder that does not exist yet.
set -u
: ${ENGINE_PREFIX:?set ENGINE_PREFIX, see README.md} ${WORK_DIR:?set WORK_DIR to a new folder}
here=${0:a:h}; out=${BUILD_DIR:-$here/../../build}; out=${out:a}; source=${1:?a folder with raw files}
[[ -e $WORK_DIR ]] && { echo "$WORK_DIR exists already"; exit 2 }
mkdir -p $WORK_DIR/{photos/deeper,output,made,plain,cut}; work=${WORK_DIR:a}; photos=$work/photos
failed=0
part() { # DATA PART FOLDER...: runs one part in a new process
  mkdir -p $work/$1/{config,cache}
  $out/library_test $ENGINE_PREFIX $work/$1 "${@:2}" 2>> $work/log; }
must() { "$@" || failed=1; }
sql() { sqlite3 -readonly $work/$1/library.db $2; }
same() { # WHAT GOT EXPECTED
  if [[ $2 == $3 ]]; then echo "ok     $1: $2"; else echo "FAILED $1: $2, expected $3"; failed=1; fi }
# every file and folder: name, size, permissions, all times but the last access, contents
state() { ( cd $1; find . | LC_ALL=C sort | while IFS= read -r f; do
  stat -f '%N|%z|%Sp|%Fm|%Fc|%FB' $f; [[ -f $f && -r $f ]] && shasum -a 256 $f; done ) }

raws=($source/*(.N)); raws=(${raws:#*.(txt|xmp|TXT)}); (( $#raws >= 6 )) || { echo "too few photos"; exit 2 }
half=$(( $#raws / 2 ))
cp -c $raws[1,half] $photos/; cp -c $raws[half+1,-1] $photos/deeper/; cp -c $raws $work/made/
cp -c $raws[1,3] $work/plain/
for f in $raws; do
  cp -c $f $work/cut/whole-${f:t}
  for share in 50 97; do head -c $(( $(stat -f %z $f) * share / 100 )) $f > $work/cut/cut-$share-${f:t}; done
done

echo "- making darktable sidecars with four stars, a red label and an edit"
must part maker write-sidecars $work/made
for f in $raws; do
  n=${f:t}; to=$photos; [[ -e $photos/deeper/$n ]] && to=$photos/deeper
  if [[ $n == ${raws[2]:t} || $n == ${raws[-2]:t} ]]; then # these two: from Lightroom
    cat > $to/${n:r}.xmp <<'X'
<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
 <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
  xmp:Rating="5" xmp:Label="Blue" crs:Version="7.0" crs:ProcessVersion="6.7" crs:HasSettings="True" crs:Exposure2012="+2.00" crs:HasCrop="False"/>
</rdf:RDF></x:xmpmeta>
X
  else cp $work/made/$n.xmp $to/; fi
done
cp $work/made/${raws[1]:t}.xmp $photos/${${raws[1]:t}:r}_01.${raws[1]:e}.xmp # a second version
# files that are no photos, or that must be left alone
echo "not a picture" > $photos/broken.cr2; : > $photos/empty.nef; echo hello > $photos/notes.txt
cp -c $raws[1] $photos/no-access.dng; chmod 000 $photos/no-access.dng
cp -c $raws[1] $photos/.hidden.${raws[1]:e}; ln -s . $photos/circle
mkdir "$photos/Some.photoslibrary"; cp -c $raws[1] "$photos/Some.photoslibrary/"
sleep 1.1; state $photos > $work/before.txt
echo "  $(find $photos -name '*.xmp' | wc -l | tr -d ' ') sidecars, $(grep -c 'darktable:operation="exposure"' $photos/*.xmp $photos/deeper/*.xmp | grep -vc ':0$') with an exposure edit"

echo "- check: darktable's own way of importing does use them"
control() { mkdir -p $work/$1/{config,cache}; $ENGINE_PREFIX/bin/darktable-cli $photos/${raws[1]:t} $work/output/$1.jpg --width 64 \
  --core --configdir $work/$1/config --cachedir $work/$1/cache --library $work/$1/library.db --conf ignore_sidecar_files=$2 >> $work/log 2>&1
  sql $1 "SELECT COUNT(*) || ' versions, ' || MAX(flags & 7) || ' stars, ' || (SELECT COUNT(*) FROM color_labels WHERE color = 0 AND imgid = (SELECT MIN(id) FROM images)) || ' red, exposure edited in ' || (SELECT COUNT(DISTINCT imgid) FROM history WHERE operation = 'exposure' AND hex(op_params) LIKE '%00000040%') FROM images" }
same "with them" "$(control with FALSE)" "2 versions, 4 stars, 1 red, exposure edited in 2"
same "with our setting" "$(control without TRUE | cut -d, -f1,3-)" "1 versions, 0 red, exposure edited in 0"

echo "- import"
must part app import $photos
same "photos in the library" "$(sql app 'SELECT COUNT(*) FROM images')" $#raws
same "versions" "$(sql app 'SELECT COUNT(*) FROM images WHERE version > 0')" 0
same "stars, rejects, labels" "$(sql app 'SELECT SUM(flags & 15), (SELECT COUNT(*) FROM color_labels) FROM images')" "0|0"
same "edits" "$(sql app 'SELECT COUNT(*), (SELECT TOTAL(history_end) FROM images) FROM history')" "0|0.0"
echo "- mark, undo, edit, export"
must part app mark $photos
must part app edit $photos $work/output
[[ -s $work/output/edited.jpg ]] || { echo "FAILED nothing exported"; failed=1; }
echo "- restart"
must part app restarted $photos
echo "- ended by force, then started again"
part app killed $photos 2>/dev/null; same "exit status" $? 137
same "library check" "$(sqlite3 $work/app/library.db 'PRAGMA integrity_check')" ok
same "tag names check" "$(sqlite3 $work/app/config/data.db 'PRAGMA integrity_check')" ok
must part app restarted $photos
echo "- stop an import, and go on"
must part other stop-and-go-on $work/plain
echo "- files whose end is missing"
must part cut cut-off $work/cut
echo "- previews"
must part app previews $photos
echo "- remove from the library, restart, import again"
must part app remove $photos
must part app removed $photos
echo "- the photo folder afterwards"
state $photos > $work/after.txt
if cmp -s $work/before.txt $work/after.txt; then echo "ok     $(grep -c '|' $work/after.txt) files and folders unchanged: names, contents, sizes, permissions and times"
else echo "FAILED the folder changed:"; diff $work/before.txt $work/after.txt; failed=1; fi
chmod 644 $photos/no-access.dng
(( failed )) && echo "SOME TESTS FAILED" || echo "ALL TESTS PASSED"
exit $failed
