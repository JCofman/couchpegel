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

## Signing

The first build creates a self-signed certificate in its own keychain (`~/.config/volumizer-signing`). macOS ties permissions to the signature, so this keeps them valid when you rebuild.

## Optional: ad check on the picture

An experiment that asks a small local model ([laya](https://github.com/NandhaKishorM/laya)) whether the picture looks like an ad. It only shows its answer and never mutes anything. It needs [uv](https://docs.astral.sh/uv/) and several GB of disk space:

```bash
cd tools/laya-sidecar
uv venv --python 3.12 .venv
uv pip install --python .venv/bin/python -r requirements.txt
```

Then turn it on under Debug → **Also recognize ads by the picture (test)** and allow screen recording. It is off by default. Without it, the app works normally. Its log is `~/Library/Logs/Volumizer-laya.log`.

## Optional: iPhone remote

`VolumizerRemote/` is an iOS 17 app that switches Volumizer on and off, changes the mode and sets the Mac's volume. It needs Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen): run `xcodegen`, open `Volumizer.xcodeproj`, choose your team under Signing & Capabilities and run the `VolumizerRemote` scheme.

## Languages

The app and the Chrome extension follow the Mac's and the browser's language: German for German, English for everything else. In the Swift code the German text is the key, used through `L("…")`, and the translations are in `Volumizer/en.lproj` and `Volumizer/de.lproj`. `python3 tests/strings.py` reports missing ones. A few raw debug messages, the decision log and the iPhone app are still in German only.
