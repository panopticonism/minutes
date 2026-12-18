# Developing Minutes

## Layout

| Folder | What's in it |
|---|---|
| `Sources/MinutesCore` | Storage, transcripts and the MCP server's logic |
| `Sources/MinutesAudio` | Audio handling that needs no device |
| `Sources/Minutes` | The app |
| `Sources/minutes-mcp` | The MCP server's entry point |

## Test a recording

To check recording without the window or a microphone, with a mono `me.wav` and `them.wav` in `/tmp/audio`:

```bash
open -W --env MINUTES_DATA_DIR=/tmp/minutes-test --stdout /dev/stdout build/Minutes.app --args --selftest-record 15 --play /tmp/audio
```

macOS may ask for permissions again after a rebuild.

## Release

1. Raise `CFBundleShortVersionString` and `CFBundleVersion` in `Resources/Info.plist`, and push that to `main`.
2. Run the script with the same version:

```bash
./scripts/release.sh 1.2.3
```

It clones `main` from GitHub, runs the tests and builds the app. Only then does it create the tag `v1.2.3` and publish `Minutes.zip`. Local changes are never included.
