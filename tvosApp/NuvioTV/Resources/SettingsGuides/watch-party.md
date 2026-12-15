# Watch Party

Where: Watch Party in the sidebar (Settings › Appearance › Sidebar › [Watch Party](setting:nav_watch_party)), the Watch Party button on a details page, and the Watch Party panel in the player. Watch a movie or an episode together with friends on other devices, in sync: one person hosts a private room, the others join with its code.

You need to be signed in to a Nuvio account ("Sign in to create or join a Watch Party") and to have chosen a profile. Everyone plays their own stream: Nuvio keeps the rooms' playback in step, it doesn't send video.

## Create a room (host)
1. Watch Party › **Create a room** › **Choose a title** (a movie or an episode). Or open the title and choose Watch Party on its page ("Create room for this title").
2. The room gets a six-character **Room Code** and a QR code ("Scan with a compatible Nuvio app"). Share it: **Invite a friend**.
3. Choose your source. "Rooms start paused. Press Play when your source is ready."

## Join a room (guest)
1. Watch Party › **Join a room**, enter the six-character code.
2. **Preview room** shows the host and the exact movie or episode before you join ("Check the host and exact movie or episode before joining"). **Join this room**, then confirm the movie or episode.
3. Pick a stream:
   - **Choose my source**: any stream you have for this title (your own add-ons, debrid…). Each guest picks their own.
   - **Use host's source · BETA**: plays the stream the host shares, when the host shares one. **Refresh host's shared source · BETA** asks the host to share it again.
4. Playback follows the room. **Catch up with room** jumps to the room's position if you fell behind.

**Recent rooms** lists rooms you joined or created, with their saved details.

## In the player
The Watch Party panel shows:
- **Members**, each with what they're doing (Browsing, Choosing a source, Loading, Buffering, Watching, Behind). The host can remove a member.
- **Playback & controls**: **Host-only playback** (only the host controls play, pause and seeking) or **Shared room control** (anyone can).
- **Share my stream · BETA** (host): shares your playback link with the guests so they don't need their own source. It sends the URL and its HTTP headers, which may contain your debrid token or other private access; guests can copy and reuse it, stopping sharing can't take back a link they already received, and your provider may not allow several devices on one link. Only share with people you trust. Some streams can't be shared ("Use a compatible HTTP source or let guests choose their own").
- **Chat message toasts**: message bubbles during playback, or muted.
- **Catch up with room**, **Leave room**, **End room for everyone** (host).

## Problems
- **"Sign in again to use Watch Party"** / "Sign in to create or join a Watch Party": sign in to your Nuvio account (Settings › Account & Profiles).
- **"Room not found. Check the invitation code."**: the code is wrong or the room ended.
- **"This room is full."**, **"This room has ended."**, **"You were removed from this room."**: ask the host for a new room.
- **"Too many requests. Wait before trying again."**: wait a minute.
- **"Room content changed since preview"** / "The room changed to …": the host picked another title; confirm the current one before choosing a source.
- **Out of sync**: **Catch up with room**. With Host-only playback only the host's play and pause count.
- **A guest can't play the host's stream**: the host's link may be tied to the host's account or address; the guest should use **Choose my source**.
- **"Watch Party is unavailable on this server."**: the account server doesn't offer Watch Party right now.
