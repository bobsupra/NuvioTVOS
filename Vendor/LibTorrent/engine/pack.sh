#!/bin/bash
# pack.sh [folder]: LibTorrentEngine.xcframework for the Apple TV and its simulator, from build.sh's results and
# the wrapper; into the folder above unless told otherwise
set -euo pipefail
W=$(cd "$(dirname "$0")" && pwd); D=${1:-$W/..}; H=$W/../TorrentEngine.h; rm -rf $W/out/pack; mkdir -p $W/out/pack/Headers; cp $H $W/out/pack/Headers/
A=()
for k in tv sim intel; do [ $k = tv ] && n=appletvos || n=appletvsimulator
  $(xcrun --sdk $n -f clang++) $(cat $W/out/$k/flags) -I$W/.. -fobjc-arc -c $W/wrapper/TorrentEngine.mm -o $W/out/$k/wrapper.o
  libtool -static -no_warning_for_no_symbols -o $W/out/$k/engine.a $W/out/$k/wrapper.o $W/out/$k/libtorrent-all.a; done
cp $W/out/tv/engine.a $W/out/pack/libTorrentEngine-appletvos.a
lipo -create $W/out/sim/engine.a $W/out/intel/engine.a -output $W/out/pack/libTorrentEngine-appletvsimulator.a
for n in appletvos appletvsimulator; do A+=(-library $W/out/pack/libTorrentEngine-$n.a -headers $W/out/pack/Headers); done
rm -rf $D/LibTorrentEngine.xcframework; xcodebuild -create-xcframework "${A[@]}" -output $D/LibTorrentEngine.xcframework | tail -1
du -sh $D/LibTorrentEngine.xcframework/*
