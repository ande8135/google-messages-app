# Relay

A native macOS messaging app for your Android phone's texts, built on
[Google Messages for Web](https://messages.google.com/web). It looks and works like
Apple Messages: a sidebar of conversations, iMessage-style bubbles, native
notifications with inline reply, a Dock badge, and a menu bar item. It runs as its
own app, not as a browser tab.

## Why native Swift (and not Electron)

| | Relay (SwiftUI + WKWebView) | Typical Electron wrapper |
|---|---|---|
| Engine | System WebKit, shared with Safari | Bundled Chromium (~150 MB+) |
| Binary | Compiled for Apple Silicon (arm64) | JS + Chromium |
| Idle memory | Roughly 80–150 MB | Roughly 300–600 MB |
| UI | Native AppKit/SwiftUI controls and materials | HTML pretending to be native |
| Notifications | `UserNotifications` with inline reply | HTML5 notifications |

## How it works

```
┌──────────────────────── Relay.app ────────────────────────┐
│ SwiftUI UI (sidebar, bubbles, composer, notifications)    │
│        ▲ JSON snapshots              │ async commands      │
│        │ (webkit.messageHandlers)    ▼ (callAsyncJavaScript)│
│  bridge.js ── injected into ──► hidden WKWebView           │
│                                 messages.google.com/web    │
└────────────────────────────────────────────────────────────┘
```

* **`Resources/bridge.js`** watches the Google Messages page with a debounced
  `MutationObserver`. It posts compact JSON to Swift only when something changed:
  the connection phase, the conversation list, and the open thread. It also exposes
  commands: `openConversation`, `sendMessage`, `attachFiles`, `startConversation`,
  `fetchImage` and `loadOlder`.
* **`MessagesBridge.swift`** owns the long-lived `WKWebView`. It uses a persistent
  website data store, so you pair once. Its scheduling policy keeps the page running
  while the window is hidden or closed, and its user agent is Safari-compatible.
* **`MessagesStore.swift`** is the `@Observable` app state. It also detects new
  incoming messages (a conversation's snippet changes or it becomes unread, and the
  message isn't from you) and decides when to notify.
* **Views** are SwiftUI: `NavigationSplitView`, a sidebar list, a lazy message list
  with grouped bubbles and tails, and a growing composer.

## Features

- Conversation list with photos or initials, unread dots, snippets, times, search (⌘F)
  and an unread-only filter
- Liquid Glass composer, header and floating controls on macOS 26 Tahoe (built with
  Xcode 26 or later); translucent materials on macOS 14 and 15
- Message thread with grouped bubbles, date separators, Delivered/Read status, a
  typing indicator, inline photos, clickable links, large
  emoji-only messages, and earlier messages loaded as you scroll up
- Click a photo to view it larger in Relay. Pinch, double-click or ⌘+/⌘− to zoom,
  ← → for the conversation's other photos, Esc to close. From there you can open it
  in Preview, copy it or save it. Right-click a photo for the same options
- Group chats show who sent each message
- Reactions show as small emoji badges on the message's corner, with counts. Hover or
  click a badge to see who reacted
- Send with Return. Attach with **+**, ⇧⌘A, or by dragging files onto the conversation
- New conversation (⌘N) by contact name or phone number
- Native notifications grouped per conversation, with **Reply** and **Mark as Read**
  actions. They aren't shown for the conversation you're looking at, and they're
  cleared when you open that conversation
- Dock badge with the unread count, and a menu bar item listing unread conversations
- Keeps running when the window is closed (like Messages), so alerts still arrive
- Settings: notifications, previews, sound, open at login, menu bar item, unpair
- **View ▸ Show Google Messages Web** (⌥⌘G) shows Google's own interface for
  anything Relay doesn't cover natively (reactions, message details, RCS settings)

## Build & install (on your Mac)

Requirements: macOS 14 Sonoma or later and Xcode 15.3+ (or its Command Line Tools,
which include Swift 5.10+).

```zsh
git clone https://github.com/ande8135/google-messages-app.git
cd google-messages-app
./scripts/build-app.sh --install
```

This compiles a release arm64 build and assembles `dist/Relay.app` with its icon.
It signs the app ad hoc, copies it to `/Applications`, and launches it. Use
`--universal` for an Intel + Apple Silicon build.

On first launch:

1. Allow notifications when macOS asks.
2. Pair with your phone. The Google Messages pairing page appears inside Relay. On
   your Android phone, open **Google Messages ▸ profile picture ▸ Device pairing ▸
   QR code scanner** and scan the code. Google account pairing also works if your
   phone uses it.
3. Relay switches to its native interface once your conversations load. The session
   is saved, so you won't need to pair again.

### Releases

Publishing a GitHub release with a tag such as `v1.0.0` runs
[`release.yml`](.github/workflows/release.yml), which tests, builds a universal
`Relay-1.0.0.dmg` and attaches it to the release. To build one locally, run
`RELAY_VERSION=1.0.0 ./scripts/build-app.sh --universal --dmg`.

The app is signed ad hoc and not notarized, so macOS blocks the first launch of a
downloaded copy. Open it once, then go to **System Settings ▸ Privacy & Security**
and click **Open Anyway**.

To develop in Xcode, run `open Package.swift`. Notifications need the bundled app
(`build-app.sh`), because `swift run` has no bundle identifier.

## Local copy of messages

To show conversations instantly, Relay keeps a copy of the conversation list and
your 40 most recent threads in `~/Library/Application Support/Relay/cache.json`,
readable only by your user account. Turn it off in **Settings ▸ Keep a local copy
of recent messages**, which also deletes it. Unpairing deletes it too.

## Logs & troubleshooting

- **Log file:** `~/Library/Logs/Relay/relay.log`. Open it with **Help ▸ Show Log
  File**. It rotates at 2 MB to `relay.1.log`. It records page loads, every bridge
  command, and failures with the real JavaScript error plus which selectors matched.
  It never records message text.
- **Unified log:** in Console.app, filter on subsystem `app.relay.messages`, or run
  `log stream --predicate 'subsystem == "app.relay.messages"' --level debug`.
- **Help ▸ Copy Diagnostics** copies a JSON report to the clipboard: the page URL,
  connection phase, match counts for every selector, and an outline of the message
  box's markup (tags only, no text). That's usually enough to fix a broken selector.

## When Google changes their markup

Google Messages has no public API, so Relay reads the page's markup. If a part of
the UI stops updating:

1. Open the page inspector: in Safari, **Develop ▸ (your Mac) ▸ Relay**. Enable the
   Develop menu in Safari's settings if needed.
2. Update the matching entry in the `SEL` table at the top of `Resources/bridge.js`.
   Every entry lists fallbacks.
3. Run `npm test` to check the bridge against the mock page in
   `tests/fixtures/google-messages.html`.
4. Run `./scripts/build-app.sh --install` again.

You can always use ⌥⌘G to work in Google's own interface in the meantime.

## Working with the rest of macOS

- **Dock menu:** right-click Relay's Dock icon for New Message and your unread conversations.
- **`sms:` links:** Relay can open `sms:` and `smsto:` links (a number only; any text becomes a
  draft and is never sent for you). macOS keeps Messages as the default, so to use Relay,
  set it yourself with [duti](https://github.com/moretension/duti) (`brew install duti`).
  Relay's bundle ID is `app.relay.messages`:

  ```zsh
  duti -s app.relay.messages sms
  duti -s app.relay.messages smsto
  ```

  To check it, or to find the bundle ID of any app:
  `osascript -e 'id of app "Relay"'` (or
  `defaults read /Applications/Relay.app/Contents/Info CFBundleIdentifier`).
  To go back to Messages: `duti -s com.apple.MobileSMS sms`.
- **Services menu:** select text anywhere (or files in Finder) ▸ Services ▸ **Send with Relay**, then
  choose who it's for. If it doesn't appear right after installing, log out and in again,
  or run `/System/Library/CoreServices/pbs -update`.
- **Where you left off:** Relay reopens the conversation you had open and keeps unsent drafts
  (stored in the local copy, so turning that off in Settings turns this off too).

## Safety checks on actions

Relay drives Google's page for you, so every action that sends, deletes or reacts checks it has the right target first, and does nothing if it can't tell:

- **One action at a time.** Opening, sending, attaching, reacting and deleting run in order, never interleaved, so switching conversations can't land between typing a message and pressing Send.
- **Sending.** Google must be showing the conversation you're sending to (its address and its header). Google's message box is set to exactly your message. Leftover text is replaced, never sent along. The number of attachments in Google's box must match what Relay added. Before any real click or Return key, Relay checks the conversation and the text again. If anything changed, nothing is pressed. A reply from a notification is never sent while files are waiting in that conversation.
- **New conversations.** Relay only picks a contact that matches exactly: the same phone number, or exactly that name. It refuses a partial name, or two contacts with the same name. It never presses Return to take Google's first guess.
- **Deleting.** Relay first closes any menu or dialog that's already open, or stops if it can't. It uses only the menu its own ⋮ press opened (the one named by `aria-controls`). It confirms only the dialog that appears after that.
- **Reactions.** Only the menu that belongs to the chosen message is used.
- **Removing an attachment.** Relay never removes one by position. It empties Google's box and attaches the rest again.
- **"Sent" means a new message of yours at the end of the conversation.** Older messages loading at the top never count, and a delete counts only if the conversation stays out of Google's list.
- **The text must match exactly** (capitals, punctuation, line breaks) before Send is pressed.
- **Notification replies and Mark as Read** return Google's page to the conversation you're viewing afterwards, and are skipped if files are waiting in another conversation.
- **Real clicks** land only on a visible element that is on top at that point, never on a hidden or zero-size one.

## Tests

```zsh
npm install && npx playwright install chromium   # once
npm test    # the page bridge, against a mock Google Messages page
swift test  # Swift logic: navigation rules, alert rules, models, attachment chunking
```

## Limitations

- Your phone must be online. That's how Google Messages for Web works.
- Reactions, replies to a specific message, and message details aren't native yet.
  Use ⌥⌘G for those.
- Relay reads Google's web UI, so a Google redesign can break parts of it until the
  selectors are updated (see above).
- A conversation open in Relay is open in Google Messages Web too, so its messages
  are marked as read there.

## Project layout

```
Package.swift                 SwiftPM manifest (macOS 14+)
Sources/Relay/
  App/RelayApp.swift          App entry: window, settings, menu bar extra, menu commands
  Bridge/                     WKWebView owner and decoded models
  Store/MessagesStore.swift   Observable state, notification logic, actions
  Services/                   UserNotifications (inline reply)
  Views/                      SwiftUI interface
  Support/                    Preferences and resource loading
Resources/                    bridge.js, theme.css, Info.plist, AppIcon.png
scripts/build-app.sh          Build, bundle, sign, install
tests/                        Bridge tests (Playwright + mock Google Messages page)
```
