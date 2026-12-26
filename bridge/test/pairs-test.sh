#!/bin/zsh
# Tests that a raw file and its JPEG or HEIF are one photo, also in a library from before that was so.
# It makes its own pictures.
#   ENGINE_PREFIX, BUILD_DIR  as for bridge/build.sh
#   WORK_DIR                  a folder that does not exist yet
set -u; here=${0:a:h}
: ${ENGINE_PREFIX:?set ENGINE_PREFIX, see README.md} ${WORK_DIR:?set WORK_DIR to a new folder}
out=${BUILD_DIR:-$here/../../build}; out=${out:a}; failed=0
[[ -e $WORK_DIR ]] && { echo "$WORK_DIR exists already"; exit 2 }
part() { $out/pairs_test $ENGINE_PREFIX $WORK_DIR $1 2>> $WORK_DIR/log || failed=1 }
mkdir -p $WORK_DIR
part first
sqlite3 $WORK_DIR/library.db "DROP TABLE timor_pairs; INSERT OR REPLACE INTO history_hash (imgid, current_hash) SELECT id, X'01' FROM images WHERE filename IN ('c.hif', 'g.JPG')" || failed=1
part old
part again
(( failed )) && echo "PAIRS: SOME TESTS FAILED" || echo "PAIRS: ALL TESTS PASSED"
exit $failed
