# Themeprint

Nuvio's own fingerprints of a sound. It tells where a few seconds of an episode sound like other episodes, by the
loudest places of the sound. `SoundProgram` (Core/Skip) calls it through the bridging header; Nuvio for Android has the
same files, so what one device learned another one knows.

- `themeprint.c`: finds the points while the sound comes and writes them in the format described in `themeprint.h`,
  about 10 KB a minute.
- `themeprint_find.c`: looks for a few seconds among the sounds it knows, also where one of the two plays 4 % faster. In
  memory only, for the handful of sounds an episode is compared with.
- `shazam_file.c`: reads the file format of ShazamKit, which the older fingerprints are in, as the open source project
  [SongRec](https://github.com/marin-m/SongRec) describes it. Nothing of ShazamKit itself is here.
- `pffft`: a Fourier transform by Julien Pommier (FFTPACK license, in the file).
