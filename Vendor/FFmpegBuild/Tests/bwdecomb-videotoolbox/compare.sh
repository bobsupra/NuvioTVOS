#!/bin/bash
# GPU bwdecomb_videotoolbox against CPU bwdecomb (framemd5 hash column), NV12 and P010,
# both field orders and both modes, testsrc2 at five sizes. Then psf=0 against CPU bwdif.
FF=${FF:-./ffmpeg}
HW="-init_hw_device videotoolbox=vt -filter_hw_device vt"
EMPTY=d41d8cd98f00b204e9800998ecf8427e
hash() { grep -v '^#' | awk -F, '{print $NF}' | md5 -q; }
run() { $FF -nostdin -v error $3 -lavfi "$1:r=25:d=1,$2" -f framemd5 - 2>&1 | hash; }
n=0; bad=0; ctl=0
for size in 160x120 320x240 720x480 1280x720 1920x1080; do
  src="testsrc2=s=$size"
  for fmt in nv12 p010; do
    if [ $fmt = p010 ]; then cin=format=yuv420p10le; gin=format=yuv420p10le,format=p010le; out=format=p010le
    else cin=format=nv12; gin=format=nv12; out=format=nv12; fi
    for par in tff bff; do for m in send_field send_frame; do
      c=$(run "$src" "$cin,setfield=$par,bwdecomb=mode=$m,$out")
      g=$(run "$src" "$gin,setfield=$par,hwupload,bwdecomb_videotoolbox=mode=$m,hwdownload,$out" "$HW")
      n=$((n+1))
      if [ "$c" != "$g" ] || [ "$c" = $EMPTY ]; then bad=$((bad+1)); echo "DIFF $size $fmt $par $m"; fi
      if [ $par = tff ] && [ $m = send_field ]; then
        x=$(run "$src" "$cin,setfield=$par,bwdecomb=mode=$m:psf=0,$out")
        [ "$x" != "$g" ] && ctl=$((ctl+1))
      fi
    done; done
  done
  for fmt in yuv420p yuv420p10le; do for m in send_field send_frame; do
    a=$(run "$src" "format=$fmt,setfield=tff,bwdif=mode=$m")
    b=$(run "$src" "format=$fmt,setfield=tff,bwdecomb=mode=$m:psf=0")
    n=$((n+1))
    if [ "$a" != "$b" ] || [ "$a" = $EMPTY ]; then bad=$((bad+1)); echo "DIFF psf0 $size $fmt $m"; fi
  done; done
done
echo "runs=$n different=$bad control_differs_from_bwdif=$ctl/10"
# Real interlaced MPEG-2 field pictures, when FATE's sample is given:
#   SAMPLE=<fate-suite>/mpeg2/mpeg2_field_encoding.ts
if [ -n "$SAMPLE" ]; then
  frun() { $FF -nostdin -v quiet $2 -i "$SAMPLE" -vf "$1" -f framemd5 - | hash; }
  for m in send_field send_frame; do
    for fmt in nv12 p010; do
      if [ $fmt = p010 ]; then cin=format=yuv420p10le; gin=format=yuv420p10le,format=p010le; out=format=p010le
      else cin=format=nv12; gin=format=nv12; out=format=nv12; fi
      c=$(frun "$cin,bwdecomb=mode=$m,$out")
      g=$(frun "$gin,hwupload,bwdecomb_videotoolbox=mode=$m,hwdownload,$out" "$HW")
      n=$((n+1))
      if [ "$c" != "$g" ] || [ "$c" = $EMPTY ]; then bad=$((bad+1)); echo "DIFF sample $fmt $m"; fi
    done
  done
  echo "with the sample: runs=$n different=$bad"
fi
[ $bad -eq 0 ]
