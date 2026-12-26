<p align="center">
  <img src="assets/Ringtone-Maker.png" alt="Ringtone Maker icon" width="128">
</p>

# Ringtone Maker

Cut any part of an MP3 into a phone ringtone or alert sound.

![Version](https://img.shields.io/badge/version-v1.02-blue) ![Platform](https://img.shields.io/badge/platform-Windows-0078D6) ![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE) ![Licence](https://img.shields.io/badge/licence-MIT-green) ![Last commit](https://img.shields.io/github/last-commit/jason4bury/Ringtone-Maker)

## ✨ Features

Ringtone Maker is a PowerShell/WPF app for Windows. Pick a song, drag two marks over the part you want, listen to it, and save it as a ringtone for an iPhone or an Android phone. The song itself is never changed. It uses the free FFmpeg to read the songs and make the ringtones; everything happens on your PC.

- **Your songs in a list**: every MP3, M4A, FLAC and WAV in your music folder (and all the folders inside it), with a search box and a Clear button. The list from last time shows straight away while the folder is read again. **Open MP3...** opens a song from anywhere else, or drag a song file onto the window.
- **The song drawn as a waveform**: loud parts are tall and quiet parts low, so you can spot the chorus. A time ruler runs underneath.
- **Start and end marks**: drag them, drag across the waveform to pick a new part, or type the times (such as 1:23.4) into **Start**, **End** and **Length**. Arrow buttons move a mark a tenth of a second at a time.
- **Listen first**: **Play selection** plays just the part you picked, with its fades; **Play from start mark** plays on to the end of the song; **Stop**. Click the waveform to move the play line, double-click to play from there, and **Set start [** / **Set end ]** put a mark at the play line.
- **Fade in and fade out**, up to 10 seconds each, drawn on the waveform so you can see them.
- **Make it louder**: evens out the volume and brings quiet songs up to the level of most ringtones.
- **iPhone (.m4r) or Android (.mp3)**. iPhone ringtones can be 40 seconds at most: if your part is longer, it says so and offers to make it 40 seconds from the start mark.
- **Save ringtone...** suggests the song's title as the name and your ringtones folder (Documents\Ringtones unless you pick another). A half-made file is never left with the ringtone's name.
- **Ringtones made**: every ringtone you save, with its length, date and the song it came from. Play it, open it, show it in its folder, take it off the list (the file stays), or move it to the Recycle Bin (it asks first; never deleted outright).
- **FFmpeg missing?** A bar says so in plain words, and **Install FFmpeg** installs it with winget (Windows' own app installer).
- **Light, dark or the same as Windows**, slim scroll bars, keyboard keys (Space, [ and ], F1), Help and About. It remembers the window's size and place, the fades and the phone you make ringtones for.

## 🖼️ Screenshots

![Ringtone Maker with the part of a song picked for an iPhone ringtone](docs/screenshots/main-window.png)

![The dark look](docs/screenshots/main-window-dark.png)

*The songs in the screenshots are made-up test tones.*

## 📋 Requirements

- Windows 10 or 11.
- Windows PowerShell 5.1 (built into Windows) with .NET Framework 4.7.2 or later.
- [FFmpeg](https://ffmpeg.org) (free). If it isn't installed, the app offers to install it with winget (`winget install Gyan.FFmpeg`).

## 📦 Installation

1. Download `Ringtone-Maker-v1.02.zip` from the [latest release](../../releases/latest) and unzip it wherever you like to keep it.
2. Double-click **Ringtone Maker.cmd** in the unzipped folder. It makes a **Ringtone Maker** shortcut there and in the Start menu, and starts the tool. From then on, use the shortcut, the Start menu or a pinned taskbar button.

Nothing is installed and no Windows settings are changed. The shortcut runs the script with PowerShell's execution policy bypassed for that run only.

**From the repo:** clone it and double-click **Start Ringtone Maker.cmd**.

### Why no exe

Home tools used to ship as PS2EXE exes, and antivirus programs (ESET among them) kept flagging those exes as generic trojans by mistake. A plain script and a shortcut give the same one-click start without the false alarms, and you can read exactly what runs.

### Build a release

Double-click **Build.cmd** in the repo folder. It reads `build.json`, checks every script for syntax errors and that `$script:AppVersion` matches the newest `CHANGELOG.md` entry, runs PSScriptAnalyzer if it's installed, copies the release files into `..\Builds\Ringtone Maker v<version>\`, zips that folder for the GitHub release, refreshes `..\Builds\Ringtone Maker.lnk` (what the Home Launcher starts) and scans the result with ESET's command-line scanner if it's installed.

`tools\Make-Icon.ps1` draws the icon in the app's colour, and `tools\Test-Start.ps1` is the start test (see the notes at its top); neither is part of the release.

## 🚀 Usage

1. Start Ringtone Maker (the shortcut, the Start menu, or **Ringtone Maker.cmd**).
2. Click **Choose music folder...** and pick the folder your songs are in (or click **Open MP3...** for a single song).
3. Click a song. Drag the **S** and **E** marks over the part you want and click **Play selection** to hear it.
4. Set a fade in and out if you like, and tick **Make it louder** for a quiet song.
5. Choose **iPhone (.m4r)** or **Android (.mp3)** and click **Save ringtone...**.
6. Put it on your phone. iPhone: drag the .m4r onto your iPhone in Apple's Apple Devices app (or iTunes). Android: copy the .mp3 into the phone's Ringtones folder (Notifications for alert sounds). Help in the app has the details.

## ⚙️ Configuration

Everything is set in **Settings**: your music folder, the folder ringtones are saved in (Browse picks one; Open shows it; Clear goes back to Documents\Ringtones), whether FFmpeg was found (with Install FFmpeg and Look again), and the look (Light, Dark or the same as Windows). Settings stays open after Save.

The music folder starts empty, so a new install shows **Choose music folder...** until you pick one.

**Where settings live:** your settings and the list of ringtones you've made are in `%APPDATA%\Ringtone Maker\` (`settings.json` and `ringtones.json`). The remembered song list is in `%LOCALAPPDATA%\Ringtone Maker\`. They stay on your PC and are never inside the repo or the `Builds\` folder, so rebuilding or updating can't touch them. Ringtone Maker doesn't use the internet.

## 📝 Changelog

See [CHANGELOG.md](CHANGELOG.md).

## 📄 Licence

[MIT](LICENSE). Copyright (c) 2026 Jason Rhodes.

Uses [FFmpeg](https://ffmpeg.org), which is free and installed separately. Songs belong to their makers: make ringtones from music you own, for your own phone.

Created by Jason Rhodes, built with Claude (Anthropic).
