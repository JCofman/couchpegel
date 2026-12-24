# Technical details

For building and testing changes, see [CONTRIBUTING.md](../CONTRIBUTING.md).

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
| `Volumizer/Shortcut.swift` | Keyboard shortcut for on/off and the sign it shows |
| `Volumizer/Brand.swift` | Colors, app icon and menu bar icons |

The icons are drawn in code. After changing them, run `./tools/make-icons.sh`. It rebuilds the app icon, the extension icons and the README logo.

## Names

The app used to be called Volumizer. The source folder, the bundle identifier, the signing certificate and the folders for logs and learned ads still use that name, so permissions, settings and learned ads are kept.

## Build it yourself

You need the Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/JCofman/couchpegel.git
cd couchpegel && ./build-mac.sh && open build/Couchpegel.app
```

An app you build yourself opens without the macOS warning.

## Making a release

1. Set the new version in `VERSION` and `project.yml`, and commit.
2. Run `packaging/make-release.sh`. It builds the last commit and puts the app, the Chrome extension and their checksums into `build/release/`.
3. Attach these files to a GitHub release with the tag `v<version>`.

Always build releases on the same Mac. The downloads are signed with its certificate, and macOS ties the user's permissions to it. Released apps use the identifier `io.github.jcofman.couchpegel`; local builds keep the old one.

`packaging/couchpegel.rb` is a Homebrew formula for a separate tap. It is tested but not published. It needs the checksum of the release's source archive in place of `@SHA256@`.

## Signing

The first build creates a self-signed certificate in its own keychain (`~/.config/volumizer-signing`). macOS ties permissions to the signature, so this keeps them valid when you rebuild.

## Optional: ad check on the picture

An experiment that asks a small local model ([laya](https://github.com/NandhaKishorM/laya)) whether the picture looks like an ad. It only shows its answer and never mutes anything. It needs [uv](https://docs.astral.sh/uv/) and several GB of disk space:

```bash
cd tools/laya-sidecar
uv venv --python 3.12 .venv
uv pip install --python .venv/bin/python -r requirements.txt
```

Then turn it on under Debug → **Also recognize ads by the picture (test)** and allow screen recording. It is off by default, needs a Mac with at least 16 GB of memory, and 10 GB of free disk space until the models are downloaded. It runs only while Couchpegel is on and pauses when memory gets tight. Without it, the app works normally. Its log is `~/Library/Logs/Volumizer-laya.log`.

## Languages

The app and the Chrome extension follow the Mac's and the browser's language: German for German, English for everything else. In the Swift code the German text is the key, used through `L("…")`, and the translations are in `Volumizer/en.lproj` and `Volumizer/de.lproj`. `python3 tests/strings.py` reports missing ones. A few raw debug messages and the decision log are still in German only.
