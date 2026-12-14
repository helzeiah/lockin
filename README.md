<p align="center"><img src="docs/icon.png" width="112" alt="lockin icon"></p>

<h1 align="center">lockin</h1>

<p align="center">
  <b>Plan it. Lock in. Don't break the streak.</b><br>
  Take control of your day before your Mac takes it from you.<br>
  A macOS menu bar app that lives in your notch, or in your Mac's Dynamic Island.
</p>

<p align="center">
  <a href="https://github.com/helzeiah/lockin/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/helzeiah/lockin?label=download&color=36D67A"></a>
  <a href="https://github.com/helzeiah/lockin/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/helzeiah/lockin/actions/workflows/ci.yml/badge.svg"></a>
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-111?logo=apple">
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/license-MIT-111"></a>
</p>

<p align="center"><img src="docs/notch.png" width="820" alt="lockin in the notch and the menu bar: the session timer wraps around the notch like a Dynamic Island, and the menu shows the session"></p>
<p align="center"><img src="docs/dynamic-island.png" width="820" alt="lockin on a MacBook with a Dynamic Island: the session's ring and time sit on either side of the camera, and tapping it opens the Live Activity with the task, a progress bar, +5 min and Stop"></p>

## What it does

- **Lives in your notch and menu bar.** While you're locked in, the timer wraps around the notch like a Dynamic
  Island. Hover it for the task, tap it for controls. Planned sessions, calendar asks, check-ins and results drop out
  of it, and the menu bar has the rest. On a Mac with a Dynamic Island it floats as a pill around the island, and
  built from source on macOS 27.3 the session runs as a real Live Activity there, with +5 min, Stop, Break and Lock in
  buttons. No notch? It sits at the top of the screen.
- **Your day comes first.** The first time you use your Mac each day, your plan covers the screen. Lock in on the
  first session or start your day. Skipping takes a 3-second hold and a reason, and it goes on the record.
