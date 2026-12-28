# LibTorrentEngine

The P2P engine: [libtorrent](https://github.com/arvidn/libtorrent) 2.1.3 with a small Objective-C front, `TorrentEngine`, as a static library for the Apple TV and its simulator.

| Part | Version | License |
|---|---|---|
| libtorrent | 2.1.3 | BSD-3-Clause (`licenses/libtorrent.txt`, with `ed25519.txt` and `try_signal.txt`) |
| Boost, headers only | 1.93.0 | BSL-1.0 (`licenses/boost.txt`) |
| OpenSSL, static | 3.5.10 | Apache-2.0 (`licenses/openssl.txt`) |
| `wrapper/TorrentEngine.mm` and `../TorrentEngine.h` | | written for Nuvio, GPL-3.0 like the app |

## Building it

Needs Xcode with the tvOS platform, nothing else. A few minutes on Apple silicon.

```sh
./fetch.sh              # the three archives (110 MB) from their GitHub releases, checked by SHA-256
./build.sh tv 8         # Apple TV
./build.sh sim 8        # simulator on Apple silicon
./build.sh intel 8      # simulator on Intel Macs
./pack.sh               # the front, and ../LibTorrentEngine.xcframework
```

After a change in `wrapper/TorrentEngine.mm` alone, `./pack.sh` is enough.

For a newer version of a library change its address and checksum in `fetch.sh`, delete `out/` and build again.

## Choices worth knowing

- **No waiting.** `hasPiece`, `stats` and the rest are answered from memory, kept up to date by libtorrent's alerts. Only `stop` waits.
- **Outgoing uTP is off.** libtorrent tries uTP first, and a peer that only knows TCP cost three seconds at the start. Peers may still come over uTP.
- **`request_queue_time` is 1 second**, not 3: what a peer was already asked for comes before a skip in the film counts.
- **`initial_picker_threshold` is 0**: otherwise the first pieces are picked at random, whatever their priority.
- **Certificates of https trackers aren't checked**, as OpenSSL finds no list of authorities on tvOS. Nothing secret goes there.
- **`BOOST_ASIO_DISABLE_RECVMMSG_SENDMMSG`** is needed because `syscall` isn't available on tvOS.
