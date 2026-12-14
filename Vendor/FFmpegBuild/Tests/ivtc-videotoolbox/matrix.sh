#!/bin/sh
# Every fixture through every option set, CPU against GPU. Needs GPU access.
cd "$(dirname "$0")"
set_opts() {
  case $1 in
    A) FM="order=auto:combmatch=full"; DM="" ;;
    B) FM="combmatch=sc"; DM="" ;;
    C) FM="combmatch=none"; DM="-" ;;
    D) FM="mode=pc:combmatch=full"; DM="-" ;;
    E) FM="mode=pc_u:combmatch=full"; DM="-" ;;
    F) FM="mchroma=0:combmatch=full"; DM="chroma=0" ;;
    G) FM="order=bff:field=top:combmatch=full"; DM="blockx=16:blocky=16" ;;
    H) FM="y0=100:y1=200:combmatch=full:cthresh=4:combpel=40:blockx=8:blocky=32"; DM="cycle=4" ;;
    I) FM="cthresh=-1:combmatch=full"; DM="mixed=1" ;;
    J) FM="combmatch=full:scthresh=2"; DM="dupthresh=3:scthresh=5" ;;
    # K to M aim at comb_count's tiles (AetherEngine #1243): half-blocks larger than a 32x32
    # tile, the smallest blocks (256 per tile, every counter used), and a wide, short one.
    K) FM="combmatch=full:blockx=128:blocky=64:combpel=200"; DM="blockx=128:blocky=64" ;;
    L) FM="combmatch=full:blockx=4:blocky=4:combpel=8:cthresh=3"; DM="blockx=4:blocky=4" ;;
    M) FM="mode=pc_u:combmatch=full:blockx=64:blocky=8:combpel=60"; DM="cycle=6" ;;
  esac
}
SD="tc480_tff tc480_bff true60i_480 tc480_noise tc480_mandel tc576_tff"
HD="tc1080_tff"
for f in $SD; do for o in A B C D E F G H I J; do set_opts $o
  in=fixtures/$f.mkv; [ -e "$in" ] || in=fixtures/$f.ts
  ./compare.sh "$f-$o" "$in" "$FM" "$DM"; done; done
for f in $HD; do for o in ${HD_SETS:-A B C}; do set_opts $o
  in=fixtures/$f.mkv; [ -e "$in" ] || in=fixtures/$f.ts
  ./compare.sh "$f-$o" "$in" "$FM" "$DM"; done; done
# Sizes that are not whole 32x8 groups or 32x32 tiles, odd chroma widths, and one near the
# 32x16 minimum. The CPU filter refuses 128x64 blocks on 40x20, so tc40x20-K reads EXIT on both.
EDGE="tc714x484 tc1442x1084 tc40x20"
for f in $EDGE; do for o in ${EDGE_SETS:-A B C D E F G H I J}; do set_opts $o
  ./compare.sh "$f-$o" "fixtures/$f.mkv" "$FM" "$DM"; done; done
for f in $SD $HD $EDGE; do for o in K L M; do set_opts $o
  in=fixtures/$f.mkv; [ -e "$in" ] || in=fixtures/$f.ts
  ./compare.sh "$f-$o" "$in" "$FM" "$DM"; done; done
