![Halfswipe](assets/banner.png)

macOS has no setting for how long a swipe between Spaces takes to finish. Halfswipe adds one.

Your fingers still drive the slide, so a half swipe still peeks. Once you commit, Halfswipe finishes it in the time you pick.

Early build for macOS 26. It passes its self-test but has not been tuned against real swipes yet.

## Build

    ./build.sh
    build/Halfswipe.app/Contents/MacOS/Halfswipe --selftest

To run it, open `build/Halfswipe.app` and allow it under System Settings > Privacy & Security > Accessibility. Then open it again.

## Settings

Sliders live in the menu bar. The same values work from Terminal:

    defaults write io.github.looseendslab.halfswipe finishMs -float 60

| Key | Default | What it does |
| --- | --- | --- |
| `finishMs` | 80 | Milliseconds to finish a committed swipe. 0 is immediate, 410 is stock macOS |
| `snapAt` | 1.0 | Below 1, snaps at that point without waiting for you to lift |
| `instant` | false | Switches the moment you move. No peeking |
| `commitAt` | 0.5 | How far across counts as committed |
| `flickAt` | 1.0 | How fast a release counts as a flick |

## Caveats

It reads and posts undocumented macOS gesture events, known from earlier public reverse engineering. A macOS update can break it.

It watches trackpad gestures, not the keyboard, and makes no network calls.
