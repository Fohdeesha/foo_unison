# foo_unison

A foobar2000 component that keeps playlists in step between several PCs. One foobar2000 is the main one and is only read from; the others find it on the local network and mirror its playlists.

## Status

Being built, milestone by milestone, from the design and build plan in [docs/PLAN.md](docs/PLAN.md).

Working now:

- Crash protection on foobar2000 1.x (below)

Not built yet: everything about syncing playlists between PCs.

## Installing

Open `foo_unison.fb2k-component` with foobar2000 (double-click it, or Preferences > Components > Install), press
Apply and let foobar2000 restart. The component then shows as Unison under Preferences > Components, and its
settings are at Preferences > Tools > Unison.

## Crash protection on foobar2000 1.x

foobar2000 1.x writes its playlists and configuration to disk only when it closes, so a crash or a power cut loses
every playlist change made since it was started. Unison asks foobar2000 to save shortly after playlists change.

Settings, at Preferences > Tools > Unison:

- **Save configuration and playlists to disk after playlists change**: on by default.
- **Minutes to wait after the first unsaved change**: 5 by default, 1 to 1440. The save happens this long after the
  first change that has not been saved yet; further changes in that time do not push it back.
- **Also save every so many minutes, changed or not**: 60 by default, 0 turns it off. This catches settings changes
  that foobar2000 does not report to components.

The page shows when the last save happened. While nothing changes, nothing is written, apart from that slow
interval. A playlist changed less than the set number of minutes before a crash can still be lost.

foobar2000 2.x saves changes by itself, so there the settings are greyed out and Unison saves nothing.

## What it will do

- Mirror the main PC's playlists on other PCs within seconds of a change: new playlists, edits, renames, deletions
- Find the main PC automatically on the local network
- Leave a PC's own playlists alone; an edit to a mirrored playlist is kept as a separate local copy
- Skip generated playlists such as "Selection", and autoplaylists
- Work on foobar2000 1.6 and on 2.x, 32-bit and 64-bit

All PCs are expected to reach the music under the same paths, for example on one network drive.

## Building

Needs Visual Studio 2022 Build Tools with the C++ x86 and x64 toolsets. The foobar2000 SDK is in the repository
under `third_party/`.

```
powershell -ExecutionPolicy Bypass -File tools\build.ps1 -Package
```

This builds the SDK libraries, the component for 32-bit and 64-bit and the tests, runs the tests, and writes
`build\package\foo_unison.fb2k-component` with the debug symbols beside it in `build\package\pdb`.
