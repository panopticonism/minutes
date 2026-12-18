# Minutes

A privacy-first meeting recorder for macOS. It records your microphone and your Mac's audio, transcribes both live on the Mac, and keeps your own notes next to the transcript. Ask questions about your meetings in the app, or from any AI app that speaks MCP.

![Minutes showing a meeting's transcript, with chapters, named speakers and playback. The meetings are made up.](docs/screenshot.png)

## Privacy

- **Recording, transcription, speakers and chapters all happen on this Mac.** No bot joins the call.
- **Meetings are plain files** in `~/Library/Application Support/Minutes/`, readable only by you.
- **Only an AI you ask can take text off the Mac**, to its own provider. With a model that runs on your Mac, nothing leaves. Hide a meeting or a folder from AI, or turn AI access off under *Settings → AI*.
- **Audio is kept** so you can play it back. *Settings → Recording* can discard it after transcription.

## Install

Needs macOS 26 or later on Apple silicon.

1. Download `Minutes.zip` from the **Releases** page, unzip it and drag **Minutes.app** into Applications.
2. Open it. macOS refuses the first time, because the app isn't signed with an Apple developer account: click **Open Anyway** in **System Settings → Privacy & Security**.
3. Allow the microphone and **System Audio Recording Only** when Minutes asks.

## Use

Press **Record**, type notes while the transcript fills in, and press **Stop**. "Me" is you; "Them" is everyone else. The **?** at the bottom of the sidebar shows the shortcuts and a few tips.

- **Calls:** when a call starts, Minutes offers to record it, and can stop when the call ends. It can also name meetings from your calendar.
- **Transcript:** click a speaker to rename them, the pencil to correct words, and a time to play from there.
- **Speakers:** several people on the other side are told apart after the meeting, and recognized in later ones once named.
- **Chapters:** *Generate Chapters* splits a longer meeting by subject (needs Apple Intelligence).
- **Folders:** group meetings by type and ask questions across a whole folder.
- **Interruptions:** switch headphones whenever you like. After a crash, Minutes saves what was recorded the next time it opens.

## Ask about meetings

Press **⌘J** and pick an engine under the question box:

| Engine | What runs | Where meeting text goes |
|---|---|---|
| Claude Code | Your `claude`, with only the Minutes tools | Anthropic |
| opencode | Your `opencode`, with only the Minutes tools | That model's provider |
| Ollama or LM Studio | A model on this Mac, or one of Ollama's cloud models if you allow them | Nowhere, or Ollama for a cloud model |
| Custom command | Any other command-line agent | That agent's provider |

## Connect other AI apps

Minutes includes a local MCP server. *Settings → AI → Connect other apps* has the setup for each app, for example:

```bash
claude mcp add --scope user minutes -- "$HOME/Applications/Minutes.app/Contents/MacOS/minutes-mcp"
```

AI apps can list, search and read meetings, save a summary and rename a meeting. They can't delete anything or change transcripts and notes.

## Build from source

Needs Xcode 26 or later.

```bash
./scripts/build-app.sh --install  # builds build/Minutes.app and copies it to ~/Applications
```

```bash
swift test
```

```bash
./scripts/release.sh 0.1.0  # builds the tag v0.1.0 from GitHub and publishes it
```

The first build downloads the speaker models (about 21 MB, checked against published SHA-256s). macOS may ask for permissions again after a rebuild.

| Folder | What's in it |
|---|---|
| `Sources/MinutesCore` | Storage, transcripts and the MCP server's logic |
| `Sources/MinutesAudio` | Audio handling that needs no device |
| `Sources/Minutes` | The app |
| `Sources/minutes-mcp` | The MCP server's entry point |

To check recording without the window or a microphone, with a mono `me.wav` and `them.wav` in `/tmp/audio`:

```bash
open -W --env MINUTES_DATA_DIR=/tmp/minutes-test --stdout /dev/stdout build/Minutes.app --args --selftest-record 15 --play /tmp/audio
```

## Credits

Speaker separation uses [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache-2.0) with Core ML models from [FluidInference/speaker-diarization-coreml](https://huggingface.co/FluidInference/speaker-diarization-coreml): modified Core ML conversions of [pyannote speaker-diarization-community-1](https://huggingface.co/pyannote/speaker-diarization-community-1), WeSpeaker embeddings and BUT Speech@FIT PLDA parameters, by pyannote, WeSpeaker, BUT Speech@FIT and Fluid Inference, licensed [CC-BY-4.0](https://creativecommons.org/licenses/by/4.0/). Their LICENSE and NOTICE.md ship inside the app in `Contents/Resources/SpeakerModels/`.
