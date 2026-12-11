# LoopIt

**English** | [한국어](README.ko.md)

**Website:** [itchworks.net/en/loopit](https://itchworks.net/en/loopit)

A macOS app that records what you do with the keyboard and mouse once, then plays it back as many times as you like. Press F8 to record, F9 to play.

<img src="docs/screen-en.png" width="420" alt="LoopIt window: Record and Play buttons, a list of recordings, and options for repeat count, pause between runs, time limit and stopping when you touch the keyboard or mouse">

## Why I made it

Some work is the same few clicks and keystrokes over and over: copying values from one window into another, exporting files one by one, refreshing a page and checking it. Writing a script for that is overkill, and doing it by hand is tiring. I wanted to show the Mac once and let it repeat.

## Features

- **Record (F8):** press F8, switch to the app you want to repeat within 3 seconds, do the work, and press F8 again. Key presses, mouse moves, clicks, drags and scrolling are recorded with their timing.
- **Play (F9):** the selected recording plays back at the same speed. Press F9 again to stop.
- **Options:**
  - *Repeat:* how many times to play. 0 means until you stop it.
  - *Pause between runs:* seconds to wait before the next run.
  - *Time limit:* stops playback after this many minutes, so it can't run forever by mistake. 0 means no limit.
  - *Stop when I touch the keyboard or mouse:* playback stops as soon as you take over.
- Recordings can be renamed, and moved to the Trash with the trash button.
- Clicking between apps inside a recording is fine; playback follows along.
- The Mac doesn't sleep while recording or playing.

On a MacBook keyboard, hold **fn** with F8 and F9.

## Things to know

- Mouse positions are recorded as places on the screen. Keep windows where they were when you recorded, or clicks land somewhere else.
- Try a new recording with a small repeat count first.
- Don't use it where automated input isn't allowed, such as online games or services whose terms forbid it.

## Language

LoopIt follows your Mac's language: Korean on a Korean Mac, English everywhere else. To pick one yourself, open **Settings** and choose **Language**.

## Install

You need an Apple Silicon Mac with macOS 14 or later. So far it has only been tested on macOS 27.

1. Download the DMG file from [Releases](https://github.com/taeStyle/LoopIt/releases/latest), open it, and drag `LoopIt.app` to the Applications folder. From then on the app tells you when a new version is out and can update itself.
2. Open the app. It isn't signed with an Apple certificate, so macOS may block it. If it does, go to **System Settings → Privacy & Security** and click **Open Anyway**.
3. Click **Turn On** in the window and allow LoopIt under **System Settings → Privacy & Security → Accessibility**. macOS requires this for any app that reads or sends keyboard and mouse input.

## Privacy

LoopIt only records while you are recording. Recordings are saved on your Mac in `~/Library/Application Support/LoopIt`, and LoopIt sends nothing anywhere (it uses the internet only to check for new versions). macOS blocks what you type into password fields, so it isn't recorded.

## Build it yourself

You need the Xcode command line tools.

```bash
./build.sh
```

Copy `build/LoopIt.app` to your Applications folder. `./test.sh` runs the tests; they send real F13, F16, Shift and mouse-move input, so don't type while they run.

## License

[MIT](LICENSE)

---

Built with [Claude Code](https://claude.com/claude-code).
