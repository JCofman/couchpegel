# Contributing

Couchpegel has one goal: a relaxed film evening without adjusting the volume. Changes should make action quieter, dialogue clearer or ad muting more reliable.

## Build and test

```bash
./build-mac.sh      # builds build/Couchpegel.app
./tests/run.sh      # offline tests for sound balance and repeated ads
./tests/extension.sh  # tests for the Chrome extension, needs Google Chrome
```

The tests use the German system voice "Anna". For the Chrome extension, run `python3 -m http.server 8000` in the project folder and open `http://netflix.localhost:8000/tests/extension.html`, then the same page on `primevideo.localhost` and `youtube.localhost`. Every line should start with `OK`.

## Good to know

- Code in the audio thread must not allocate memory or wait for locks.
- The app speaks English and German; new texts need both (see [Languages](docs/DEVELOPMENT.md#languages)). Code comments are in German. English is welcome in issues and pull requests.
- Don't copy code from projects whose license doesn't allow it, and name your sources.

## Reporting an ad that wasn't muted

Please include the streaming site, whether the Chrome extension was connected, and the matching lines from `~/Library/Logs/Volumizer/entscheidungen.log`. A screenshot of the debug overlay helps too; crop out anything private first.
