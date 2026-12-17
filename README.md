<p align="center">
  <img src="Resources/Lectern.png" width="160" alt="Lectern app icon">
</p>

<h1 align="center">Lectern</h1>

Lectern is a teleprompter for the Mac. It shows a script one sentence at a time, listens while you speak and moves on by itself when a sentence is done. The words you have said turn bright one by one, like lyrics in Apple Music. If you like, it records camera and microphone at the same time and puts the takes together into one video.

You don't have to read word for word. Lectern moves on when you reach the end of the line, read straight into the next one, or have said about as much as is written and pause. Slipped up? Just say the sentence again from the start. Lectern notices the restart and keeps only the last take. Long pauses before a sentence are cut down to a normal one, and the video is put together without re-encoding.

While you speak, three small meters next to the text show your pace in words per minute, the pitch of your voice and how loud you are, each against a target range. The timeline at the bottom has one piece per sentence; hover over one to see its take, click it to record it again.

The app's interface is in German.

## Scripts

A script is a plain text file (.txt or .md):

```
# Anna

Our topic is the history of the printing press. It begins in Mainz around 1450.

# Ben, after the intro

Johannes Gutenberg printed his first Bible there.
```

Each sentence becomes one line, and an empty line separates paragraphs. Lines starting with `#` are headings and are not read out. The part of a heading before the first comma is the speaker's name. Under "Person" you can choose to see only one speaker's sentences.

Every script gets a project folder in `~/Movies/Lectern` with a copy of the script, the raw takes and the finished video. Lectern saves after every sentence, so after a crash it continues where you were.

## Video next to the text

A project can have a piece of video for each sentence, for example the part of a presentation the text will later be played over. It runs silently next to the camera while you speak, so you can see which pictures you are talking to.

These clips are set up by Claude or Codex over MCP. The helper ships inside the app, and the project list has buttons to connect it to Claude and Codex. By hand:

```
claude mcp add --scope user lectern -- /Applications/Lectern.app/Contents/MacOS/lectern-mcp
codex mcp add lectern -- /Applications/Lectern.app/Contents/MacOS/lectern-mcp
```

It has four tools: `list_projects`, `create_project` (a project from a script), `get_project` and `set_video_segments` (which stretch of which video file belongs to which lines). It writes only to the project folders.

## Install

You need macOS 26 or later. Download `Lectern.dmg` from [Releases](https://github.com/sebr1001/lectern/releases) and drag Lectern into Applications. The app isn't notarized by Apple, so macOS blocks it the first time. Open System Settings, go to Privacy & Security, and click Open Anyway next to the note about Lectern.

## Privacy

Speech is recognized by Apple's speech recognition, on the Mac for every language that supports it. Recordings, scripts and voice measurements stay in the project folders in `~/Movies/Lectern`, and Lectern itself sends nothing anywhere. The MCP helper only runs when Claude or Codex start it, and it writes only to the project folders.

## Limits

Lectern listens in the language the script is written in, one language per script. If the first three words of a sentence come up again inside it or in the next sentence, it can't tell a restart from the text; press Nochmal (arrow up) instead. Starting over from the middle of a sentence keeps both attempts in the video. The transparent background is saved as HEVC with alpha, which Final Cut Pro and Motion can read but iMovie can't.

## Building from source

```
./build.sh
```

builds Lectern with its MCP helper and puts it in `/Applications`. With `--no-install` it stays in `build/`. `swift test` runs the tests.
