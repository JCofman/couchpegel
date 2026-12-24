<img src="docs/images/icon.png" width="96" alt="">

# Couchpegel

**Lean back. The sound is taken care of.**

You're on the sofa in the evening. The dialogue is so quiet that you turn it up. Then a shootout starts and it's far too loud, so you turn it down. Then the ads come on, louder than anything else.

Couchpegel is a small Mac app that takes care of this for you. “Pegel” is German for sound level, so the name means “couch level”. It sounds like “couch-pay-gull”.

It does three things:

- **Quiet dialogue gets louder**, so you can follow the conversation.
- **Loud action gets quieter**, so explosions don't wake the house.
- **Ads go silent**, and the sound comes back when they end.

Turn it on, start your film and leave the volume alone. It lives in the menu bar and works on the sound your Mac plays, whether that's Netflix, Prime Video, YouTube or a video player.

> **Not ready for everyone yet.** macOS shows a warning the first time you open the app, and the Chrome extension has to be added by hand. Muting ads on Netflix and Prime Video still has to be confirmed on real ad breaks.

<p>
  <img src="docs/images/menu.png" width="320" align="top" alt="The Couchpegel menu with the modes Film, Night and Dialogue only">
  <img src="docs/images/welcome.png" width="320" align="top" alt="The welcome screen with two setup steps">
</p>

## Using it

1. Click the sofa icon in the menu bar and turn on the switch.
2. Pick a mode:
   - **Film:** balanced, for normal volume
   - **Night:** action much quieter, dialogue clearly louder
   - **Dialogue only:** voices as clear as possible
3. Start your film.

To switch it without leaving your film, choose a keyboard shortcut at **Shortcut to turn on/off** in the menu. It also works in fullscreen, and a short sign shows whether Couchpegel is now on or off.

If the sound is muted and it isn't an ad, click **Not an ad – sound on** and it comes back at once. Turning Couchpegel off always gives you the original sound.

## Installing it

You need a Mac with Apple Silicon (M1 or newer), macOS 14.2 or newer, and Google Chrome for muting ads.

**1. Download the app.** Get `Couchpegel-….zip` from the [latest release](https://github.com/JCofman/couchpegel/releases/latest). Double-click it if it isn't unpacked yet, then drag **Couchpegel** into your Applications folder.

**2. Open it the first time.** Couchpegel isn't checked by Apple yet, because that needs a paid developer account. macOS therefore blocks it once:

1. Double-click Couchpegel. macOS says it can't verify the app. Click **Done**, not “Move to Trash”.
2. Open System Settings → Privacy & Security and scroll down to Security.
3. Click **Open Anyway** next to the message about Couchpegel and confirm. The button is only there for about an hour after your first try.

Only do this if you trust this project. You can also read the code and [build the app yourself](docs/DEVELOPMENT.md#build-it-yourself).

**3. Follow the welcome screen.** It opens from the menu bar and has two steps:

- **Allow the sound:** macOS asks whether Couchpegel may record system audio. It needs this to adjust the sound.
- **Mute ads:** add the small Chrome extension, which comes with the app. In Chrome, open `chrome://extensions`, turn on Developer mode, click **Load unpacked** and choose the folder that **Show folder** opens. Then open Netflix, Prime Video or YouTube. Without the extension, Couchpegel only mutes ads it has already learned, so new ones stay audible.

The app is in English or German, depending on your Mac's language.

**Updating:** Couchpegel doesn't update itself. Quit it, download the new version and replace the old one in Applications. After opening it, click the reload arrow on the extension under `chrome://extensions`.

## Something not working?

- **No sound after turning it on:** the audio permission is usually missing. Check System Settings → Privacy & Security → Screen & System Audio Recording. Turning Couchpegel off brings the original sound back at once.
- **Error “Creating the audio tap”:** remove Couchpegel from the audio recording list in System Settings, add it again and restart the app.
- **One app isn't processed:** choose **All Mac sound** as the source.

## Privacy

Couchpegel has no account, no analytics and no server of its own.

- **Audio** is processed live on your Mac and not recorded. To recognize repeated ads, the app stores acoustic fingerprints (hashes, not audio) of what plays while it is on, in `~/Library/Application Support/Volumizer/`. Those not recognized as ads are deleted after about three weeks.
- **A log** of mute decisions, without film titles, is kept in `~/Library/Logs/Volumizer/entscheidungen.log`.
- **The Chrome extension** sends the site and the ad state only to the app on `127.0.0.1:47823`. Websites cannot use that address.
- **Now-playing information** from macOS is read as an extra hint for ads.
- **The optional [picture check](docs/DEVELOPMENT.md#optional-ad-check-on-the-picture)** looks at small screen images on your Mac. It needs the Screen Recording permission. Setting it up downloads packages from PyPI and models from Hugging Face.

## For developers

[Technical details](docs/DEVELOPMENT.md) · [Contributing](CONTRIBUTING.md) · [Third-party notices](THIRD_PARTY_NOTICES.md)

## License

[MIT](LICENSE)
