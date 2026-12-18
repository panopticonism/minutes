# Minutes

A private meeting recorder for macOS, in the spirit of Granola and MacWhisper. It records your microphone and your Mac's audio, transcribes both live on the Mac, and keeps your own notes next to the transcript. Ask questions about meetings right in the app (Ask, at the top of the sidebar), using Claude Code, opencode, another agent or a model running on your Mac. Any MCP-capable AI app can read meetings too, through a local MCP server.

![Minutes showing a meeting's transcript, with chapters, named speakers and playback. The meetings are made up.](docs/screenshot.png)

## Privacy

- **Recording and transcription happen on this Mac.** Audio goes from Core Audio straight to Apple's on-device speech model (SpeechAnalyzer). The MCP server talks over stdio only and opens no port. Minutes' only network code is the Local model engine, which talks to a model server on this Mac and refuses any other address.
- **No bot joins the call.** "Them" is the Mac's audio, captured with a Core Audio process tap.
- **Audio is kept** with each meeting (`me.m4a`, `them.m4a`, owner-only) so you can play it back; click a time in the transcript to play from there. Turn off *Settings → Recording → Keep audio recordings* to discard it after transcription.
- **Files are owner-only** (folders 0700, files 0600) in `~/Library/Application Support/Minutes/`.
- **An AI is the one thing that can take text off the Mac.** When an AI reads a meeting, that text goes to its provider: Anthropic for Claude, OpenAI for Codex, and so on. With a local model it stays here. Hide a meeting (the eye button) or a whole folder (right-click it) to keep it from every AI, or turn AI access off under *Settings → AI*. The tools enforce all of these, so no assistant can get around them. Deleting a hidden folder keeps its meetings hidden.
- **Voices you name are remembered on this Mac.** Naming a speaker in a transcript saves a voiceprint (numbers from the speaker model, not audio) in `voices.json`, owner-only, so Minutes can name that person in later meetings. No AI tool reads it. Review or forget voices under *Settings → Recording → Known voices*, or turn recognition off there.
- **Chapters are made on this Mac** by Apple's on-device language model (Apple Intelligence), only when you ask. Like any AI, it's off for meetings hidden from AI and when AI access is off.
- **Speakers are told apart on this Mac.** The speaker models are bundled inside the app at build time and loaded from there; Minutes never downloads them or anything else.
- **Call detection and the calendar stay on this Mac.** Minutes notices a call by asking Core Audio which apps are using the microphone; it records nothing until you say so (or you set it to). Calendar naming is off until you turn it on, reads your calendars through EventKit and never changes them.
- macOS downloads the speech model from Apple once per language.

## Requirements

macOS 26 or later, on Apple silicon.

## Install

1. Download `Minutes.zip` from the latest release on this repository's **Releases** page.
2. Unzip it and drag **Minutes.app** into Applications.
3. Open it. Minutes isn't signed with an Apple developer account, so the first time macOS refuses: open **System Settings → Privacy & Security** and click **Open Anyway**.
4. Allow the microphone and **System Audio Recording Only** when Minutes asks.

To connect an AI app (Claude Desktop, Claude Code, Codex and others), copy its setup line from **Settings → AI**. To have Minutes start with your Mac, in the menu bar only, turn on **Settings → General → Open Minutes at login**.

## Build from source

Needs Xcode 26 or later (Swift 6.2).

```bash
git clone git@github.com:panopticonism/minutes.git
cd minutes
./scripts/build-app.sh --install  # builds build/Minutes.app and copies it to ~/Applications
```

Other commands:

```bash
./scripts/build-app.sh            # → build/Minutes.app
swift test                        # storage, MCP and chat tests
./scripts/release.sh 0.1.0        # builds the tag v0.1.0 from GitHub and publishes it as a release
```

The first build fetches the speaker models (about 21 MB, pinned to one revision and checked against published SHA-256s) into `Models/`, which isn't committed; `build-app.sh` bundles them into the app. The build also downloads the [FluidAudio](https://github.com/FluidInference/FluidAudio) source package; Minutes uses only its diarization part.

The app is ad-hoc signed. macOS ties permissions to the signature, so after a rebuild it may ask again for the microphone and "System Audio Recording Only".

## Use

1. Press **Record** (⇧⌘R, or use the menu-bar icon). Type notes in the box on the left while the live transcript fills in on the right. Afterwards the Notes tab is a page you can keep writing in.
2. Press **Stop**. The meeting is saved with your notes and the transcript ("Me" is you, "Them" is everyone on the call).
3. File meetings into folders by type (*New Folder* at the bottom of the folders column). Drag meetings onto a folder, use *Move to Folder* on a meeting, or record while a folder is open to file the new meeting there. Deleting a folder never deletes its meetings; they go to Unfiled.
4. Press **⌘J** and ask things like *"What did we decide about the launch in today's meeting?"* or, per folder, *"Across my Sales calls, what objections keep coming up?"* Summaries an AI saves show on the meeting's Summary tab.

**While recording:** Pause (⇧⌘P) stops both microphone and Mac audio until you resume; nothing in between is kept, and the timer and transcript skip the gap.

**Switching to headphones:** change the microphone or output whenever you like, also mid-recording. Minutes follows within about a second, and the moment it takes is kept as silence so the transcript's times stay right.

**In the menu bar:** bars next to the recording dot move with the sound being recorded and go flat when it's quiet. If a side isn't being recorded, a warning sign and "No mic", "No Mac audio" or "No sound" take their place. Click it to see each side on its own line.

**If a side stops recording:** Minutes keeps trying to bring it back, shows a card over whatever you're doing (left out of screen sharing) and says so in the menu bar. What was missed is noted on the saved meeting.

**Calls:** when Zoom, Teams, Webex, FaceTime, Slack, Discord, Skype or a browser (Meet and others) starts using the microphone, a small card asks whether to record. *Settings → Recording → Calls* can make it start recording by itself, or do nothing, and can stop the recording when the call ends: a card counts down 15 seconds first, with *Keep Recording* if you aren't done. That also works when you start recording up to five minutes before joining. Minutes has to be open to notice a call, if only in the menu bar; after your first recording it offers to open at login.

**Calendar:** turn on *Name meetings from my calendar* and a recording made during an event takes its title, and the invited people show under the title ("With Dana, Lars +1").

**Afterwards:** in the transcript, click a speaker label to say who said a line, add a speaker or rename one ("Them" → "Dana"); the pencil that appears when you point at a line (or right-click → *Edit Words*) corrects its words, and the rest of the line keeps its timing. When two people ended up in one line, put the cursor where the second one starts and choose *Split at Cursor*. When someone talks for a while, the text is split into paragraphs where they paused between sentences. The player has a speed menu (0.75×–2×).

**Several people on the other side:** after a meeting, Minutes listens to the saved audio of the other side and labels each line Speaker 1, Speaker 2, Speaker 3… (a "Finding speakers…" note shows while it works). Rename them from a speaker label. *Find Speakers* in a meeting's ⋯ menu does the same for older meetings, and *Settings → Recording* can turn it off. It needs the audio, so it doesn't run when *Keep audio recordings* is off.

**Chapters:** on a meeting longer than four minutes, *Generate Chapters* at the top of the transcript splits it by subject ("Q1 roadmap", "Pricing page", "Hiring"…), using Apple's on-device model, so nothing leaves the Mac. Click a chapter to go to it; titles also show in the transcript. *Redo Chapters* and *Remove Chapters* are in the meeting's ⋯ menu. It needs Apple Intelligence turned on. AI apps reading the meeting see the chapters too.

**Transcribe from Audio:** in a meeting's ⋯ menu, makes the transcript again from the saved audio, on this Mac. It replaces the current transcript, so edits to it are lost. Recordings made with 0.4.0 or earlier on a Bluetooth headset could be saved too fast, with an empty transcript; this puts them back to normal speed and keeps the first file as `them-original.m4a`.

**Go To (⌘K):** type a few letters of a meeting, folder or chat (or a date like "14 Dec", or a folder's name) and press Return to go there. With nothing typed it lists the most recent.

**Words and names:** *Settings → Recording → Words and names* takes one term per line. Apple's on-device model ignores custom-word hints, so Minutes corrects the text afterwards: close mishearings that aren't real words ("Kubernet's" → "Kubernetes") are fixed by sound, and `heard -> meant` lines fix exact phrases. Invited people's names are added automatically. Lists made later can be applied to a meeting with *Fix Words in Transcript* in its ⋯ menu.

On speakers instead of headphones, the mic also hears the other side. Minutes drops "Me" lines that repeat what "Them" said a moment earlier. macOS echo cancellation is an extra, experimental setting: on some audio setups it fails and leaves the mic silent, so it's off by default.

**If something goes wrong:** *Help → Show Log in Finder* (also in *Settings → General*) opens `Logs/minutes.log`. It notes what Minutes did and what failed: permissions, which kind of microphone and output were used, recordings starting and stopping, calls noticed, and errors. It never holds what was said, meeting titles, or names of people, folders or devices. It stays on this Mac, owner-only, and never takes more than about 2 MB.

## Ask about meetings

Select **Ask** at the top of the sidebar (or press ⌘J) to chat about your meetings in the main window. Chats are kept in the middle column. Name a folder to ask across it. *Ask About This Folder* (right-click a folder) and the *Ask* button on a meeting start a chat for you, and *Summarize with AI* on an empty Summary tab writes and saves a summary.

Pick the engine under the chat box or in *Settings → AI*:

| Engine | What runs | Where meeting text goes |
|---|---|---|
| Claude Code | `claude -p`, with your Claude login, given only the Minutes tools (no shell, files or web), and no session history kept | Anthropic |
| opencode | `opencode run --standalone`, with a config of Minutes' own that denies shell, edits and web | That model's provider (stays local with an Ollama model) |
| Local model | Any OpenAI-compatible server on this Mac: Ollama or LM Studio. Minutes calls the tools itself and refuses any address that isn't localhost | Nowhere |
| Custom command | Any CLI agent, e.g. `codex exec --skip-git-repo-check {prompt}` or `gemini -p {prompt}`. Connect Minutes to that agent first (below) | That agent's provider |

**Saved prompts:** type `/` in the question box to pick one (↑↓, Return or Tab), or use *Prompts* under the box. Edit them in *Settings → AI*; right-click a question you asked to save it.

**Citations:** answers link the moments they quote, like [12:04]. Clicking one opens the meeting's transcript at that line and plays from there. The links (`minutes://meeting/<id>?t=12:04`) also work from Claude Desktop answers.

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
Sources/MinutesAudio/  audio handling that needs no device: one steady track across device changes (unit-tested)
Sources/Minutes/       SwiftUI app: Audio/ (mic, system tap, SpeechAnalyzer), Model/, Views/
Sources/minutes-mcp/   stdio entry point bundled at Minutes.app/Contents/MacOS/minutes-mcp
```

Each meeting is a folder: `meeting.json`, `transcript.json`, `notes.md`, `summary.md`, `chapters.json` (and `me.m4a`/`them.m4a` if audio is kept).

To check audio and transcription without the UI:

```bash
open -W --env MINUTES_DATA_DIR=/tmp/minutes-test --stdout /dev/stdout build/Minutes.app --args --selftest-record 15
```

## Credits

Speaker separation uses [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache-2.0) with Core ML models from [FluidInference/speaker-diarization-coreml](https://huggingface.co/FluidInference/speaker-diarization-coreml): modified Core ML conversions of [pyannote speaker-diarization-community-1](https://huggingface.co/pyannote/speaker-diarization-community-1), WeSpeaker embeddings and BUT Speech@FIT PLDA parameters, by pyannote, WeSpeaker, BUT Speech@FIT and Fluid Inference, licensed [CC-BY-4.0](https://creativecommons.org/licenses/by/4.0/). Their LICENSE and NOTICE.md ship inside the app in `Contents/Resources/SpeakerModels/`.
