# Volumizer

**Watch a film in the evening without reaching for the volume.**

Volumizer is a macOS menu bar app that processes your Mac's sound while you watch Netflix, Prime Video, YouTube or a local player. It does three things:

1. **Quieter action:** gunshots, explosions and fights are turned down within milliseconds. Apple's on-device SoundAnalysis recognizes action scenes and lowers them further.
2. **Louder dialogue:** the voice range is raised only while someone is speaking, so music and effects don't get louder with it.
3. **Muted ads:** the sound goes off during ads and comes back afterwards.

> **Status:** an early personal project. The app's interface and the code comments are in German. Ad detection on Netflix and Prime Video has not been confirmed on real ad breaks yet.

## Requirements

- macOS 14.2 or newer on Apple Silicon
- Xcode Command Line Tools (`xcode-select --install`)
- Google Chrome, for reliable ad muting

## Install

There is no download yet, so you build the app yourself:

```bash
git clone https://github.com/JCofman/volumizer.git
cd volumizer
./build-mac.sh && open build/Volumizer.app
```

The first build creates a self-signed certificate in its own keychain (`~/.config/volumizer-signing`). macOS ties permissions to the signature, so this keeps them valid when you rebuild.

Then:

1. Click the speaker icon in the menu bar and turn Volumizer on.
2. Allow **system audio recording** when macOS asks. If it doesn't ask, open System Settings → Privacy & Security → Screen & System Audio Recording and enable Volumizer there.
3. For ad muting, open `chrome://extensions`, turn on Developer mode, choose **Load unpacked**, select the `browser-extension` folder, and reload the tab with your film.

### Modes

| Mode | Dialogue boost | Action damping |
|---|---|---|
| Film | +4 dB | 50 % |
| Nacht (night) | +6 dB | 90 % |
| Nur Dialog (dialogue only) | +9 dB | 70 % |

## How ads are detected

- **Chrome extension:** reads the player's own ad markers on YouTube, Prime Video and Netflix. This is the reliable way.
- **Without the extension:** the app only mutes ads it has already learned from repeats, or that run in a block with known ads. An ad you hear for the first time stays audible.
- **False alarm?** Click „Ist keine Werbung – Ton an“ in the menu.

## Privacy

Volumizer has no account, no analytics and no server of its own.

- **Audio** is processed live on your Mac and not recorded. To recognize repeated ads, the app stores acoustic fingerprints (hashes, not audio) in `~/Library/Application Support/Volumizer/`.
- **A log** of mute decisions, without film titles, is kept in `~/Library/Logs/Volumizer/entscheidungen.log`.
- **The Chrome extension** sends the site, the tab title and the ad state only to the app on `127.0.0.1:47823`. Websites cannot use that address.
- **Now-playing information** from macOS is read as an extra hint for ads.
- **The picture check** (see below) looks at small screen images on your Mac. It needs the Screen Recording permission. Setting it up downloads packages from PyPI and models from Hugging Face.
- **The iPhone remote has no pairing yet.** While the app runs, any device on the same network could change its settings or the Mac's volume. Keep this in mind on shared Wi-Fi.

## Optional: ad check on the picture

An experiment that asks a small local model ([laya](https://github.com/NandhaKishorM/laya)) whether the picture looks like an ad. It only shows its answer and never mutes anything. It needs [uv](https://docs.astral.sh/uv/) and several GB of disk space:

```bash
cd tools/laya-sidecar
uv venv --python 3.12 .venv
uv pip install --python .venv/bin/python -r requirements.txt
```

Without it, the app works normally. Its log is `~/Library/Logs/Volumizer-laya.log`.

## Optional: iPhone remote

`VolumizerRemote/` is an iOS 17 app that switches Volumizer on and off, changes the mode and sets the Mac's volume. It needs Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen): run `xcodegen`, open `Volumizer.xcodeproj`, choose your team under Signing & Capabilities and run the `VolumizerRemote` scheme.

## How it works

```
app or system sound → Process Tap (original is muted)
  → dialogue EQ → leveling and ad guard → compressor → limiter → speakers
```

| File | Purpose |
|---|---|
| `Volumizer/AudioEngine.swift` | Taps the sound and plays the processed version |
| `Volumizer/DSP.swift` | All sound processing |
| `Volumizer/SceneAnalyzer.swift` | Recognizes speech, music and action |
| `Volumizer/AdDetector.swift` | Combines the audio hints for ads |
| `Volumizer/BrowserAdServer.swift` | Receives the extension's ad signal |
| `browser-extension/` | Chrome extension |

## Troubleshooting

- **No sound after turning it on:** the audio permission is usually missing. Turning Volumizer off brings the original sound back at once.
- **Error „Process Tap erstellen“:** remove Volumizer from the audio recording list in System Settings, add it again and restart the app.
- **One app isn't processed:** choose „Gesamter Mac-Ton“ (all Mac sound) as the source.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Third-party components are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
