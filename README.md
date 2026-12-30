# Tradeoff

**An offline accountability planner for iPhone.** You plan your day. When you miss something, Tradeoff doesn't just
nag you: it trades time with what you're doing instead, so the important things still happen.

<!-- Screenshots: put the images in docs/screenshots/ and replace these placeholders. -->
| Timeline | Missed task, swapped | Overloaded day | Invite question |
| --- | --- | --- | --- |
| ![Timeline](docs/screenshots/timeline.png) | ![Swap](docs/screenshots/swap.png) | ![Overload](docs/screenshots/overload.png) | ![Invite](docs/screenshots/invite.png) |

## What it does

**Your day**
- A timeline of today with your routines (wake up, meals, school, sleep) and one-off tasks, plus a week view.
- **Swaps:** when a task's start passes and you're doing something else, Tradeoff asks if you started. If not, it trades
  time with the thing you're doing instead, never past the end of your day. Every swap can be undone.
- **Importance, decided for you:** every task gets a level (Quiet, Normal, Important, Critical, Alarm) with the reason
  shown ("Critical, because the title says 'exam'"). Words in English and Hebrew, categories, fixed times, places and
  your own history all count. "Stop reminding me" teaches it.
- **Overloaded days:** when a day no longer fits, it recommends what to move, and asks before moving anything.
  Tests and fixed events are never offered.
- An evening review, weekly history and patterns of what slips most.

**Reminders that get through**
- A real wake-up alarm (AlarmKit) that rings in silent mode and during a Focus.
- Spoken notifications ("Homework. Did you start?") and one tap from the notification to answer by voice.
  Nudges that would land during a class arrive silently and are spoken when it ends.
- Voice and text commands that work offline: "move gym to tomorrow at 6", "when's my test?".
- Lock Screen and Dynamic Island Live Activity, Home Screen widgets, Siri and Shortcuts actions.

**Places and driving**
- Give a task a location and Tradeoff says when to leave, with **Start drive** opening Waze (or Apple Maps).
- It learns how long your drives really take, because Apple Maps has no live traffic in Israel.

**Calendar, mail and messages** (all optional)
- Two-way sync with one Google calendar named "Tradeoff", through the iPhone's own calendar account. Other calendars are
  never changed.
- A Google Apps Script in your own Google account reads mail for invitations and asks you in the app. If it clashes, you
  get three free times to offer. **Nothing is ever emailed without your answer.**
- Share a WhatsApp, Slack, Outlook or Teams message to Tradeoff to turn it into an event; replies open the same app with
  the text filled in for you to send.
- A small menu bar Mac app that shows the same invite questions while you're at the Mac.

**Principles**
- The core works offline and keeps your data on the device (SwiftData). No accounts, no analytics, no iCloud.
- Official APIs only: no scraping and no unofficial WhatsApp tools.
- Message and email text is treated as data, never as instructions.
- No third-party dependencies.

## Status

Tradeoff is a personal project, built for one person's own iPhone, and it is not on the App Store.

- Phases 1 to 11 of the [plan](docs/v2-feasibility.md) are built and were tried in the simulator.
  Several things still have to be confirmed on a real phone; they're listed at the end of the plan.
- Phase 12 (navigation integration) is parked because it needs a server.
- Expect rough edges, an English-only voice model, and settings tuned for Israel (time zone and traffic notes).

## Requirements

- Xcode 26 or later (iOS 26 SDK), Swift 6.
- An iPhone on iOS 26 or later, or the iOS Simulator. The Mac app needs macOS 26.
- An Apple account for signing. A free account works, but apps it signs stop opening after 7 days.

## Build it in Xcode

1. Clone the repository and open `Tradeoff.xcodeproj`.
2. For each target (**Tradeoff**, **TradeoffWidgets**, **TradeoffShare**, **TradeoffNotify**, **TradeoffMac**), open
   *Signing & Capabilities*, pick your own Team, and change the bundle identifier prefix `com.tradeoff.planner` to one of
   your own.
3. Change the App Group `group.com.tradeoff.planner` to one under your prefix: in `Config/*.entitlements` and in the
   Swift files that name it (search the project for `group.com.tradeoff.planner`).
4. Choose the **Tradeoff** scheme and an iPhone or simulator, then press Run.

From the command line:

```bash
swift test --package-path Packages/SwapEngine
```

```bash
node --test google/TradeoffMail.test.js
```

```bash
xcodebuild -project Tradeoff.xcodeproj -scheme Tradeoff -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build
```

Build with `-configuration Release` too before you rely on a change: it catches Swift concurrency errors that Debug hides.

## Optional: Google Calendar and mail

- **Calendar:** create a Google calendar named exactly `Tradeoff`, add the Google account in iOS Settings › Apps ›
  Calendar › Calendar Accounts, then link it in Tradeoff › Settings › Connections.
- **Mail:** paste `google/TradeoffMail.gs` into a new project on script.google.com, run `setup`, and allow access.
  Step-by-step instructions, including the optional web app for the Mac and the WhatsApp route, are in
  [docs/gmail-task.md](docs/gmail-task.md). Your keys never go in this repository: the script keeps only fingerprints,
  and the Mac app reads the script's address from a setting.

## How it's organized

| Folder | What's in it |
| --- | --- |
| `Packages/SwapEngine` | The pure-Swift brain: swaps, importance, overload advice, sync rules, reading messages. Most tests live here. |
| `Tradeoff/` | The iPhone app (SwiftUI, SwiftData, EventKit, MapKit, AlarmKit, App Intents). |
| `TradeoffWidgets/`, `TradeoffShare/`, `TradeoffNotify/` | Widgets and Live Activity, the share extension, and the notification extension. |
| `TradeoffMac/`, `Invites/` | The menu bar Mac app and the invite views it shares with the iPhone. |
| `google/` | The Apps Script that reads mail, and its tests (plain Node, no packages). |
| `docs/` | The plan with every phase and its checks, and the mail setup. |

## License

[MIT](LICENSE) © 2026 Noam Gan
