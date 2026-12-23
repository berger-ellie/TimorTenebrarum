#!/bin/zsh
# Tests renaming with real photos and the real library, without a window. Run
# rename-test.sh first: it builds the test program.
#   shoot-test.sh PHOTO_FOLDER [COUNT]   a folder with raw files. They are copied,
#                                        up to COUNT of them (default: 11)
#   ENGINE_PREFIX, BUILD_DIR             as for bridge/build.sh
#   WORK_DIR                             a new folder; only files in it are renamed
set -u
: ${ENGINE_PREFIX:?set ENGINE_PREFIX, see README.md} ${BUILD_DIR:?set BUILD_DIR} ${WORK_DIR:?set WORK_DIR}
source=${1:?a folder with raw files}; count=${2:-11}; test=${BUILD_DIR:a}/rename_test
[[ -e $WORK_DIR ]] && { echo "$WORK_DIR was used before: choose a new folder"; exit 2 }
mkdir -p $WORK_DIR/photos; work=${WORK_DIR:a}; photos=$work/photos; failed=0
part() { mkdir -p $work/$1/{config,cache}; $test shoot $ENGINE_PREFIX $work/$1 $photos "${@:2}" 2>> $work/log; }
same() { if [[ $2 == $3 ]]; then echo "ok      $1"; else echo "FAILED  $1: ${2[1,400]}, expected ${3[1,400]}"; failed=1; fi }
# contents, number on the disk, size, time of writing and permissions of every file, without its name
state() { ( cd $photos; for f in *(.N); do echo "$(shasum -a 256 < $f)|$(stat -f '%i|%z|%Fm|%FB|%Sp' $f)"; done ) | LC_ALL=C sort | shasum -a 256 }
marks() { grep '|' $1 | cut -d'|' -f1,4,5 }
raws=($source/*(.N)); raws=(${raws:#*.(txt|xmp|TXT)}); cp -c $raws[1,count] $photos/
first=($photos/*(.N:t)); echo "- $#first raw files"
# one with a JPEG, and two with edits: from darktable (and a second version), and from Lightroom
cp $raws[1] $work/one.${raws[1]:e}; sips -s format jpeg -Z 1200 $work/one.${raws[1]:e} --out $photos/${${raws[1]:t}:r}.JPG > /dev/null 2>&1 || echo "        no JPEG was made"
mkdir -p $work/{maker/config,maker/cache}; edited=${raws[2]:t}
${BUILD_DIR:a}/library_test $ENGINE_PREFIX $work/maker write-sidecars $work/one-folder > /dev/null 2>&1
mkdir -p $work/edits; cp -c $raws[2] $work/edits/; ${BUILD_DIR:a}/library_test $ENGINE_PREFIX $work/maker write-sidecars $work/edits >> $work/log 2>&1
cp $work/edits/$edited.xmp $photos/$edited.xmp; cp $work/edits/$edited.xmp $photos/${edited:r}_01.${edited:e}.xmp
echo '<x:xmpmeta xmlns:x="adobe:ns:meta/"/>' > $photos/${${raws[3]:t}:r}.xmp
echo "a list" > $photos/notes.txt
# what darktable itself finds beside the photo with this name
darktable() { mkdir -p $work/$1/{config,cache}; $ENGINE_PREFIX/bin/darktable-cli $photos/$2 $work/$1.jpg --width 64 \
  --core --configdir $work/$1/config --cachedir $work/$1/cache --library $work/$1/library.db --conf ignore_sidecar_files=FALSE >> $work/log 2>&1
  sqlite3 -readonly $work/$1/library.db "SELECT COUNT(*) || ' versions, ' || MAX(flags & 7) || ' stars, exposure edited in ' || (SELECT COUNT(DISTINCT imgid) FROM history WHERE operation = 'exposure' AND hex(op_params) LIKE '%00000040%') FROM images" }
known=$(darktable before $edited); echo "        darktable itself finds: $known"
[[ $known == 2\ versions* ]] || { echo "FAILED  the edits for this test are not right"; failed=1 }
whole=$(state); names=$(ls $photos)

echo "- import, mark, rename"
part data import mark list > $work/1.txt; grep -v '|' $work/1.txt
part data rename:Harbor small list > $work/2.txt; grep -v '|' $work/2.txt; grep -q FAILED $work/2.txt && failed=1
ls $photos | head -8 | sed 's/^/        /'
same "photos and marks belong together as before" "$(marks $work/2.txt)" "$(marks $work/1.txt)"
same "the first names are remembered" "$(grep '|' $work/2.txt | cut -d'|' -f3)" "$(grep '|' $work/1.txt | cut -d'|' -f2)"
same "contents, times and permissions" "$(state)" "$whole"
id=$(grep "|$edited|" $work/1.txt | cut -d'|' -f1); now=$(grep "^$id|" $work/2.txt | cut -d'|' -f2)
same "darktable itself finds the edits beside $now" "$(darktable after $now)" "$known"
same "nothing is left under an old name" "$(cd $photos; ls | grep -vE '_Harbor_[0-9]+(_01)?\.' | tr '\n' ' ')" "notes.txt "
part data import list > $work/3.txt
same "importing the folder again" "$(grep -o 'import: 0 new' $work/3.txt)" "import: 0 new"
echo "- undo in a new start of the program"
part data undo list > $work/4.txt; grep -v '|' $work/4.txt
same "every old name" "$(ls $photos)" "$names"
same "photos and marks" "$(cut -d'|' -f1,2,4,5 $work/4.txt | grep '|')" "$(cut -d'|' -f1,2,4,5 $work/1.txt | grep '|')"
same "contents, times and permissions" "$(state)" "$whole"
echo "- forced quits"
for point in list file:1 file:5 files library end; do
  part data rename:Pier:$point > /dev/null 2>&1; [[ $? == 137 ]] || { echo "FAILED  $point was not reached"; failed=1 }
  part data list > $work/5.txt; grep -v '|' $work/5.txt
  same "renaming, stopped at $point" "$(marks $work/5.txt | grep '|')$(grep -c 'Pier.*there$' $work/5.txt)" "$(marks $work/1.txt | grep '|')$(grep -c '|' $work/1.txt)"
  part data undo:$point > /dev/null 2>&1; [[ $? == 137 ]] || { echo "FAILED  $point was not reached"; failed=1 }
  part data list > $work/5.txt; grep -v '|' $work/5.txt
  same "undoing, stopped at $point" "$(ls $photos; cut -d'|' -f1,2,4,5 $work/5.txt | grep '|')" "$names
$(cut -d'|' -f1,2,4,5 $work/1.txt | grep '|')"
done
same "contents, times and permissions after all this" "$(state)" "$whole"
for db in library data; do same "$db.db" "$(sqlite3 -readonly $work/data/$( [[ $db == data ]] && echo config/data || echo library ).db 'PRAGMA integrity_check')" ok; done
[[ $failed == 0 ]] && echo "RENAMING REAL PHOTOS: ALL TESTS PASSED" || echo "RENAMING REAL PHOTOS: SOME TESTS FAILED"
exit $failed
