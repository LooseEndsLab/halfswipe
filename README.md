# Halfswipe

Faster three-finger swiping between macOS Spaces and full-screen apps, without losing finger tracking.

While your fingers are moving, macOS draws the swipe as usual, so you can still half-swipe to peek. Once you commit (past halfway, or a flick), Halfswipe finishes the slide in the time you choose.

Status: early. It builds and passes its self-test; feel and direction still need testing with real swipes. macOS 26 only.

## Build

    ./build.sh
    build/Halfswipe.app/Contents/MacOS/Halfswipe --selftest

Building installs nothing. Running the app needs Accessibility permission (System Settings > Privacy & Security > Accessibility). It listens to trackpad gesture events only, not the keyboard, and makes no network calls.

## Settings

Use the menu bar sliders, or `defaults write io.github.jdka1.halfswipe <key> <value>`.

| Key | Default | Meaning |
| --- | --- | --- |
| `finishMs` | 80 | Time to finish the slide after you commit. 0 is immediate, 410 is stock macOS |
| `snapAt` | 1.0 | Below 1.0, snaps once you pass that share of the screen, before you lift |
| `instant` | false | Switches as soon as you start moving, with no tracking |
| `commitAt` | 0.5 | Share of the screen that counts as committed |
| `flickAt` | 1.0 | Release speed that counts as a flick |

It relies on undocumented macOS event fields, which have been worked out publicly by others, so a macOS update can break it. No third-party code or dependencies.
