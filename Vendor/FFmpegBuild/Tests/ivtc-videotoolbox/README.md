# Equality checks for fieldmatch_videotoolbox and decimate_videotoolbox

These scripts check that `patches/ivtc-videotoolbox.patch` still gives the output of CPU `fieldmatch` and `decimate`. Run them after any change to the patch and after every FFmpeg tag bump. The GPU filters copy the CPU filters' decision code, so an upstream change to `vf_fieldmatch.c` or `vf_decimate.c` would apply cleanly and still make the two disagree. Nothing in `swift test` catches that.

They come from AetherEngine issue 1108 (classicjazz) and run on macOS only, because they need the GPU.

## Layout

The scripts expect this next to each other:

```
<dir>/ffmpeg-src      FFmpeg at the pinned tag (n9.1) with every build.sh patch applied, or at least bwdif-videotoolbox and ivtc-videotoolbox
<dir>/ivtc-tests      a copy of this folder, with a fixtures/ folder inside
```

## Steps

1. In `ffmpeg-src`, run `ivtc-configure.sh` (a minimal macOS build), then `make ffmpeg`.
2. `make-fixtures.sh` writes the test clips into `fixtures/` with a Homebrew ffmpeg. It needs the GPL `telecine` and `tinterlace` filters, which is why it uses Homebrew's build. The clips are only inputs.
3. `harness/build.sh`, then `harness/harness_fm <ffmpeg-src>/libavfilter/metal/vf_fieldmatch_videotoolbox.metal` and `harness/harness_dm <ffmpeg-src>/libavfilter/metal/vf_decimate_videotoolbox.metal`. They compare every number the decision code reads against `vf_fieldmatch.c` and `vf_decimate.c` compiled from the same tree. Expected: `0 differences` and exit code 0.
   The harnesses drive the kernels of `ivtc-videotoolbox-speed.patch` (AetherEngine #1243), so the tree needs both IVTC patches. They dispatch as the wrappers do (whole 32x8 groups, one 32x32 tile per `comb_count` group, one 32-thread group per `block_diff` half-block) and run the wrappers' init checks first: a `.metal` file built with another `TGX`, `TGY`, `CTH` or `BDN` is refused with the wrappers' message, not compared. Comb cases on a frame no taller than half a block are skipped and counted, since `config_input` refuses them in both filters.
4. `matrix.sh` runs every clip through ten option sets (all of them on 1080 with `HD_SETS="A B C D E F G H I J"`), three more sets aimed at `comb_count`'s tiles (K to M) and three clips whose sizes are not whole 32x8 groups or 32x32 tiles, CPU against GPU, and compares the framemd5 (timestamps included), `fieldmatch`'s per-frame debug line and `decimate`'s per-cycle lines. Every line should read `same` three times.

`timing-engine.sh` compares AetherEngine's GPU-engine chain with CPU and GPU cadence filters. `platform-compile.sh` compiles the kernels and wrappers for every Apple platform.

Last run with `ivtc-videotoolbox-speed2.patch`: 2026-12-26 on an M1 against n9.1 with every FFmpegBuild 4.4.0 patch. Harness 0 differences (fieldmatch 38400 cases, decimate 480). Matrix with the default three `HD_SETS`, 122 of 123 identical; the 123rd is `tc40x20-K`, which the CPU filter refuses too.

Last run with `ivtc-videotoolbox-speed.patch`: 2026-12-11 on an M1 against n9.1 with every FFmpegBuild 4.1.0 patch, matrix with `HD_SETS` set to all ten, 129 of 130 identical; the 130th is `tc40x20-K`, which the CPU filter refuses too.

Harness, last run: 2026-12-23 on an M1 Max against n9.1 with every FFmpegBuild 4.2.2 patch file, 0 differences (fieldmatch 38400 cases, 9600 skipped; decimate 480). Five kernel copies broken on purpose (the `comb_count` halo row, the picture's last column in `block_diff`, lane 255 of the `match_sums` reduction, `TGY` 4, `BDN` 64) were each caught.

Without the speed patch, with the harnesses of before it: 2026-12-04 on an M1 against n9.1, harness 0 differences (fieldmatch 15000 cases, decimate 288), matrix 63 of 63 identical. Before that: 2026-11-22 against n8.1.3, same result.

n9.1 changed three things in `vf_fieldmatch.c` and one in `vf_decimate.c`. `compare_fields` stops at `y < height - 1 - fbase` (`20ef677352`); `fbase` is 1 or 2, so on the even plane heights the GPU filter accepts it runs as often as before, and the kernels did not change. The new height bound (`3e6cf7803c`) is copied into `fieldmatch_videotoolbox`. The chroma marking (`6760d6b338`) only runs with `chroma=1`, which the GPU filter refuses. `decimate_videotoolbox` already had the chroma block bound of `590fb407b0`.
