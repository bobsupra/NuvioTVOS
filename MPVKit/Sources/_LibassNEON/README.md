# libass's ARM routines

`Libass.xcframework` is built without libass's AArch64 assembly, so libass draws, blurs and blends
subtitles with its plain C routines. In a heavy scene (blurred signs that change every frame, 4K)
one frame took about 8.7 ms with them and 2.5 ms with the assembly on an M6, for the same picture.

libass picks its routines in one function, `ass_bitmap_engine_init`, which has an object file of its
own in the framework. This target holds that file, built with the assembly it can pick then. The
linker takes the function from here, as it only opens the framework for what is still missing.

From libass 0.17.5, unchanged: `ass_bitmap_engine.c`, `ass_bitmap_engine.h`, `ass_compat.h`,
`x86/cpuid.h`, `aarch64/`, `COPYING`. `config.h` and the `neon_*.S` files, which leave the assembly
out on Intel, are Nuvio's.

**When `Libass` in `Package.swift` moves to another version, take these files from that version too:**
the two must agree on `BitmapEngine`. `testLibassMatchesItsARMRoutines` fails as a reminder.
