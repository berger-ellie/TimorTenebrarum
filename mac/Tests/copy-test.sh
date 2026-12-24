#!/bin/zsh
# Tests copying from a memory card on made-up files, without a window and without the engine:
# folders and names, photos that were copied before, cards and disks that fail, and forced
# quits at every step. Plain folders stand in for the card.
#   BUILD_DIR  where the bridge was built; the test program goes there too
#   WORK_DIR   a new folder; everything is in it
set -u; here=${0:a:h}; cd $here/..
: ${BUILD_DIR:?set BUILD_DIR, see README.md} ${WORK_DIR:?set WORK_DIR}
[[ ! -e $WORK_DIR ]] || { echo "$WORK_DIR was used before: choose a new folder"; exit 2 }
out=${BUILD_DIR:a}; mkdir -p $WORK_DIR; work=${WORK_DIR:a}; failed=0
if [[ -z ${COPY_TEST:-} ]]; then
  xcrun swiftc -O -swift-version 5 -target arm64-apple-macosx$(sw_vers -productVersion) -module-cache-path $out/modules \
    -module-name CopyTest -I ../bridge/include Shared/{Engine,Area,Retouch}.swift Timor/{NamePattern,Sidecar,RenamePlan,Renamer,Card,CopyPlan,Copier}.swift Tests/Copy/main.swift \
    -L $out -ltimorbridge -Xlinker -rpath -Xlinker $out -o $out/copy_test || exit 1
fi
test=${COPY_TEST:-$out/copy_test}
$test plans $work/plans || failed=1
$test copies $work/copies || failed=1

number=0
begin() { number=$((number + 1)); place=$work/quit-$number; $test card $place; whole=$(cd $place/card; find . -type f | sort | xargs cksum) }
# WHAT NAMES: after the copy has gone on, everything is as if nothing had happened
expect() {
  local got=("${(@f)$($test look $place)}") now=$(cd $place/card; find . -type f | sort | xargs cksum)
  if [[ $got[1] == $2 && $got[2] == "library agrees" && $got[4] == "all are whole" && $got[5] == "lists: 0" && $got[3] != *timor-* && $now == $whole ]]; then echo "ok      $1"
  else echo "FAILED  $1: $got[1], $got[2], $got[3], $got[4], $got[5]$([[ $now == $whole ]] || echo ", the card has changed")"; failed=1; fi }
kept="IMG_0001.JPG=2026-12-23/IMG_0001.JPG IMG_0001.RAF=2026-12-23/IMG_0001.RAF IMG_0002.RAF=2026-12-23/IMG_0002.RAF IMG_0003.JPG=2026-12-23/IMG_0003.JPG IMG_0009.RAF=2026-12-24/IMG_0009.RAF"
kept=${kept/IMG_0001.JPG=/IMG_0001.RAF=2026-12-23\/IMG_0001-2.RAF IMG_0001.JPG=}
new="IMG_0001.JPG=2026-12-23/Harbor_001.JPG IMG_0001.RAF=2026-12-23/Harbor_001.RAF IMG_0002.RAF=2026-12-23/Harbor_002.RAF IMG_0003.JPG=2026-12-23/Harbor_003.JPG IMG_0001.RAF=2026-12-23/Harbor_004.RAF IMG_0009.RAF=2026-12-24/Harbor_001.RAF"
for names in kept new; do
  echo "- forced quits at every step, with $names names"
  begin; $test run $place $names > /dev/null; expect "a copy without one" ${(P)names}
  text=$($test run $place $names); expect "the same card again: $text" ${(P)names}
  for point in list {piece,written,file}:{1..8} {complete,names,placed}:{1..5} name:{1..8} end; do
    begin
    $test run $place $names $point > /dev/null 2>&1; [[ $? == 137 ]] || { echo "FAILED  $point was not reached"; failed=1 }
    text=$($test recover $place)
    half=("${(@f)$($test look $place)}")
    [[ $half[2] == "library agrees" && $half[4] == "all are whole" && $half[5] == "lists: 0" && $half[3] != *timor-* ]] || { echo "FAILED  after $point: $half"; failed=1 }
    $test run $place $names > /dev/null; expect "stopped at $point: $text" ${(P)names}
  done
done
echo "- stopped again while it is put in order"
for first in complete:3 name:1 placed:2; do for point in name known; do
  begin
  $test run $place new $first > /dev/null 2>&1; $test recover $place $point > /dev/null 2>&1
  $test recover $place > /dev/null; $test run $place new > /dev/null; expect "after $first, at $point" $new
done; done
begin; $test run $place new name:3 > /dev/null 2>&1
mv $place/to $place/away; echo "ok      the folder is gone: $($test recover $place)"
mv $place/away $place/to; $test recover $place > /dev/null; $test run $place new > /dev/null; expect "and there again" $new
[[ $failed == 0 ]] && echo "COPYING: ALL TESTS PASSED" || echo "COPYING: SOME TESTS FAILED"
exit $failed
