# Equality checks for bwdecomb_videotoolbox

`compare.sh` checks that `patches/bwdecomb-videotoolbox.patch` still gives the output of CPU `bwdecomb`, and that `bwdecomb` with `psf=0` still equals CPU `bwdif`. Run it after any change to the bwdif or bwdecomb patches and after every FFmpeg tag bump.

The reason is a coupling the compiler does not check. `bwdecomb_videotoolbox` loads `bwdif_videotoolbox`'s metallib, looks up its `deint` and `deint_uv` kernels by name and keeps its own copy of bwdif's `deintParams` struct. A renamed kernel makes the filter fail at init, which the engine survives by falling back to `bwdif_videotoolbox`. A changed struct or texture format may not fail at all and give wrong pictures. Nothing in `swift test` catches that.

It comes from AetherEngine issue 1230 (classicjazz) and runs on macOS only, because it needs the GPU.

## Steps

1. Prepare an FFmpeg n9.1 tree with every `build.sh` patch applied (the `patch_ffmpeg_*` functions in their order).
2. In an empty build directory: `SRC=<that tree> sh configure.sh && make -j ffmpeg`.
3. In the same directory: `bash compare.sh`. With `SAMPLE=<fate-suite>/mpeg2/mpeg2_field_encoding.ts` it also runs FFmpeg's MPEG-2 field-picture sample.

It compares framemd5 hashes of the GPU filter (NV12 and P010) against the CPU filter (8-bit and `yuv420p10le`), both field orders and both modes, on `testsrc2` at five sizes. Expected: `different=0` and exit code 0. The control line counts the inputs where the GPU output differs from bwdif's, so the comparison saw a weave at all. The smallest size weaves nothing, so 8 of 10 is the normal count.

Last run: 2026-12-09 on an M1 against n9.1 with FFmpegBuild 4.0.1's patches, 60 of 60 equal, the sample 4 of 4, control 8 of 10.
