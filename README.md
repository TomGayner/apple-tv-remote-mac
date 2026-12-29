# TellyDesk

See and control your Apple TV from your Mac. TellyDesk works like the Apple TV remote on an iPhone, can show the Apple TV's screen in a window, and controls several Apple TVs at once from the menu bar. It talks straight to the Apple TV over your home network, with no account.

## Install

1. Download **TellyDesk.dmg** from the [Releases page](https://github.com/TomGayner/tellydesk/releases/latest).
2. Open it and drag **TellyDesk** onto **Applications**.
3. Open the app from Applications. macOS blocks it the first time, because it isn't registered with Apple. Click **Done**.
4. Go to **System Settings › Privacy & Security**, scroll down and click **Open Anyway**. You only do this once.

Then pair it with your Apple TV, as described below. You need macOS 14 or later, on an Apple silicon or Intel Mac.

To update, quit the app and repeat these steps with the new version.

## Build it yourself

This takes a few commands in Terminal, and avoids the warning in step 3 above.

You need:

- macOS 14 or later
- an Apple TV on the same network as the Mac

**1. Install Apple's Command Line Tools.** Skip this if you have them. Full Xcode isn't needed.

```bash
xcode-select --install
```

**2. Download the code.**

```bash
git clone https://github.com/TomGayner/tellydesk.git
```

```bash
cd tellydesk
```

**3. Build the app.**

```bash
./scripts/build-app.sh
```

**4. Copy it to Applications and open it.**

```bash
ditto "build/TellyDesk.app" "/Applications/TellyDesk.app"
```

```bash
open "/Applications/TellyDesk.app"
```

Then pair it with your Apple TV, as described below.

### Make an installer to share

This builds `build/TellyDesk.dmg`, which works on Apple silicon and Intel Macs. People open it and drag the app into Applications.

```bash
./scripts/make-dmg.sh
```

The app isn't registered with Apple, so macOS blocks a downloaded copy the first time. `How to install.txt` in the disk image explains how to allow it.

### Update

Quit the app, then run this in the `tellydesk` folder and repeat steps 3 and 4:

```bash
git pull
```

You don't need to pair again, but macOS may ask about the Keychain. Enter your Mac password and choose **Always Allow**.

### Uninstall

Choose **Forget This Apple TV** in the app's ⋯ menu, quit the app, then move it from Applications to the Bin.

## Pairing

1. Turn the Apple TV on. It must be on the same network as the Mac.
2. Open the app. When macOS asks about finding devices on your local network, click **Allow**.
3. Choose your Apple TV. A four-digit PIN appears on the TV.
4. Type it into the app.

After that the app connects by itself. If you type a wrong PIN, the TV shows a new one and you can try again.

The pairing is stored in your login Keychain as "Apple TV Remote pairing". **Forget This Apple TV** (in the ⋯ menu) deletes it from the Mac. To remove the Mac from the Apple TV as well, use the TV's own Settings, under Remotes and Devices.

## Keyboard shortcuts

Click the remote window first, so it receives your keys.

| Key | On the TV |
| --- | --- |
| ↑ ↓ ← → | Move |
| Return | Select |
| Esc | Back |
| Space | Play/Pause |
| H or Delete | TV/Home |
| + (or =) | Volume up |
| − | Volume down |
| M | Mute or unmute |

Hold a key to hold that button, for example an arrow to keep moving. ⌘↑ and ⌘↓ also change the volume, ⌘F searches the Apple TV's apps, ⌘D shows its screen, ⌘W hides the remote, ⌘0 brings it back, and ⌘Q quits the app.

## Mouse and trackpad

| On the Mac | On the TV |
| --- | --- |
| Drag on the touch area, or scroll over it with two fingers | Swipe |
| Click the middle of the touch area | Select |
| Click an edge of the touch area | Move that way |
| Hold the mouse button on the touch area or a button | Hold |

The menu bar icon has the main buttons too, under **Control**.

## Typing

When a text field is selected on the TV, a box appears in the app. What you type replaces the text on the TV. Return or Esc takes the keyboard back to controlling the TV.

## Opening apps

Click **Apps** at the top of a remote. Press ⌘F to search, and Return to open the first match. The apps are also in the **Remote** menu, under **Open App**.

The Apple TV doesn't send pictures of its apps, so TellyDesk gets them from Apple's App Store. That tells Apple which apps it's looking up. The pictures are kept on your Mac, so each is only fetched once.

## Using several Apple TVs

Each Apple TV has its own remote, and they all stay connected at the same time. Click the menu bar icon to see them, with the connected ones in green, and choose one to open its remote. You can also switch from the ⋯ menu. The first time you open one, you pair with it.

- Closing a remote only hides it. **Disconnect**, in the ⋯ menu, stops using that Apple TV until you open it again.
- Keys go to the Apple TV whose window you clicked last.
- Each remote remembers its place on the screen.

## Options

The **Options** menu, also under the menu bar icon, has **Keep Remotes on Top**, **Open at Login**, **Show in Dock** and **Show in Menu Bar**.

## Seeing the Apple TV's screen

Click the screen button at the top left of the remote, or press ⌘D. The keyboard shortcuts work in the screen window too.

- macOS asks for **camera** permission, because it treats the Apple TV's screen as a camera. The app only shows the picture and never records it.
- The first time, a code may appear on the TV. Type it into the Mac.
- There's no sound, and protected video, such as Netflix, shows as black.
- With nothing plugged into its HDMI port, the Apple TV may send no picture. An HDMI dummy plug may fix that.

## Known limitations

- **Unofficial.** Apple doesn't document this protocol, so a tvOS update could break the app.
- **Volume** depends on your setup. The buttons send the same commands as Apple's remote, but the Apple TV must be able to control your TV or speaker. Many computer monitors don't allow it.
- **TV/Home** opens the Apple TV app or the Home Screen, depending on the Home Button setting on the Apple TV (Settings, under Remotes and Devices). If it opens the Apple TV app, press it again for the Home Screen.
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

- `Sources/CompanionCore`: the protocol, encryption, discovery, Keychain and connection logic. `AppleTVHub` has one `RemoteController` for each Apple TV
- `Sources/TellyDesk`: the windows, keyboard and menu bar
- `Sources/FakeAppleTVKit`, `Sources/fake-apple-tv`: the pretend Apple TV, not included in the app
- `Support`, `scripts`: app settings, icon and build script

## Licence

[MIT](LICENSE). This is an unofficial app. It isn't made or approved by Apple. Apple TV is a trademark of Apple Inc.

## Credits

The Companion Link protocol was worked out by the [pyatv](https://github.com/postlund/pyatv) project (MIT licence, © Pierre Ståhl). This is a separate Swift implementation based on its documentation and source. The look of the remote, with its app tiles and menu bar list, is adapted from [Itsytv](https://github.com/nickustinov/itsytv-macos) (MIT licence, © Nick Ustinov). The SRP test vectors come from Apple's [HomeKitADK](https://github.com/apple/HomeKitADK) (Apache License 2.0). See `THIRD-PARTY-NOTICES.md`.
