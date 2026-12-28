#!/bin/bash
# build.sh sim|intel|tv [jobs]: OpenSSL (TLS for https trackers) and libtorrent 2.1.3 as one static library,
# for the tvOS simulator (Apple silicon or Intel) or the Apple TV
set -euo pipefail
W=$(cd "$(dirname "$0")" && pwd); K=${1:-sim}; J=${2:-4}
case $K in sim) SDK=appletvsimulator; T=arm64-apple-tvos17.0-simulator; M=arm64;;
  intel) SDK=appletvsimulator; T=x86_64-apple-tvos17.0-simulator; M=x86_64;;
  tv) SDK=appletvos; T=arm64-apple-tvos17.0; M=arm64;; esac
ROOT=$(xcrun --sdk $SDK --show-sdk-path); OUT=$W/out/$K; mkdir -p $OUT/ssl $OUT/obj
if [ ! -f $OUT/ssl/libssl.a ]; then cd $OUT/ssl
  CC="$(xcrun --sdk $SDK -f clang)" CFLAGS="-target $T -isysroot $ROOT -O2" perl $W/src-ssl/Configure darwin64-$M-cc no-shared no-tests no-apps no-async no-engine no-module no-legacy no-docs no-dso no-ui-console no-quic no-ssl3 no-comp --prefix=/nuvio --openssldir=/nuvio/ssl > configure.log 2>&1
  nice make -j$J build_libs > make.log 2>&1; fi
echo "ssl $(date +%T)"
FLAGS="-target $T -isysroot $ROOT -std=c++17 -O2 -g0 -fvisibility=hidden -fvisibility-inlines-hidden -DNDEBUG -DTORRENT_ABI_VERSION=100 -DTORRENT_USE_RTC=0 -DTORRENT_USE_I2P=0 -DTORRENT_DISABLE_MUTABLE_TORRENTS -DTORRENT_DISABLE_SUPERSEEDING -DTORRENT_DISABLE_SHARE_MODE -DTORRENT_DISABLE_LOGGING -DTORRENT_USE_OPENSSL -DTORRENT_USE_LIBCRYPTO -DBOOST_ASIO_NO_DEPRECATED -DBOOST_ASIO_DISABLE_RECVMMSG_SENDMMSG -DBOOST_ASIO_ENABLE_CANCELIO -DBOOST_ASIO_HAS_STD_CHRONO -DOPENSSL_NO_ENGINE -I$W/src-lt/include -I$W/src-lt/deps/try_signal -I$W/src-boost -I$W/src-ssl/include -I$OUT/ssl/include"
echo "$FLAGS" > $OUT/flags
cd $W/src-lt; L=$(sed -n '/^set(sources/,/^)/p' CMakeLists.txt | grep -oE '[a-z0-9_]+\.cpp' | sed 's#^#src/#'; echo deps/try_signal/try_signal.cpp deps/try_signal/signal_error_code.cpp; ls src/pe_crypto.cpp src/ed25519/*.cpp src/kademlia/*.cpp)
echo $L | tr ' ' '\n' | grep cpp | sort -u > $OUT/list
CXX=$(xcrun --sdk $SDK -f clang++)
export CXX FLAGS OUT; rm -f $OUT/errors.txt; nice xargs -P $J -n 1 "$W/cc.sh" < $OUT/list || { grep -m12 "error:" $OUT/errors.txt; exit 1; }
libtool -static -o $OUT/libtorrent-all.a $OUT/obj/*.o $OUT/ssl/libssl.a $OUT/ssl/libcrypto.a 2>/dev/null; ls -la $OUT/libtorrent-all.a; echo "done $(date +%T)"
