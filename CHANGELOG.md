# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), with versions numbered
`<major>.<minor>` and a two-digit minor (v1.00, v1.01 ... v1.10) to match the release folder names.

## [Unreleased]

## [1.03] - 2026-12-27

### Changed
- **Help** has a new look, like Download Queue Board's: buttons along the top for each topic (Getting started, Cutting, Saving and More), a big title for the page, headings in the app's colour, and lists with bullets and numbers so the steps are easier to follow. The wording is the same, just grouped into pages.

## [1.02] - 2026-12-26

### Changed
- Tidied the code: the few places where the app deliberately lets a small problem pass (for example when Windows has no light/dark setting to read) now say why. Nothing you see changes.
- Easier-to-see scrollbars in the light look: the scrollbar handle is darker, so it stands out from the page. The dark look is unchanged.

## [1.01] - 2026-12-25

### Changed
- **Help** now names every button: Make it louder (evens out the volume), Open ringtones folder, Open the song it came from and Remove from list (keep the file).

## [1.00] - 2026-12-18
First release.

### Added
- Song list from the music folder chosen in Settings (MP3, M4A, FLAC and WAV, all folders inside it; empty until you choose one), with a search box and a Clear button (Esc clears it too), Rescan, and the list from last time shown at once while the folder is read again.
- Open MP3... for a song from anywhere, and drag-and-drop of a song file onto the window.
- The song drawn as a waveform (FFmpeg reads it in the background as low-rate mono sound) with a time ruler, its title, artist and album from its tags.
- Start and end marks: drag them, drag across the waveform for a new part, type Start, End or Length (m:ss.s or seconds), or nudge a tenth of a second. Click to move the play line, double-click to play from there, Set start [ / Set end ] at the play line.
- Play selection (stops at the end mark and plays the fades), Play from start mark, Stop. Keys: Space play/stop, [ and ], F1.
- Fade in and fade out (0-10 seconds), shown on the waveform, and Make it louder (FFmpeg loudnorm).
- Save ringtone... as iPhone (.m4r, AAC 256k) or Android (.mp3, 192k), named after the song's title, in Documents\Ringtones unless Settings says otherwise. iPhone parts over 40 seconds get a warning and an offer to make them 40 seconds. Written to a .part file and renamed when finished.
- Ringtones made list (ringtones.json): play, open, show in folder, open the song it came from, remove from list (keeps the file), move to the Recycle Bin (asks first); missing files are marked. iPhone .m4r ringtones play in the app from a .m4a copy in %TEMP%\Ringtone Maker (cleared when the app closes), and Open offers Play it here or Show in folder when Windows has no program set for .m4r.
- FFmpeg found on the PATH or where winget, scoop or Chocolatey put it; if it's missing, a plain-words bar and Install FFmpeg (winget install Gyan.FFmpeg) with Look again.
- Lagoon colour (#00838F), Light / Dark / Follow Windows look, slim scroll bars, a solid multi-size taskbar icon (a white phone with a music note and sound waves), "Ringtone Maker v1.00" in the title bar, the app's own message boxes, Help (F1), About, Settings that stay open after Save, Windows 11 folder picker, and a window (1620 x 1080, bigger dialogs too) that remembers its size and place and is kept on screen.
- Settings and the ringtones list in %APPDATA%\Ringtone Maker; the remembered song list in %LOCALAPPDATA%\Ringtone Maker.