- **Plan in one line.** Type `leetcode 45, essay intro 30 at 2pm` and lockin times it around your calendar, then edit
  with `done leetcode` or `free at 8`. No AI needed. An optional AI planner handles the rest ("do the essay before
  stats", "I have class till 4:30"): Apple Intelligence on your Mac (free and private), your Claude subscription, an
  API key, or a local model.
- **Your week, planned from deadlines.** Add `physics midterm due thu 5h` to your to-do list and lockin spreads the
  work over the days before it, lightest days first, up to your usual day (worked out from your history). A test's work ends the day
  before it. It re-plans every morning, so what you miss moves forward instead of piling up.
- **Plans that fit your real day.** lockin learns how much you usually get done and offers to trim a day that won't
  fit, keeps the day after a big one light, and puts hard work in your best hours. Ask for "3 hours with breaks" or
  "pomodoros" and you get real sessions with breaks between them.
- **Daily habits.** Typing practice, a language, a workout: each gets its own streak, checked off with a tap or a
  session. Streaks forgive one missed day (never miss twice), and a 2-hour day banks a freeze for the next one.
- **A block that holds.** A session allows only the few apps it needs: the ones you really worked in on similar
  tasks, or sensible ones for that kind of work. Everything else
  gets covered, and in Locked mode it gets hidden. The cover takes the keyboard too, so there's no typing around it.
  Park a stray idea in it and get back to work. The next session of a task reopens the page or app you left it on.
- **Earn your free time.** YouTube, games and the rest stay covered until today's plan is done and your goal is met.
  Then a reward screen tells you so, and they're yours.
- **Accountability you can see.** When a planned session comes up, you start it, push it 10 minutes, or say no.
  Ignoring it counts as missed. Quitting lockin mid-session asks first and counts as broken. Streaks, a year of
  history, and an honest record: sessions kept, ended early and missed, mornings skipped, passes taken.
- **Rank up by doing real work.** XP, seven ranks from Rookie to Legend, 16 badges, and a streak fire that changes
  color the longer you keep it. XP comes from active minutes (even if you stop early), with a bonus for finishing, so
  starting one and walking away, idling or a mouse jiggler earns nothing.
- **14 themes to unlock.** Each one restyles the whole app: the island's ring and numbers, the windows, the block
  screen and the menu-bar icon. Tide fills with water, Lockdown is hazard tape and a padlock that pops open, Vault is a
  combination dial, Eclipse slides the moon over the sun. Classic and its four colors are free; the rest unlock as you
  level up. Each theme also has its own sound for a finished session, if you turn theme sounds on.

<p align="center"><img src="docs/themes.png" width="820" alt="The 14 themes: Classic, Tide, Chalk, Sumi, Metro, Lockdown, Phosphor, Summit, Blueprint, Fuse, Swiss, Hourglass, Vault and Eclipse, each with its ring, island pill and window colors"></p>

<p align="center"><img src="docs/island.png" width="820" alt="A planned session coming up: a card drops out of the notch with Start, In 10 min and Not today"></p>
<p align="center"><img src="docs/today.png" width="820" alt="Today: the week strip with deadlines, daily habits with streaks, and timed sessions with the apps each one allows"></p>
<p align="center">
  <img src="docs/todo.png" width="410" alt="The to-do list: deadlines, lengths, progress, and the days each task is planned on">
  &nbsp;
  <img src="docs/cover.png" width="410" alt="The cover over a distracting site during a session">
</p>
<p align="center"><img src="docs/morning.png" width="820" alt="The morning screen: today's plan, habits, your streak, and a button to lock in"></p>
<p align="center"><img src="docs/stats.png" width="560" alt="Stats: your rank, streak, history, the week on the record, badges and themes"></p>

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/helzeiah/lockin/main/install.sh | bash
```

That checks the download against its published SHA-256, puts `lockin.app` in `~/Applications` and opens it. You can
also download `lockin.zip` from the [latest release](https://github.com/helzeiah/lockin/releases/latest). The app
isn't notarized, so the first time, right-click it and choose **Open**.

Requires macOS 14 (Sonoma) or later, on Apple silicon or Intel. A two-minute setup walks you through it: the apps you
work in, what distracts you, how strict to be, permissions, and a daily goal.

## Permissions

| Permission | Why |
|---|---|
| **Automation** (your browser, optionally iTerm) | To see the open tab, so YouTube gets covered and your docs don't. And the folder of a Claude Code session, if a task rule asks for one. |
| **Calendar** (optional) | To show today's events on your plan and offer to lock in when one starts. Read-only. |
| **Login item** (optional) | So the morning screen is there without remembering to open lockin. |

## Privacy

Everything stays on your Mac, in `~/Library/Application Support/lockin`. There are no accounts and no analytics.
The optional AI planner sends only your plan, today's event titles and what you type, to the provider you pick.
API keys live in the macOS Keychain.

## Build from source

Needs the Xcode Command Line Tools (`xcode-select --install`). No Xcode project. With the macOS 27.3 SDK on Apple
silicon (Xcode 27.3, or point `DEVELOPER_DIR` at it), `build.sh` also builds the Live Activity widget; other builds,
including the GitHub release, keep lockin's own island. The release isn't signed with a Developer ID, and macOS only
runs Live Activities from apps signed for it or built on your own Mac.

```bash
git clone https://github.com/helzeiah/lockin.git && cd lockin
./app/build.sh             # build, install to ~/Applications, restart it
./app/test.sh              # plan parser, app logic (headless) and helper tests
./app/build.sh --release   # universal build + dist/lockin.zip and its checksum
```

`app/Sources` is the SwiftUI app. `Engine.swift` holds sessions, covers and the daily loop. `Gate.swift` is the
morning screen, `Planner.swift` is Today, `Week.swift` plans the week from deadlines and keeps habits,
`PlanParser.swift` reads the one-line plans, `PlanOps.swift` turns Apple Intelligence's answers into plan edits, and
`Match.swift` picks each task's apps. `ThemeArt.swift` draws the themes (shared with the Live Activity widget in
`app/LiveActivity`). `app/Helper` has the Python helper for the AI planner, the recap and free time slots. It runs on the
Python that ships with macOS. Pushing a `v*` tag builds a release.

macOS ties permissions to the app's signature. To keep them across rebuilds, create a free local code-signing
certificate named `lockin Local Signing` (Keychain Access → Certificate Assistant → Create a Certificate…).
`build.sh` uses it automatically.

It's scriptable too: `lockin://start?task=Essay&minutes=25`, `lockin://next`, `lockin://stop`, `lockin://plan`,
and `lockin://tomorrow` work from Shortcuts, Raycast or a terminal.

## License

[MIT](LICENSE)
