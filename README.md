![Halfswipe](assets/banner.png)

macOS has no setting for how long a swipe between Spaces takes to finish. Halfswipe adds one.

Your fingers still drive the slide, so a half swipe still peeks. Once you commit, Halfswipe finishes it in the time you pick.

Experimental, macOS 26 only. It has not been tested on real swipes yet.

## Build and run

    ./build.sh
    build/Halfswipe.app/Contents/MacOS/Halfswipe --selftest
    open build/Halfswipe.app

Allow Halfswipe under System Settings > Privacy & Security > Accessibility, then open it again. Open the app itself: running the binary from Terminal can hand the permission to Terminal. The self-test is safe there and checks the logic only.

After a rebuild, remove Halfswipe from that list and add it again.

## Settings

| Key | Default | What it does |
| --- | --- | --- |
| `finishMs` | 80 | Milliseconds to finish a committed swipe. 0 ends it at once, 410 leaves macOS alone |
| `snapAt` | 1.0 | Below 1, snaps at that point without waiting for you to lift. Off at 410 |
| `instant` | false | Switches as soon as you move. No peeking, and no bounce at the first or last Space |
| `commitAt` | 0.5 | How far across counts as committed |
| `flickAt` | 1.0 | How fast a release counts as a flick |

The menu bar has `finishMs`, `snapAt` and `instant`. All five work from Terminal:

    defaults write io.github.looseendslab.halfswipe finishMs -float 60

**Reset to macOS Default** in the menu puts swipes back to stock, live, without quitting.

## Uninstall

Quit it, delete the app, then:

    tccutil reset Accessibility io.github.looseendslab.halfswipe
    defaults delete io.github.looseendslab.halfswipe

## Caveats

It reads, drops and posts undocumented trackpad gesture events, and uses private SkyLight calls to see which Space you are on. The event fields come from earlier public reverse engineering. A macOS update can break it. If a swipe ever fails to switch, it stops stepping in until you reopen it.

It does not watch the keyboard and makes no network calls.

To log swipe events: `open build/Halfswipe.app --args --log`, then `log stream --predicate 'process == "Halfswipe"'`.
