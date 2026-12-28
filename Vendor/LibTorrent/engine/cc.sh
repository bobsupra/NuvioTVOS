#!/bin/bash
# cc.sh file: one libtorrent source into $OUT/obj (CXX, FLAGS and OUT from build.sh)
o=$OUT/obj/$(echo "$1" | tr / _).o; [ -f "$o" ] && exit 0
$CXX $FLAGS -DTORRENT_BUILDING_LIBRARY -c "$1" -o "$o.tmp" 2>> $OUT/errors.txt && mv "$o.tmp" "$o" || { echo "FAILED $1"; exit 1; }
