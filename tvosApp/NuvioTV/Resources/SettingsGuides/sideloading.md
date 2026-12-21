# Sideloading on Apple TV

Install Nuvio on Windows, Linux or macOS with **Top Shelf** working on the Apple TV Home Screen.

## Home Screen extensions when sideloading
Nuvio's Top Shelf is an extension (`TopShelf.appex`) inside the app that reads Continue Watching, Today and Library rows through a shared **App Group**. Each release build (`NuvioTV-*-unsigned-release.ipa`) includes that extension and declares the App Group so your signing tool can enable it on both the app and the extension.

Top Shelf only works after sideloading when **both** hold:
- **The Top Shelf extension is kept**: never turn on an option that strips app extensions (`PlugIns`).
- **Both targets share an App Group**: the sideloader signs both `NuvioTV` and `TopShelf.appex` with provisioning profiles that allow the same App Group.

![Settings › Advanced › Diagnostics › Top Shelf](images/advanced-diagnostics-top-shelf.jpg)

You can check the result anytime in Settings › Advanced › Diagnostics › [Top Shelf](setting:tvos_settings_topshelf_status). It reads **OK** when both the extension and its shared App Group are signed properly, or **Unavailable** with **What's Missing** explaining what the installer left out.

## Recommended for Windows, Linux and macOS: atvloadly
**atvloadly** (`https://github.com/bitxeno/atvloadly`) works wirelessly with every Apple TV (including portless Apple TV 4K models) across Windows, Linux and macOS. It keeps `TopShelf.appex` by default, registers a shared App Group on both the app and the extension—even with a **free Apple ID**—refreshes before the 7-day expiry, and integrates with Nuvio's built-in updater.

- **Free Apple ID vs paid account**: a free Apple ID allows up to 3 active sideloaded apps and 10 App IDs per 7 days (Nuvio plus Top Shelf uses 2 App IDs) and refreshes every 7 days. Using a dedicated secondary Apple ID for sideloading is recommended. With a paid Apple Developer account, you can also import your own `.p12` certificate and tvOS `.mobileprovision` profile in `atvloadly` (**External certificate**).

### Windows
1. Download and run the Windows setup installer (`*setup.exe`) from `https://github.com/bitxeno/atvloadly/releases` (Windows 10/11 x64 or ARM64). Keep the PC on the same local network as the Apple TV and allow mDNS / `atvloadly` in Windows Firewall if prompted.
2. Open `atvloadly`, go to **Accounts** and sign in with your Apple ID (complete the 2FA prompt) or import your `.p12` and tvOS `.mobileprovision`.
3. On the Apple TV, open **Settings › Remotes and Devices › Remote App and Devices** and leave that screen open. In `atvloadly`, select your Apple TV and enter the PIN shown on TV.
4. Download the latest `NuvioTV-*-unsigned-release.ipa` from `https://github.com/bobsupra/NuvioTVOS/releases` (or add the GitHub repo / AltStore source `https://raw.githubusercontent.com/bobsupra/NuvioTVOS/main/apps.json` in `atvloadly`). Leave **Remove extensions** **off** and click **Install**.

