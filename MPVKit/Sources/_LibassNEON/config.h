// Configuration of the libass files here, instead of the one libass's own build writes.
#ifndef LIBASS_CONFIG_H
#define LIBASS_CONFIG_H

#define HAVE_STRDUP 1
#define HAVE_STRNDUP 1

#if defined(__aarch64__)
#define CONFIG_ASM 1
#define ARCH_AARCH64 1
#else
#define CONFIG_ASM 0
#endif

// Apple's linkers expect an underscore before C names.
#define PREFIX 1

#endif
