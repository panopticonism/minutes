# Minutes

A private meeting recorder for macOS, in the spirit of Granola and MacWhisper. It records your microphone and your Mac's audio, transcribes both live on the Mac, and keeps your own notes next to the transcript. Claude reads meetings through a local MCP server, so you can ask questions about them in Claude Desktop or Claude Code.

## Privacy

- **Recording and transcription happen on this Mac.** Audio goes from Core Audio straight to Apple's on-device speech model (SpeechAnalyzer). Minutes has no network code. The MCP server talks over stdio only and opens no port.
- **No bot joins the call.** "Them" is the Mac's audio, captured with a Core Audio process tap.
- **Audio isn't kept** unless you turn on *Settings → Recording → Keep audio recordings*.
- **Files are owner-only** (folders 0700, files 0600) in `~/Library/Application Support/Minutes/`.
- **Claude is the one thing that leaves the Mac.** When you ask Claude about a meeting, the text it reads is sent to Anthropic as part of that conversation. You can hide a meeting (the eye button) or a whole folder (right-click it), which makes it invisible to Claude, or turn Claude off under *Settings → Claude*. The server enforces all of these, so Claude can't get around them. Deleting a hidden folder keeps its meetings hidden.
- macOS downloads the speech model from Apple once per language.

## Requirements

macOS 26 or later, on Apple silicon. Xcode or the Swift 6 toolchain to build.

## Build

```bash
./scripts/build-app.sh            # → build/Minutes.app
./scripts/build-app.sh --install  # also copies to ~/Applications
swift test                        # storage + MCP tests
```

The app is ad-hoc signed. macOS ties permissions to the signature, so after a rebuild it may ask again for the microphone and "System Audio Recording Only".

## Use

1. Press **Record** (⇧⌘R, or use the menu-bar icon). Type notes on the left while the live transcript fills in on the right.
2. Press **Stop**. The meeting is saved with your notes and the transcript ("Me" is you, "Them" is everyone on the call).
3. File meetings into folders by type (*New Folder* at the bottom of the folders column). Drag meetings onto a folder, use *Move to Folder* on a meeting, or record while a folder is open to file the new meeting there. Deleting a folder never deletes its meetings; they go to Unfiled.
4. In Claude, ask things like *"What did we decide about the launch in today's meeting?"* or *"Summarize my latest meeting and save it to Minutes"*. Ask per folder too: *"Across my Sales calls, what objections keep coming up?"* The summary then shows on the meeting's Summary tab.

On speakers instead of headphones, the mic also hears the other side. Minutes drops "Me" lines that repeat what "Them" said a moment earlier. macOS echo cancellation is an extra, experimental setting: on some audio setups it fails and leaves the mic silent, so it's off by default.

## Connect Claude

In the app: *Settings → Claude → Add to Claude Desktop*, then restart Claude Desktop. For Claude Code:

```bash
claude mcp add --scope user minutes -- "$HOME/Applications/Minutes.app/Contents/MacOS/minutes-mcp"
```

| Tool | What it does |
|---|---|
| `list_folders` | The folders, with meeting counts (hidden folders left out) |
| `read_folder` | Every meeting in a folder as markdown, for questions across them. Summaries and notes by default; transcripts on request; capped at about 100k tokens |
| `list_meetings` | Newest first, optional `folder` and `from`/`to` dates |
| `get_meeting` | Summary, notes and transcript as markdown (`id: "latest"` works) |
| `search_meetings` | Every word must match; case- and accent-insensitive; optional `folder` |
| `save_summary` | Writes `summary.md`. Never touches the transcript or notes |
| `set_meeting_title` | Renames a meeting |

There's no delete tool, Claude can't create, rename or move folders, and transcripts and notes can't be changed through MCP.

## Layout

```
Sources/MinutesCore/   storage, transcript formatting, MCP request handling (unit-tested)
Sources/Minutes/       SwiftUI app: Audio/ (mic, system tap, SpeechAnalyzer), Model/, Views/
Sources/minutes-mcp/   stdio entry point bundled at Minutes.app/Contents/MacOS/minutes-mcp
```

Each meeting is a folder: `meeting.json`, `transcript.json`, `notes.md`, `summary.md` (and `me.m4a`/`them.m4a` if audio is kept).

To check audio and transcription without the UI:

```bash
open -W --env MINUTES_DATA_DIR=/tmp/minutes-test --stdout /dev/stdout build/Minutes.app --args --selftest-record 15
```
