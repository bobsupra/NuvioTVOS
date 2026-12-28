#!/bin/bash
# fetch.sh: the sources, from their GitHub releases, checked and unpacked next to this script
set -euo pipefail
W=$(cd "$(dirname "$0")" && pwd); mkdir -p "$W/dl"; cd "$W/dl"
get() {   # address sha256
  local f=${1##*/}; [ -f "$f" ] || curl -fL --retry 3 -o "$f" "$1"
  echo "$2  $f" | shasum -a 256 -c -
}
get https://github.com/arvidn/libtorrent/releases/download/v2.1.3/libtorrent-rasterbar-2.1.3.tar.gz de05681acc564651211b4351af7d633a7a225587f0604611d657729dec299ae6
get https://github.com/boostorg/boost/releases/download/boost-1.93.0/boost-1.93.0-b2-nodocs.tar.xz 1baff5ff15cf3a36b09711761b2487bab4ad8a32b752419e60ea0c99ee04320f
get https://github.com/openssl/openssl/releases/download/openssl-3.5.10/openssl-3.5.10.tar.gz 809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03
cd "$W"; rm -rf src-lt src-ssl src-boost; mkdir src-lt src-ssl src-boost
tar xf dl/libtorrent-rasterbar-2.1.3.tar.gz -C src-lt --strip-components 1
tar xf dl/openssl-3.5.10.tar.gz -C src-ssl --strip-components 1
tar xf dl/boost-1.93.0-b2-nodocs.tar.xz -C src-boost --strip-components 1 boost-1.93.0/boost
