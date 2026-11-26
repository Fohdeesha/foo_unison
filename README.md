# foo_unison

A foobar2000 component that keeps playlists in step between several PCs. One foobar2000 is the main one and is only read from; the others find it on the local network and mirror its playlists.

## Status

Designed, not built yet. The design and the build plan are in [docs/PLAN.md](docs/PLAN.md).

## What it will do

- Mirror the main PC's playlists on other PCs within seconds of a change: new playlists, edits, renames, deletions
- Find the main PC automatically on the local network
- Leave a PC's own playlists alone; an edit to a mirrored playlist is kept as a separate local copy
- Skip generated playlists such as "Selection", and autoplaylists
- On foobar2000 1.x, save configuration and playlists to disk shortly after they change, so a crash does not lose them
- Work on foobar2000 1.6 and on 2.x, 32-bit and 64-bit

All PCs are expected to reach the music under the same paths, for example on one network drive.
