# Add-on setup browser

Nuvio has a small web browser for the pages a TV can't otherwise open: an add-on's configuration page (Torrentio, Comet, AIOStreams, NimeToDex…) and your atvloadly page. You move an arrow with the remote, click and type on the TV, and Nuvio catches the page's Install button: the add-on goes straight into Nuvio, with no phone or computer. Where: Settings › Integrations › Add-ons (Manage), and Settings › About › Sideload Updates.

## Change an installed add-on's settings

![Settings › Integrations › Add-ons › Configure](images/integrations-add-ons-add-ons-configure.jpg)

1. Settings › Integrations › Add-ons. An add-on whose manifest says it can be configured has a gear (**Configure**) beside its Rename and Remove buttons.
2. Click the gear. The add-on's configuration page opens; an add-on that keeps its choices in its link opens with them already filled in.
3. Change what you need and press the page's **Install** (or **Copy**, on a page that only copies the link). Nuvio updates that add-on in place: same spot in the list, same name, on or off as before. **Add-on settings saved** shows and the browser closes.
- A site that offers several add-ons on one page (NimeToDex lists torrents, Usenet, Anime Today and subtitles): if you press Install on a different one than you opened, Nuvio adds it as a new add-on and leaves the one you opened as it was.
- The start page of Install Add-on via Browser lists the same add-ons under **Configure an add-on**.

## Install a new add-on through the browser

![Settings › Integrations › Add-ons › Install Add-on via Browser](images/integrations-add-ons-add-ons-install-add-on-via-browser.jpg)

1. Settings › Integrations › Add-ons › [Install Add-on via Browser](setting:tvos_settings_addon_install_browser_title).
2. **Open Address…** comes up with **Type an Address…**, your bookmarks and your recent addresses. Cancel shows the start page instead.
3. Type the add-on's address, or just its name: `torrentio`, `comet`, `mediafusion` and `aiostreams` open their configuration pages, another name without a dot gets `.com`, and `https://` is added for you. A `…/manifest.json` link opens that add-on's `…/configure` page.
4. Fill the page in and press **Install**. Nuvio adds the add-on (**Add-on installed**) and closes the browser.
Nuvio recognizes the usual install links: `stremio://…`, `…/manifest.json` and Stremio Web install links. A page whose Install button only copies the link works too: Nuvio takes the add-on link the page copied (**The page copied text that is not an add-on link.** means it copied something else).

## The start page

![Install Add-on via Browser › Start Page › Configure an add-on](images/addon-setup-browser-start-page.jpg)

- **Bookmarks**: yours, plus **NuvioTV Latest Release** and **atvloadly** when atvloadly is set up.
- **Configure an add-on**: your installed add-ons that have a configuration page (the ones with a gear). Open one, change it and press Install: Nuvio updates it. **Other add-on…** types a new address.
- **Recent**: the addresses you opened last. **Clear Recent Addresses** in Open Address… empties the list.
The house button on the bar (Start Page) comes back here. Bookmarks and recent addresses stay on this Apple TV.

## Using the remote in the browser

![The remote's buttons on the left edge of the browser](images/addon-setup-browser-remote-strip.jpg)

The strip on the left edge shows the buttons all the time; it fades when the arrow is over it.
- **POINT**: slide a finger slowly on the touch surface and the arrow follows, like a mouse. The clickpad's ring (up, down, left, right) moves it in steps, faster while held. Pushing the arrow against the top or bottom edge scrolls the page.
- **CLICK**: press the touch surface (the clickpad's centre) to click what the arrow is on: a link, button, check box or field.
- **SCROLL**: a quick swipe up or down on the touch surface scrolls the page, and it glides on for a moment after you let go. A slow slide only moves the arrow. The bar on the right side shows where on the page you are.
- **MENU**: Play/Pause opens the browser's menu: Open Address…, Back, Forward, Reload, Start Page, Add Bookmark (Remove Bookmark) and Close.
- **BACK**: the remote's Back button closes the browser and returns to Nuvio. To go back one page, click ‹ on the bar.
The bar at the top: ‹ Back, › Forward, Reload, Start Page, the address field, ☆ Add Bookmark, Bookmarks and ⋯ More.

## Type, paste or dictate an address

![Install Add-on via Browser › Open Address… › Type an Address…](images/addon-setup-browser-open-address.jpg)

- Clicking a text field on a page opens the TV keyboard, and what you type goes into the field. An iPhone near the Apple TV offers to type for it, so you can paste a debrid key or a password from the phone.
- Dictation: hold the microphone button on the Siri Remote while the keyboard is open. In an address say "dot", "slash" and "colon" (in Czech "tečka", "lomítko", "dvojtečka"): "torrentio dot strem dot fun" becomes `torrentio.strem.fun`.
- A drop-down list on a page opens as a list to pick from.
- ☆ on the bar saves the open page as a bookmark (click it again to remove it); the Bookmarks button lists them.

## atvloadly in the browser

![Settings › About › Sideload Updates › Open atvloadly](images/about-sideload-updates-atvloadly-open-atvloadly.jpg)

With atvloadly set up for Nuvio's updates (Settings › About › Sideload Updates, see the sideloading guide), its web page opens right on the TV.
1. Settings › About › Sideload Updates › [Open atvloadly](setting:atvloadly_open_web). The browser opens your atvloadly [Server](setting:atvloadly_server) address.
2. Click the address field: Open Address… lists **NuvioTV Latest Release**, **atvloadly**, your bookmarks and recent pages, and **Type an Address…** for another one.
Here the browser is a plain web browser: it installs no add-ons, the keyboard asks for a web address, and Start Page goes back to atvloadly.

## Install a Nuvio update from GitHub with atvloadly
The TV can't download an .ipa file, but atvloadly can download it from a link, and the browser hands it that link.
1. In the atvloadly browser open the bookmark **NuvioTV Latest Release** (`github.com/bobsupra/NuvioTVOS/releases/latest`).
2. Under Assets click `NuvioTV-…-unsigned-release.ipa`. Nuvio doesn't download it: it keeps the link and shows **App link saved**; that message's own Open atvloadly button goes back to atvloadly.
3. On atvloadly's Install page pick the **IPA URL** (link) tab and click its address field: **Paste App Link** offers the saved link with its file name. Pick it, or **Type…** to enter another link.
4. Leave **Remove extensions** off (so Top Shelf keeps working) and press atvloadly's **Install**. atvloadly downloads, signs and installs the app; the running Nuvio is replaced, so it closes.

## Problems
- **No Install Add-on via Browser row and no gears**: this tvOS has no web engine for apps (**This tvOS has no web engine for apps.**), or the profile uses the primary profile's add-ons and can't change them. A gear shows only for an add-on whose manifest says it is configurable.
- **Install did nothing**: some pages show the link instead of installing; click its Copy button, or open the link itself (`…/manifest.json`). **That is not a web address.** means the typed address has no host.
- **A small link or check box is hard to hit**: slow the finger down near it, or move the arrow the last bit with the clickpad's ring.
- **The atvloadly page doesn't open on the TV**: the Server address must be the computer's address in your network (for example `http://192.168.1.10:5533`), not `127.0.0.1`, and atvloadly must accept connections from the network, not only from the computer itself.
- **An add-on lost its settings after Configure**: the page opened without your choices (the add-on doesn't keep them in its link). Fill them in again and press Install.
