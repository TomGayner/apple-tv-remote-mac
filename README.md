# TellyDesk for Mac

A small Mac app that works like the Apple TV remote on iPhone. It talks straight to the Apple TV over your home network. No account, no cloud, no third-party code.

## Build and run

You need macOS 14 or later and Apple's Command Line Tools (`xcode-select --install`). Full Xcode isn't needed.

```bash
./scripts/build-app.sh
```

```bash
open "build/TellyDesk.app"
```

You can drag the finished app into Applications.

## Pairing

1. Turn the Apple TV on. It must be on the same network as the Mac.
2. Open the app. When macOS asks about finding devices on your local network, click **Allow**.
3. Choose your Apple TV. A four-digit PIN appears on the TV.
4. Type it into the app.

After that the app connects by itself. If you type a wrong PIN, the TV shows a new one and you can try again.

The pairing is stored in your login Keychain as "Apple TV Remote pairing". **Forget This Apple TV** (in the ⋯ menu) deletes it from the Mac. To remove the Mac from the Apple TV as well, use the TV's own Settings, under Remotes and Devices.

## Controls

| On the Mac | On the TV |
| --- | --- |
| Drag on the touch area, or scroll over it with two fingers | Swipe |
| Click the middle / an edge of the touch area | Select / arrow |
| Hold the mouse button on the touch area or a button | Hold |
| Arrow keys, Return | Move, select |
| Esc | Back |
| Space | Play/Pause |
| H | TV/Home |
| + and −, M | Volume, mute |

When a text field is selected on the TV, a box appears in the app. What you type replaces the text on the TV. Return or Esc takes the keyboard back to controlling the TV.

The menu bar icon has the main buttons too. Turn it off under **Remote › Show in Menu Bar**.

## Known limitations

- **Unofficial.** Apple doesn't document this protocol, so a tvOS update could break the app.
- **Volume** depends on your setup. The buttons send the same commands as Apple's remote, but the Apple TV must be able to control your TV or speaker.
- **Mute** isn't a button in the protocol. The app sets the volume to zero and restores it, so it only works when the Apple TV can set an exact volume. Otherwise the button is greyed out.
- **Text** is visible in the app as you type, even for password fields.
- **Renaming** the Apple TV means pairing again, because the app remembers it by name.
- **After rebuilding**, macOS treats the app as new. It may ask again about the Keychain (choose **Always Allow**) and the local network. This is because the app is signed for this Mac only, without an Apple developer account.
- No Siri, private listening or Now Playing details.

## Tests

```bash
swift test
```

The tests cover the message formats, encryption and the whole conversation over a real local connection with a pretend Apple TV. The PIN cryptography is checked against the HomeKit specification's published vectors, and number encoding against macOS's own.

To try the app without a TV, run the pretend one, which only this Mac can see:

```bash
swift run fake-apple-tv
```

## How it's organised

- `Sources/CompanionCore`: the protocol, encryption, discovery, Keychain and connection logic
- `Sources/TellyDesk`: the window, keyboard and menu bar
- `Sources/FakeAppleTVKit`, `Sources/fake-apple-tv`: the pretend Apple TV, not included in the app
- `Support`, `scripts`: app settings, icon and build script

## Credits

The Companion Link protocol was worked out by the [pyatv](https://github.com/postlund/pyatv) project (MIT licence, © Pierre Ståhl). This is a separate Swift implementation based on its documentation and source. The SRP test vectors come from Apple's [HomeKitADK](https://github.com/apple/HomeKitADK) (Apache License 2.0). See `THIRD-PARTY-NOTICES.md`.
