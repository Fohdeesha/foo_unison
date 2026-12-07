# foo_unison

A foobar2000 component that keeps playlists the same across your PCs. One foobar2000 is the leader, the others
follow it and mirror its playlists over the local network. The leader is only ever read from.

Works on foobar2000 1.6 and 2.x, 32 and 64-bit, mixed however you like. Playlists travel as file paths, so every PC
needs to see the music at the same paths (a shared network drive, for example).

## Install

Grab `foo_unison.fb2k-component` from Releases, open it with foobar2000 and let it restart. Settings are under
Preferences > Tools > Unison.

## Leader

Set the role to **Leader** and hit Apply. That's it. Optional:

- **Network key**: followers need the same key to connect. It's only checked when they connect and nothing is
  encrypted, so treat it as a lock on the door, not a safe.
- **Never sync**: playlist names to leave out. "Selection" and "Library Viewer Selection" are in there already.
  Autoplaylists are never shared.

If Windows Firewall asks about foobar2000, allow it, or followers can't connect.

## Follower

Set the role to **Follower**. It searches the network and picks the leader if there's only one. If the search can't
find it, type its IP or computer name (`192.168.1.20`, `studio-pc`, `studio-pc:47816`). Names need Windows 8 or
newer. Hit Apply.

It then creates a copy of every shared playlist and keeps them updated within a few seconds of any change on the
leader. Your own playlists are never touched.

**Editing mirrors**: moving, removing or adding tracks in a mirror is fine, your changes stick and the leader's
later changes still come through. Anything else (like a rename) gets saved as a "(local)" copy and the mirror goes
back to the leader's version. **Mirror options** on the page turns that behaviour off per kind of change, and has
buttons to put things back to the leader's order or to exact copies.

**Deleting a mirror** keeps it gone (there's an option to let it come back). It shows up under **Decisions** with a
**Mirror again** button.

**Decisions** is where it asks you things instead of guessing: a playlist of yours with the same name but different
tracks (keep yours, replace it, or skip it), or the leader deleting a lot of playlists at once.

## Backups

Before a follower changes anything that matters it saves the playlists to `unison-backups` in the foobar2000 profile
folder (**Open backups** on the page): everything when it starts following a leader, and the affected playlists
before replacing or deleting them. They're plain `.fpl` files, so File > Load playlist brings one back. It keeps
the last 30 of each kind, and always the very first one.

## Playlist Manager

View > Unison Playlist Manager is the normal Playlist Manager plus a **Sync** column (synced, edited, offline,
held, decision on followers; shared or not shared on the leader). Hover a cell for details. It can also go in your
Default UI layout.

## Crash protection on 1.x

foobar2000 1.x only saves playlists when it closes, so a crash loses everything since. Unison saves a few minutes
after you change something (5 by default, plus every 60 minutes anyway). 2.x saves on its own, so this is off there.

## Building

Visual Studio 2022 Build Tools with the C++ x86 and x64 toolsets, then:

```
powershell -ExecutionPolicy Bypass -File tools\build.ps1 -Package
```

The package ends up in `build\package`. The design notes are in [docs/PLAN.md](docs/PLAN.md).

## Licence

MIT ([LICENSE](LICENSE)). The foobar2000 SDK and WTL in `third_party/` keep their own licences.
