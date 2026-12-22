# Mieze 🐈‍⬛

*Mieze* (German for "kitty") is a little pixel-art cat that lives on your Mac. She walks along your Dock or across your menu bar, naps, chases your pointer, jumps, and stays on top of every window without ever getting in your way. She also helps out: a focus timer, reminders, quick notes, an optional AI chat, and five minutes of German vocabulary practice every day.

![Mieze waking up, running over, jumping and settling down for a nap](docs/demo.gif)

## Features

- **A cat that lives on your screen.** She sits on top of the Dock or walks across the menu bar, and stays visible over full-screen apps and on every desktop. Clicks pass straight through her to whatever is underneath.
- **Things to do with her.** Click to pet her (hearts!), drag her around and throw her, or let her nap. "Follow My Pointer" makes her trot after your mouse.
- **She keeps her own hours.** Lively in the morning, with zoomies and jumps; steady through the day; yawning in the evening; mostly asleep at night. After every nap she has a good stretch.
- **Eight coats.** Night (navy with a blue sheen, the default), Tuxedo, Black, Ginger, Grey, Midnight, Cream and Bubblegum, in pixel art or smooth style, at four sizes.
- **Focus timer and reminders.** "Focus for 25 Minutes" and she naps while you work. Reminders make her chime, run over to your pointer and show the message in a speech bubble.
- **Quick notes.** Type `note: buy milk`; she keeps them in her menu, and a click copies one.
- **Quick German words 🇩🇪.** A few times a day she strolls over with one German word and three meanings. One click, and she says the word aloud and wanders off. Three answers in a day keep your streak going. She never takes your keyboard, gives up for the day if you ignore her three times, and stays away during focus timers, while your microphone is in use (calls), and during full-screen videos or presentations. She can't tell that you're sharing your screen if your microphone is off.

  ![A quick word: asked, answered right, answered wrong](docs/quick-word.png)
- **Five minutes of German practice.** About 390 words from A1 to C1, with spaced repetition: words you know come back later and later, words you miss come back tomorrow. You type the German (umlauts as ae, oe, ue and ss work too, and der/die/das counts). She reminds you once a day and keeps a streak. Add your own words any time.
- **Optional AI chat.** Double-click her to ask anything or give instructions ("remind me at 6pm to call mom", "add 10 B2 words about work to my German"). This uses [Claude Code](https://claude.com/claude-code) if you have it installed (see below).

Everything is stored on your Mac. No accounts, no tracking.

## Install

Mieze needs **macOS 13 (Ventura) or newer** and runs on Apple silicon and Intel Macs.

### Download

1. Download **Mieze.zip** from the [latest release](../../releases/latest) and unzip it.
2. Move **Mieze.app** into your Applications folder.
3. Open it. The app isn't notarized by Apple, so the first time macOS will say it can't check it for malicious software. To open it anyway:
   - **macOS 15 (Sequoia) and newer:** try to open it once, then go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.
   - **macOS 13–14:** right-click (or Control-click) the app, choose **Open**, then click **Open** again.

   Or run this once in Terminal: `xattr -dr com.apple.quarantine /Applications/Mieze.app`

You only need to do this once. Mieze then appears on screen with a 🐈 icon in your menu bar. To have her start every time you log in, turn on **Start at Login** in her menu.

### Build it yourself

You only need Apple's free command line tools; Xcode itself isn't required.

```bash
xcode-select --install      # if you don't have the tools yet
git clone https://github.com/ouardaq/mieze.git
cd mieze
./build.sh                  # builds and installs ~/Applications/Mieze.app
open ~/Applications/Mieze.app
```

Use `./build.sh --universal` to build for both Apple silicon and Intel, and `./build.sh --no-install` to build only (into `build/`).

## Using Mieze

Right-click Mieze, or click the cat icon in the menu bar, for her menu.

| To… | Do this |
| --- | --- |
| Pet her | Click her |
| Move her | Drag her (and let go mid-swing to throw her) |
| Talk to her | Double-click her, or choose **Talk to Me…** |
| Save a note | Type `note: …` to her, or choose **New Note…** |
| Set a reminder | Type `10 min call mom` to her, or choose **Remind Me…** |
| Focus | **Focus for 25 Minutes** (the minutes left show in the menu bar) |
| Practise German | **Practice German**, or click her daily "Zeit für Deutsch!" bubble |
| Add German words | **German Words → Add Words…**, e.g. `der Löffel = spoon; langsam = slow` |
| Choose word levels | **German Words → New Words From** (mixed A1–C1, or one level) |
| Get one German word now | **One Quick Word** |
| Choose how many quick words a day, or none | **German Words → Quick Words** |
| Turn the spoken words on or off | **German Words → Say Quick Words Aloud** |
| Change when she nudges you | **German Words → Daily Reminder** |
| Live in the menu bar | **Live in the Menu Bar** (Size → Fit the Menu Bar keeps her tiny) |

## The AI chat (optional)

If [Claude Code](https://claude.com/claude-code) is installed and signed in on your Mac, Mieze passes what you type to it and answers in her speech bubble. It uses your own Claude account and plan. Without Claude Code, everything else still works, and simple notes and reminders are understood without it.

For safety, Claude gets **no tools**: it can only answer, or ask Mieze to do one of a few things she knows how to do. Those are saving a note, setting a reminder, starting or stopping the focus timer, opening an app or a web page, adding German words, and starting practice. She can't touch your files, email, messages or settings.

## Uninstall

1. Turn off **Start at Login** in her menu, then **Quit Mieze**.
2. Delete **Mieze.app**.
3. To remove her saved settings, notes and German progress too: `defaults delete io.github.ouardaq.mieze`

## For developers

The code is plain Swift and AppKit, with no dependencies. The cat is drawn by code (`PetRenderer.swift`), so there are no image assets.

| File | What's in it |
| --- | --- |
| `PetBrain.swift` | behaviour and physics |
| `Pose.swift` | the skeleton and the coats |
| `App.swift` | windows and menus |
| `Vocab.swift` and `VocabPanel.swift` | German practice |
| `Moments.swift` | Quick German words: when to ask, when to stay quiet, the card, the voice |
| `Helpers.swift` | notes, reminders and the AI agent |

Useful commands:

```bash
build/Mieze.app/Contents/MacOS/Mieze --self-test             # simulates 45 minutes of cat life and checks everything
build/Mieze.app/Contents/MacOS/Mieze --render-sheet out.png  # every pose and coat in one image
build/Mieze.app/Contents/MacOS/Mieze --render-demo demo.gif  # the animated demo at the top of this README
```

![Some of her poses, close up](docs/poses.png)

![Every pose and coat](docs/all-poses-and-coats.png)

Every pull request is checked by GitHub Actions: Mieze is built for Apple silicon and Intel, the self-test runs, and fresh renders of the cat (the pose sheet and the demo GIF) are attached to the run under **Artifacts**, so you can see what a change looks like.

Releases are built the same way: push a tag like `v1.0.1` and a universal `Mieze.zip` is attached to a new release.

## License

[MIT](LICENSE)
