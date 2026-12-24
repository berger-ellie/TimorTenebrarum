#!/bin/zsh
# Tests that no photo is left with half of its edits when the program is stopped while it loads photos, and that photos are
# mended that an earlier version left like that.
#   half-test.sh PHOTO...    six photos; they are copied
# Needs ENGINE_PREFIX and BUILD_DIR as bridge/build.sh does. Work files go to WORK_DIR, a folder that does not exist yet.
set -u
: ${ENGINE_PREFIX:?set ENGINE_PREFIX, see README.md} ${WORK_DIR:?set WORK_DIR to a new folder}
here=${0:a:h}; out=${BUILD_DIR:-$here/../../build}; out=${out:a}
[[ -e $WORK_DIR ]] && { echo "$WORK_DIR exists already"; exit 2 }
(( $# == 6 )) || { echo "six photos, please"; exit 2 }
mkdir -p $WORK_DIR/{photos,made/config,made/cache}; work=${WORK_DIR:a}; failed=0
for f in $@; do cp -c $f $work/photos/; done
run() { $out/half_test $ENGINE_PREFIX $work/$1 ${@:2} >> $work/log 2>&1 || { echo "FAILED $*"; failed=1; } }
sql() { sqlite3 $work/$1/library.db $2; }
state() { # DATA: all that is stored about edits
  sql $1 "SELECT imgid, num, operation, enabled, hex(op_params), hex(blendop_params), multi_priority, multi_name FROM history ORDER BY 1, 2;
          SELECT imgid, num, formid, form, hex(points) FROM masks_history ORDER BY 1, 2, 3;
          SELECT * FROM timor_edits ORDER BY 1; SELECT * FROM timor_areas ORDER BY 1; SELECT imgid, iop_list, version FROM module_order ORDER BY 1;
          SELECT id, history_end, flags FROM images ORDER BY 1; SELECT imgid, hex(current_hash) FROM history_hash ORDER BY 1" > $work/$2; }
same() { # WHAT GOT EXPECTED
  if [[ $2 == $3 ]]; then echo "ok     $1: $2"; else echo "FAILED $1: $2, expected $3"; failed=1; fi }

run made make $work/photos; run made start; state made whole
same "photos with edits" "$(sql made 'SELECT COUNT(*) FROM timor_edits')" 5

echo "- while photos are loaded"
cp -cR $work/made $work/load; $out/half_test $ENGINE_PREFIX $work/load load > $work/sql 2>&1 || { echo "FAILED to load them"; failed=1; }
same "steps written outside of a transaction" "$(awk '/BEGIN TRANSACTION/ { inside = 1 } /COMMIT TRANSACTION/ { inside = 0 }
  !inside && /"(INSERT|UPDATE|DELETE|INSERT OR REPLACE)( INTO| FROM)? main\.(history|masks_history|module_order|history_hash)/ { n++ } END { print n + 0 }' $work/sql)" 0
(( $(grep -c 'DELETE FROM main.history' $work/sql) >= 6 )) || { echo "FAILED the photos were not loaded"; failed=1 }
state load loaded; cmp -s $work/whole $work/loaded && echo "ok     loading changes nothing" || { echo "FAILED loading changed something"; failed=1 }

echo "- photos that have lost the end of their history"
own="(SELECT IFNULL((SELECT basis FROM timor_edits AS e WHERE e.imgid = i.id), history_end) FROM images AS i WHERE id = imgid)"
all="(SELECT history_end FROM images WHERE id = imgid)"
cut() { # WHAT IS LEFT, AS SQL, SINCE. SINCE: 1 if an earlier version has stored them again since
  rm -rf $work/cut; cp -cR $work/made $work/cut
  sql cut "DELETE FROM timor_done WHERE what = 'half'; DELETE FROM masks_history; DELETE FROM history WHERE num >= $2"
  if [[ $3 == 1 ]]; then
    sql cut "UPDATE images SET history_end = (SELECT COUNT(*) FROM history WHERE imgid = id);
             UPDATE timor_edits SET basis = MIN(basis, (SELECT COUNT(*) FROM history AS h WHERE h.imgid = timor_edits.imgid))"
  else # every other one with an entry that was only begun
    sql cut "INSERT INTO history (imgid, num) SELECT id, n FROM (SELECT id, history_end, (SELECT COUNT(*) FROM history WHERE imgid = id) AS n
             FROM images) WHERE id % 2 AND n < history_end"
  fi
  state cut before; run cut start; state cut after
  if cmp -s $work/whole $work/before; then echo "FAILED $1: nothing was cut"; failed=1
  elif cmp -s $work/whole $work/after; then echo "ok     $1: everything is there again"
  else echo "FAILED $1: not as before"; diff $work/whole $work/after | cut -c1-160 | head -4; failed=1; fi
}
cut "nothing left" 0 0
cut "one step left" 1 0
cut "seven steps left" 7 0
cut "the last of the engine's own missing" "$own - 1" 0
cut "only the engine's own left" "$own" 0
cut "the last step missing" "$all - 1" 0
cut "one step left, and stored again since" 1 1
cut "the last of the engine's own missing, and stored again since" "$own - 1" 1
same "still to be stored again" "$(sql cut 'SELECT COUNT(*) FROM timor_again')" 0
(( failed )) && echo "FAILED" || echo "all fine"
exit $failed
