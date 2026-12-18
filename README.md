# Minutes

A private meeting recorder for macOS. It records your microphone and everything your Mac plays, and transcribes both on your Mac, with your own notes beside the transcript. An AI you choose can answer questions about your meetings later.

![Minutes showing a meeting's transcript, with chapters, named speakers and playback. The meetings are made up.](docs/screenshot.png)

## Why

Many meeting recorders send a bot into the call and upload the audio. Minutes does neither: after a meeting you can find what was said and decided, and nothing had to leave your Mac to make that possible.

## Privacy

- **Recording, transcription, speakers and chapters all happen on this Mac.** No bot joins the call.
- **Meetings are plain files** in `~/Library/Application Support/Minutes/`, readable only by you.
- **Only an AI you ask can take text off the Mac**, to its own provider. With a model that runs on your Mac, nothing leaves. Hide a meeting or a folder from AI, or turn AI access off under *Settings → AI*.
- **Audio is kept** so you can play it back. *Settings → Recording* can discard it after transcription.

## Install

Needs macOS 26 or later on Apple silicon.

1. Download `Minutes.zip` from [Releases](https://github.com/panopticonism/minutes/releases), unzip it and drag **Minutes.app** into Applications.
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
claude mcp add --scope user minutes -- "/Applications/Minutes.app/Contents/MacOS/minutes-mcp"
```

AI apps can list, search and read meetings, save a summary and rename a meeting. They can't delete anything or change transcripts and notes.

## How it's built

A native SwiftUI app, using Apple's on-device speech model. A few decisions shaped it:

- **You and the call are recorded as two separate tracks.** The other side is your Mac's audio, taken with a Core Audio process tap rather than a bot or a screen recording, so your words and theirs are kept apart from the start.
- **Echoes are told apart by timing.** On speakers, the microphone also hears the other side. A repeated word only counts as an echo if it was said at that very moment, so a reply like "Yes, we can" isn't lost.
- **Changing headphones doesn't shift the transcript.** Each track is kept at one steady rate, with silence where a switch left a gap, so playback and text stay in step.
- **Minutes has no AI service of its own.** It runs the agent you already use, or a model on your Mac, and the MCP server it gives them opens no network connections.

## Build from source

Needs Xcode 26 or later.

```bash
./scripts/build-app.sh --install  # builds build/Minutes.app and copies it to ~/Applications
```

```bash
swift test
```

The first build downloads the speaker models (about 21 MB, checked against published SHA-256s). [Development notes](docs/development.md) cover the code's layout, releases and testing a recording without a microphone.

## License

[MIT](LICENSE).

## Credits

Speaker separation uses [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache-2.0), which includes [fastcluster](https://danifold.net/fastcluster.html) (BSD-2-Clause) and code based on [VBx](https://github.com/BUTSpeechFIT/VBx) (Apache-2.0), with Core ML models from [FluidInference/speaker-diarization-coreml](https://huggingface.co/FluidInference/speaker-diarization-coreml): modified Core ML conversions of [pyannote speaker-diarization-community-1](https://huggingface.co/pyannote/speaker-diarization-community-1), WeSpeaker embeddings and BUT Speech@FIT PLDA parameters, by pyannote, WeSpeaker, BUT Speech@FIT and Fluid Inference, licensed [CC-BY-4.0](https://creativecommons.org/licenses/by/4.0/). The license texts ship inside the app, in `Contents/Resources/Licenses/` and, for the models, `Contents/Resources/SpeakerModels/`.
