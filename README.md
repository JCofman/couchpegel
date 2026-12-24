# Volumizer

**Film night without the remote in your hand.**

You're on the sofa in the evening. The dialogue is so quiet that you turn it up. Then a shootout starts and it's far too loud, so you turn it down. Then the ads come on, louder than anything else.

Volumizer is a small Mac app that takes care of this for you:

- **Quiet dialogue gets louder**, so you can follow the conversation.
- **Loud action gets quieter**, so explosions don't wake the house.
- **Ads go silent**, and the sound comes back when they end.

Turn it on, start your film and leave the volume alone. It lives in the menu bar and works on the sound your Mac plays, whether that's Netflix, Prime Video, YouTube or a video player.

> **Not ready for everyone yet.** There is no ready-made download, so for now you need to use Terminal once. The app is in German, and muting ads on Netflix and Prime Video still has to be confirmed on real ad breaks.

## Using it

1. Click the speaker icon in the menu bar and turn on the switch.
2. Pick a mode:
   - **Film:** balanced, for normal volume
   - **Nacht** (night): action much quieter, dialogue clearly louder
   - **Nur Dialog** (dialogue only): voices as clear as possible
3. Start your film.

If the sound is muted and it isn't an ad, click „Ist keine Werbung – Ton an“ and it comes back at once. Turning Volumizer off always gives you the original sound.

## Installing it

You need a Mac with Apple Silicon (M1 or newer) and macOS 14.2 or newer.

**1. Build the app.** Open Terminal and run these lines. If the first one opens a window, finish that installation before you continue.

```bash
xcode-select --install
```

```bash
git clone https://github.com/JCofman/volumizer.git
```

```bash
cd volumizer && ./build-mac.sh && open build/Volumizer.app
```

**2. Allow the sound.** Turn Volumizer on. macOS asks whether it may record system audio, which it needs in order to adjust the sound. If macOS doesn't ask, turn Volumizer on under System Settings → Privacy & Security → Screen & System Audio Recording.

**3. Add the Chrome extension for ads.** Open `chrome://extensions`, turn on Developer mode, click **Load unpacked** and choose the `browser-extension` folder. Then reload the tab with your film. Without the extension, Volumizer only mutes ads it has already learned, so new ones stay audible.

You can ignore the app's request for screen recording. It belongs to an optional experiment, which you can switch off with „Werbung auch am Bild erkennen (Test)“.

## Something not working?

- **No sound after turning it on:** the audio permission is usually missing. Turning Volumizer off brings the original sound back at once.
- **Error „Process Tap erstellen“:** remove Volumizer from the audio recording list in System Settings, add it again and restart the app.
- **One app isn't processed:** choose „Gesamter Mac-Ton“ (all Mac sound) as the source.

## Privacy

Volumizer has no account, no analytics and no server of its own.

- **Audio** is processed live on your Mac and not recorded. To recognize repeated ads, the app stores acoustic fingerprints (hashes, not audio) in `~/Library/Application Support/Volumizer/`.
- **A log** of mute decisions, without film titles, is kept in `~/Library/Logs/Volumizer/entscheidungen.log`.
- **The Chrome extension** sends the site, the tab title and the ad state only to the app on `127.0.0.1:47823`. Websites cannot use that address.
- **Now-playing information** from macOS is read as an extra hint for ads.
- **The optional [picture check](docs/DEVELOPMENT.md#optional-ad-check-on-the-picture)** looks at small screen images on your Mac. It needs the Screen Recording permission. Setting it up downloads packages from PyPI and models from Hugging Face.
- **The iPhone remote has no pairing yet.** While the app runs, any device on the same network could change its settings or the Mac's volume. Keep this in mind on shared Wi-Fi.

## For developers

[Technical details](docs/DEVELOPMENT.md) · [Contributing](CONTRIBUTING.md) · [Third-party notices](THIRD_PARTY_NOTICES.md)