### Linux
1. Install and start `avahi-daemon` on the Linux host so mDNS discovers your Apple TV (on OpenWrt, install `avahi-dbus-daemon` and start `/etc/init.d/avahi-daemon`):
```bash
sudo apt-get -y install avahi-daemon
sudo systemctl restart avahi-daemon
```
2. Start `atvloadly` in Docker with the host's D-Bus and Avahi sockets mounted (this container includes the signing engine and Apple TV pairing libraries):
```bash
docker run --security-opt seccomp:unconfined -d --name=atvloadly --restart=always \
  -p 5533:80 -v /etc/atvloadly:/data \
  -v /var/run/dbus:/var/run/dbus \
  -v /var/run/avahi-daemon:/var/run/avahi-daemon \
  bitxeno/atvloadly:latest
```
3. Open `http://localhost:5533` (or your Linux host's IP on port `5533`) in a browser, add your Apple ID or `.p12` + tvOS profile under **Accounts**, and pair your Apple TV while it is on **Settings › Remotes and Devices › Remote App and Devices**.
4. Upload `NuvioTV-*-unsigned-release.ipa` from `https://github.com/bobsupra/NuvioTVOS/releases` (or track the GitHub repo / `apps.json` source in `atvloadly`), make sure **Remove extensions** stays **off**, and click **Install**.

### macOS

#### Option A — atvloadly (no Xcode needed)
1. Install with Homebrew (`brew install --cask bitxeno/tap/atvloadly`) or download the `.dmg` from `https://github.com/bitxeno/atvloadly/releases` (macOS 15+).
2. Add your Apple ID (or `.p12` + tvOS profile) under **Accounts**, pair your Apple TV via **Settings › Remotes and Devices › Remote App and Devices**, leave **Remove extensions** **off**, and install `NuvioTV-*-unsigned-release.ipa`.

#### Option B — Xcode (build from source)
1. Clone the repository with submodules (`git clone --recurse-submodules https://github.com/bobsupra/NuvioTVOS.git`), run `mise install`, then run `(cd tvosApp && tuist generate)`.
2. Copy `tvosApp/Configurations/Signing.local.example.xcconfig` to `tvosApp/Configurations/Signing.local.xcconfig` and set `DEVELOPMENT_TEAM` to your Team ID (free Personal Team or paid Apple Developer).
3. If you use a free Personal Team (or if the default identifiers are already claimed), set a unique Bundle ID prefix and matching App Group on **both** the `NuvioTV` and `TopShelf` targets in Xcode **Signing & Capabilities**. Pair your Apple TV in **Window › Devices and Simulators** and run from Xcode.

## Enable Home Screen cards and Sideload Updates
1. On the Apple TV Home Screen, hold **Select** on the **Nuvio** icon and move it into the **top row** of the Dock.

![Settings › Layout › Top Shelf › Home Screen Cards](images/layout-discovery-top-shelf-home-screen-cards.jpg)

2. Open Settings › Layout & Discovery › Top Shelf, turn on [Home Screen Cards](setting:tvos_settings_topshelf_enabled), and visit Nuvio's Home screen once so it writes the shelf rows.
3. Open Settings › Advanced › Diagnostics › [Top Shelf](setting:tvos_settings_topshelf_status) and verify it says **OK**.

![Settings › About › Sideload Updates › atvloadly › Use atvloadly](images/about-sideload-updates-atvloadly-use-atvloadly.jpg)

4. To install future Nuvio updates directly from the TV using `atvloadly`, open Settings › About › Sideload Updates, turn on [Use atvloadly](setting:atvloadly_use), set [Server](setting:atvloadly_server) to your `atvloadly` address (for example `http://192.168.1.10:5533`), pick your [Apple TV](setting:atvloadly_device) if `atvloadly` manages more than one, and check [Status](setting:atvloadly_status). You can also enable [Install Updates Automatically](setting:atvloadly_auto_install), [Check for Updates](setting:release_update_check_toggle), and run [Check Now](setting:release_update_check_now). [Open atvloadly](setting:atvloadly_open_web) opens the `atvloadly` page on the TV itself, with a bookmark to Nuvio's latest release on GitHub: see the add-on setup browser guide for installing an update from there.

## Other sideloading tools and sources
- **AltStore / SideStore / Feather source (`apps.json`)**: `https://raw.githubusercontent.com/bobsupra/NuvioTVOS/main/apps.json` is updated automatically for every release.
  - **atvloadly (Windows, Linux, macOS)**: add that `apps.json` URL as an AltStore source (or `bobsupra/NuvioTVOS` as a GitHub source) to install and update Nuvio with **Top Shelf working**.
  - **AltServer / AltStore** (`altstore://source?url=https://raw.githubusercontent.com/bobsupra/NuvioTVOS/main/apps.json`): AltStore itself runs on iOS; AltServer (macOS/Windows) can sideload an Apple TV `.ipa` via Option/Shift-click **Sideload .ipa…** after pairing in Xcode, without background Apple TV auto-refresh, and free accounts may lack shared App Group provisioning for Top Shelf.
  - **SideStore** (`sidestore://source?url=https://raw.githubusercontent.com/bobsupra/NuvioTVOS/main/apps.json`) **and Feather**: standard SideStore and Feather target iOS/iPadOS rather than tvOS directly (unless using a community tvOS port).
- **BeamIPA (macOS / Windows)**: [Install with BeamIPA (macOS & Windows)](https://beamipa.app/install?repo=bobsupra/NuvioTVOS) (`https://beamipa.app/install?repo=bobsupra/NuvioTVOS`). Supports wireless Apple TV 4K pairing, but defaults to stripping `PlugIns/` extensions to save App ID slots—which removes `TopShelf.appex` so Top Shelf shows **Unavailable** unless signed with extensions and a shared App Group kept (such as via its macOS Xcode mode with a matching App Group).
- **Sideloadly (macOS / Windows)**: on Windows, Sideloadly only detects Apple TVs with a USB port (portless Apple TV 4K models require macOS for Wi-Fi pairing). With a free Apple ID, Sideloadly cannot provision shared App Groups so Top Shelf stays **Unavailable**; Top Shelf in Sideloadly requires a paid Apple Developer profile granting the shared App Group on both `NuvioTV` and `TopShelf.appex` with app extensions kept (or **Normal Install** for an already-signed IPA).

## Problems
- **Top Shelf shows "Unavailable" in Diagnostics**: open Settings › Advanced › Diagnostics › [Top Shelf](setting:tvos_settings_topshelf_status) and read **What's Missing**. `extension missing` means the installer removed `TopShelf.appex` (turn off **Remove extensions** or switch to `atvloadly`). `app without App Group` or `extension without App Group` means the signing tool or profile didn't enable the shared App Group on both targets (`atvloadly` sets it up for both, even on a free Apple ID).
- **Top Shelf says "OK", but the Home Screen row is empty**: make sure Nuvio is in the **top row** of the Apple TV Dock, [Home Screen Cards](setting:tvos_settings_topshelf_enabled) is on, you have items in Continue Watching, Today or Library, and restart the Apple TV (**Settings › System › Restart**) if tvOS cached an empty shelf.
- **atvloadly cannot find the Apple TV**: keep the Apple TV open on **Settings › Remotes and Devices › Remote App and Devices**, disconnect any VPN, ensure the computer and Apple TV are on the same subnet (no guest Wi-Fi isolation), allow mDNS in Windows Firewall, or on Linux restart `avahi-daemon` and try `--privileged` instead of `--security-opt seccomp:unconfined` in Docker.
- **`plugins are busy` or install timeout when updating**: Top Shelf can hold a plugin lock while Nuvio is highlighted on the Apple TV Home Screen; open Settings or another app on the Apple TV and retry the update.
- **`Authentication SRP error 503` ("Possibly triggered Apple's risk control") in atvloadly**: open `atvloadly`'s **Settings**, delete the saved Apple account, and switch the Anisette server URL (leaving it blank uses the default `https://ani.sidestore.io`, which can get rate-limited). Try `https://ani.sidestore.app`, `https://ani.sidestore.zip`, `https://mac-ani.jkcoxson.com`, `https://ani.jkcoxson.com`, or `https://new.ani.sidestore.io` (full list: `https://servers.sidestore.io/servers.json`), save, then sign in again and retry. Creating another Apple ID alone may not clear this.
- **App ID or 3-app limit error on a free Apple ID**: Nuvio plus Top Shelf uses 2 of your 10 weekly App IDs, and Apple allows at most 3 active sideloaded apps at once. Remove an unused sideloaded app or wait for old App IDs to expire after 7 days.
