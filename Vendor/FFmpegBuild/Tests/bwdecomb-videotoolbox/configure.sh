#!/bin/sh
# Minimal macOS ffmpeg for compare.sh. Run inside an empty build directory:
#   SRC=<patched n9.1 tree> sh configure.sh && make -j ffmpeg
SRC=${SRC:?SRC=<FFmpeg tree with every build.sh patch applied>}
"$SRC/configure" \
  --disable-everything --disable-doc --disable-network --disable-ffplay --disable-autodetect \
  --enable-metal --enable-videotoolbox --enable-coreimage --enable-zlib --disable-sdl2 \
  --enable-protocol=file,pipe --enable-demuxer=rawvideo,yuv4mpegpipe,mpegts \
  --enable-decoder=rawvideo,mpeg2video --enable-parser=mpegvideo \
  --enable-encoder=wrapped_avframe,rawvideo \
  --enable-muxer=framemd5,null,rawvideo \
  --enable-filter=bwdecomb,bwdecomb_videotoolbox,bwdif,bwdif_videotoolbox,hwupload,hwdownload,format,null,setfield,testsrc2,scale
