# Minutes

A private meeting recorder for macOS, in the spirit of Granola and MacWhisper. It records your microphone and your Mac's audio, transcribes both live on the Mac, and keeps your own notes next to the transcript. Ask questions about meetings right in the app (Ask, at the top of the sidebar), using Claude Code, opencode, another agent or a model running on your Mac. Any MCP-capable AI app can read meetings too, through a local MCP server.

## Privacy

- **Recording and transcription happen on this Mac.** Audio goes from Core Audio straight to Apple's on-device speech model (SpeechAnalyzer). The MCP server talks over stdio only and opens no port. Minutes' only network code is the Local model engine, which talks to a model server on this Mac and refuses any other address.
- **No bot joins the call.** "Them" is the Mac's audio, captured with a Core Audio process tap.
- **Audio is kept** with each meeting (`me.m4a`, `them.m4a`, owner-only) so you can play it back; click a time in the transcript to play from there. Turn off *Settings → Recording → Keep audio recordings* to discard it after transcription.
- **Files are owner-only** (folders 0700, files 0600) in `~/Library/Application Support/Minutes/`.
- **An AI is the one thing that can take text off the Mac.** When an AI reads a meeting, that text goes to its provider: Anthropic for Claude, OpenAI for Codex, and so on. With a local model it stays here. Hide a meeting (the eye button) or a whole folder (right-click it) to keep it from every AI, or turn AI access off under *Settings → AI*. The tools enforce all of these, so no assistant can get around them. Deleting a hidden folder keeps its meetings hidden.
- macOS downloads the speech model from Apple once per language.

## Requirements

macOS 26 or later, on Apple silicon. Xcode or the Swift 6 toolchain to build.

## Build

```bash
./scripts/build-app.sh            # → build/Minutes.app
./scripts/build-app.sh --install  # also copies to ~/Applications
swift test                        # storage, MCP and chat tests
```

The app is ad-hoc signed. macOS ties permissions to the signature, so after a rebuild it may ask again for the microphone and "System Audio Recording Only".

## Use

1. Press **Record** (⇧⌘R, or use the menu-bar icon). Type notes in the box on the left while the live transcript fills in on the right. Afterwards the Notes tab is a page you can keep writing in.
2. Press **Stop**. The meeting is saved with your notes and the transcript ("Me" is you, "Them" is everyone on the call).
3. File meetings into folders by type (*New Folder* at the bottom of the folders column). Drag meetings onto a folder, use *Move to Folder* on a meeting, or record while a folder is open to file the new meeting there. Deleting a folder never deletes its meetings; they go to Unfiled.
4. Press **⌘J** and ask things like *"What did we decide about the launch in today's meeting?"* or, per folder, *"Across my Sales calls, what objections keep coming up?"* Summaries an AI saves show on the meeting's Summary tab.

On speakers instead of headphones, the mic also hears the other side. Minutes drops "Me" lines that repeat what "Them" said a moment earlier. macOS echo cancellation is an extra, experimental setting: on some audio setups it fails and leaves the mic silent, so it's off by default.

## Ask about meetings

Select **Ask** at the top of the sidebar (or press ⌘J) to chat about your meetings in the main window. Chats are kept in the middle column. Name a folder to ask across it. *Ask About This Folder…* (right-click a folder) and *Ask About This Meeting…* (the meeting's ⋯ menu) start a chat for you, and *Summarize with AI* on an empty Summary tab writes and saves a summary.

Pick the engine under the chat box or in *Settings → AI*:

| Engine | What runs | Where meeting text goes |
|---|---|---|
| Claude Code | `claude -p`, with your Claude login, given only the Minutes tools (no shell, files or web), and no session history kept | Anthropic |
| opencode | `opencode run --standalone`, with a config of Minutes' own that denies shell, edits and web | That model's provider (stays local with an Ollama model) |
| Local model | Any OpenAI-compatible server on this Mac: Ollama or LM Studio. Minutes calls the tools itself and refuses any address that isn't localhost | Nowhere |
| Custom command | Any CLI agent, e.g. `codex exec --skip-git-repo-check {prompt}` or `gemini -p {prompt}`. Connect Minutes to that agent first (below) | That agent's provider |

Every engine reads meetings through the same tools, so hidden meetings and folders and the AI access switch apply to all of them. Chats are saved in `Chats/` in the data folder, owner-only.

## Connect other AI apps

Minutes is a standard stdio MCP server, so any MCP client can use it: Claude Desktop, Claude Code, Codex, Gemini CLI, opencode, Cursor, VS Code, LM Studio and others. *Settings → AI → Connect other apps* has the exact snippet for each, and *Add to Claude Desktop* does it for you. For example:

```bash
claude mcp add --scope user minutes -- "$HOME/Applications/Minutes.app/Contents/MacOS/minutes-mcp"
```

```bash
codex mcp add minutes -- "$HOME/Applications/Minutes.app/Contents/MacOS/minutes-mcp"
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

There's no delete tool, no AI can create, rename or move folders, and transcripts and notes can't be changed through MCP.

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
