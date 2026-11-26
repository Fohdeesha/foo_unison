# foo_unison

A foobar2000 component that keeps playlists in step between several PCs. One foobar2000 is the main one and is only read from; the others find it on the local network and mirror its playlists.

## Status

Being built, milestone by milestone, from the design and build plan in [docs/PLAN.md](docs/PLAN.md). So far the
component only loads and shows its name and version; it does not sync anything yet.

## Building

Needs Visual Studio 2022 Build Tools with the C++ x86 and x64 toolsets. The foobar2000 SDK is in the repository
under `third_party/`.

```
powershell -ExecutionPolicy Bypass -File tools\build.ps1 -Package
```

This builds the SDK libraries, the component for 32-bit and 64-bit and the tests, runs the tests, and writes
`build\package\foo_unison.fb2k-component` with the debug symbols beside it in `build\package\pdb`.

## What it will do

- Mirror the main PC's playlists on other PCs within seconds of a change: new playlists, edits, renames, deletions
- Find the main PC automatically on the local network
- Leave a PC's own playlists alone; an edit to a mirrored playlist is kept as a separate local copy
- Skip generated playlists such as "Selection", and autoplaylists
- On foobar2000 1.x, save configuration and playlists to disk shortly after they change, so a crash does not lose them
- Work on foobar2000 1.6 and on 2.x, 32-bit and 64-bit

All PCs are expected to reach the music under the same paths, for example on one network drive.
