# foo_unison

Keeps your foobar2000 playlists the same on all your PCs. One PC is the leader, the others follow it over your
local network. The leader is only ever read from, never changed.

Works with foobar2000 1.6 and 2.x, 32 and 64-bit. Playlists are sent as file paths, so every PC needs to see your
music at the same paths (a shared network drive, say).

## Setup

1. Download `foo_unison.fb2k-component` from Releases and open it with foobar2000.
2. Go to Preferences > Tools > Unison.
3. On your main PC, set the role to **Leader** and hit Apply.
4. On the others, set it to **Follower** and hit Apply. It finds the leader by itself. If it doesn't, type the
   leader's IP or PC name (names need Windows 8 or newer).

That's it. Followers get a copy of every leader playlist and keep it updated within seconds. Your own playlists are
left alone. If Windows Firewall asks about foobar2000 on the leader, allow it.

## Good to know

- **Editing a synced playlist on a follower** is fine. Tracks you move, remove or add stay that way, and the
  leader's changes still come in. Anything else, like a rename, gets saved as a "(local)" copy instead. **Mirror
  options** changes this.
- **Changed your mind?** Right-click it in the Unison Playlist Manager and pick **Revert to leader**. It goes back
  to exactly the leader's copy and keeps following. A backup is saved first.
- **Deleting one on a follower** keeps it gone. Bring it back from **Decisions**.
- **Decisions** is where it asks you instead of guessing, like when you already have a playlist with the same name
  but different tracks.
- **Backups**: followers save playlists to `unison-backups` in the foobar2000 profile folder before changing anything
  big. They're normal `.fpl` files, so File > Load playlist brings one back.
- **Never sync** on the leader skips playlists by name. The Selection ones are on it already, and autoplaylists are
  never shared.
- **Network key** is optional. Followers need the same key to connect. It's a lock on the door, not encryption.
- **View > Unison Playlist Manager** is the normal playlist manager with a Sync column showing where each playlist
  stands.
- **On 1.x** it also saves your playlists a few minutes after you change them, so a crash doesn't lose them. 2.x does
  that on its own.

## Building

VS 2022 Build Tools with the C++ x86 and x64 toolsets, then:

```
powershell -ExecutionPolicy Bypass -File tools\build.ps1 -Package
```

The package lands in `build\package`. Design notes are in [docs/PLAN.md](docs/PLAN.md).

## Licence

MIT ([LICENSE](LICENSE)). The foobar2000 SDK and WTL in `third_party/` keep their own licences.
