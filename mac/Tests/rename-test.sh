#!/bin/zsh
# Tests new names and renaming on made-up files, without a window and without the
# engine: patterns, clashes, swaps, undo, and forced quits at every step.
#   BUILD_DIR  where the bridge was built; the test program goes there too
#   WORK_DIR   a new folder; every file that gets another name is in it
set -u; here=${0:a:h}; cd $here/..
: ${BUILD_DIR:?set BUILD_DIR, see README.md} ${WORK_DIR:?set WORK_DIR}
[[ ! -e $WORK_DIR ]] || { echo "$WORK_DIR was used before: choose a new folder"; exit 2 }
out=${BUILD_DIR:a}; mkdir -p $WORK_DIR; work=${WORK_DIR:a}; failed=0
xcrun swiftc -O -swift-version 5 -target arm64-apple-macosx$(sw_vers -productVersion) -module-cache-path $out/modules \
  -module-name RenameTest -I ../bridge/include Shared/{Engine,Area,Retouch}.swift Timor/{NamePattern,Sidecar,RenamePlan,Renamer}.swift Tests/Rename/main.swift \
  -L $out -ltimorbridge -Xlinker -rpath -Xlinker $out -o $out/rename_test || exit 1
test=$out/rename_test
$test names || failed=1
$test files $work || failed=1

echo "- forced quits at every step"
old="A.CR3=A.CR3 A.CR3.xmp=A.CR3.xmp B.CR3=B.CR3 C.CR3=C.CR3 D.CR3=D.CR3"
new="A.CR3=B.CR3 A.CR3.xmp=B.CR3.xmp B.CR3=A.CR3 C.CR3=D.CR3 D.CR3=E.CR3"
number=0
expect() { # WHAT EXPECTED: names as expected, library the same, and nothing else changed
  local got=("${(@f)$($test look $place)}")
  if [[ $got[1] == $2 && $got[2] == "library agrees" && "$got[3,-1]" == "$whole" ]]; then echo "ok      $1"
  else echo "FAILED  $1: $got[1], $got[2]"; failed=1; fi }
begin() { number=$((number + 1)); place=$work/quit-$number; mkdir -p $place; local all=("${(@f)$($test look $place)}"); whole="$all[3,-1]" }
for point in list file:1 file:2 file:3 file:4 file:5 file:6 files library end; do
  begin
  $test run $place new $point > /dev/null 2>&1; [[ $? == 137 ]] || { echo "FAILED  $point was not reached"; failed=1 }
  text=$($test recover $place); expect "renaming, stopped at $point: $text" $new
  $test run $place old > /dev/null; expect "  and undone" $old
  begin
  $test run $place new > /dev/null
  $test run $place old $point > /dev/null 2>&1; [[ $? == 137 ]] || { echo "FAILED  $point was not reached"; failed=1 }
  text=$($test recover $place); expect "undoing, stopped at $point: $text" $old
done
for point in list file:1 file:2 files library; do
  begin
  $test run $place new file:3 > /dev/null 2>&1; $test recover $place $point > /dev/null 2>&1; [[ $? == 137 ]] || { echo "FAILED  $point was not reached"; failed=1 }
  text=$($test recover $place); expect "stopped again while finishing, at $point: $text" $new
done
begin; $test run $place new file:3 > /dev/null 2>&1
mv $place/photos $place/away; echo "ok      the folder is gone: $($test recover $place)"
mv $place/away $place/photos; text=$($test recover $place); expect "and there again: $text" $new
begin; $test run $place new file:3 > /dev/null 2>&1
echo "someone's" > $place/photos/E.CR3 2> /dev/null; ls $place/photos | tr '\n' ' '; echo
text=$($test recover $place); echo "        a name was taken meanwhile: $text"
if [[ $(cat $place/photos/E.CR3) == "someone's" ]]; then echo "ok      that file was not replaced"; else echo "FAILED  that file was replaced"; failed=1; fi
[[ $failed == 0 ]] && echo "RENAMING: ALL TESTS PASSED" || echo "RENAMING: SOME TESTS FAILED"
exit $failed
