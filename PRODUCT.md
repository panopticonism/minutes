# Product

<!-- impeccable:product-schema 1 -->

## Platform

macos

Native SwiftUI app for macOS 26+ on Apple silicon. Not one of impeccable's recorded platforms; Apple HIG conventions apply (nearest reference: ios.md).

## Users

One person: the owner, a developer and knowledge worker, recording their own meetings (mostly English-language video calls on Zoom, Meet or Teams) on their own Mac.

## Product Purpose

Record a meeting, transcribe it on the Mac while it happens, keep the user's own notes beside the transcript, and let an AI the user chooses answer questions about past meetings later, inside the app. Success: after any meeting, the user can find what was said and decided, without anything having been uploaded to make that possible.

## Positioning

A private alternative to Granola and MacWhisper. Audio never leaves the Mac: it's captured with a Core Audio process tap (no bot joins the call) and transcribed by Apple's on-device speech model. The app runs no AI of its own: its Ask view drives the user's own agent (Claude Code, opencode, any CLI) or a model server on the Mac, and any MCP app can connect through a local stdio server. Every route sees only meetings the user hasn't hidden. Agent-agnostic by design: nothing is tied to one AI vendor.

## Operating Context

- Used two ways, both first-class: beside the call, often in a narrow window while typing notes; or started from the menu bar and ignored, with reading, searching and asking afterwards.
- **The user often shares their screen in meetings while Minutes is open.** Recording state and live transcript must be discreet and easy to tuck away; nothing should shout from a shared screen.
- Two voices per meeting: "Me" (the microphone) and "Them" (everyone on the call, via system audio; remote participants are not told apart).
- Live text arrives in two stages: volatile (still being recognized) and final.
- AIs read meetings through the same tools, under Ask in the sidebar or in any MCP app, and can save a summary and a title; summaries appear in the app.

## Capabilities and Constraints

- Record / stop (⇧⌘R, window toolbar, menu-bar extra), live two-speaker transcript, notes, folders to group meetings by type (an AI can read a whole folder), library grouped by day, full-text search, playback of kept audio from any transcript time, an Ask view in the sidebar with saved chats and a choice of engine, per-meeting and per-folder "Hide from AI", a global AI access switch, move to Trash, copy as Markdown, AI-written summaries.
- Settings: transcription language, keep audio (on by default), experimental macOS echo cancellation (off by default).
- Undecided: no calendar integration, no speaker diarization within "Them", no export besides copy.

## Brand Commitments

- Name: Minutes.
- Privacy is the top priority; everything runs locally. Copy says plainly what does and doesn't leave the Mac.
- Must not look like an AI startup (gradients, sparkles, purple glows), and must not be corporate and grey.

## Evidence on Hand

No real meetings yet; the library is empty. Any meeting content in screenshots or previews is synthetic and must be labelled as such. No customers, testimonials or metrics exist; don't invent any.

## Product Principles

1. Private by construction: what stays on the Mac is enforced in code, not promised in copy.
2. The record is the user's: transcripts and notes are never altered by an AI.
3. Discreet while recording, generous when reading.
4. A real Mac app: native controls and behaviour, with an identity of its own.

## Accessibility & Inclusion

Support Light and Dark appearance, Increase Contrast and Reduce Motion; speaker identity is never carried by colour alone.
