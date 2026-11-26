# foo_unison

A foobar2000 component that keeps playlists in step between several PCs. One foobar2000 is the main one and is only read from; the others find it on the local network and mirror its playlists.

## Status

Being built, milestone by milestone, from the design and build plan in [docs/PLAN.md](docs/PLAN.md).

Working now:

- Crash protection on foobar2000 1.x (below)
- Playlist sync: a foobar2000 set to "Main PC" shares its playlists on the local network, and foobar2000s set to
  "Follower" mirror them (below)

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

## The main PC

Set **Role of this foobar2000** to **Main PC** at Preferences > Tools > Unison and press Apply. Nothing is opened on
the network while the role is Off, which is how the component starts.

- **Name shown to other PCs**: starts as the computer name.
- **TCP port of the main PC**: 47816 unless you change it. Other PCs connect to this port. They find the main PC
  with a broadcast on UDP port 47816; that port is under Preferences > Advanced > Tools > Unison and has to be the
  same on every PC.
- **Network key (optional)**: when set, only PCs with the same key are let in. The key itself is never sent, but
  playlists travel unencrypted, and the key is stored as plain text in foobar2000's configuration.
- **Never sync playlists with these names**: one name per line, upper and lower case treated alike. It starts with
  "Selection" and "Library Viewer Selection", the playlists that foobar2000 and some components fill by themselves.
  Autoplaylists are never shared either.

The page shows what the main PC is doing: the port it listens on, which PCs are connected and how many playlists
are shared, or why it cannot listen (for example because another program uses the port; it tries again every 30
seconds). The same events are written to the console.

The main PC is only read from. The one thing the component writes there is a hidden id on each shared playlist, so
that a rename or an edit is recognised as the same playlist.

If Windows Firewall is on, Windows asks once whether foobar2000 may accept connections when the main PC first
listens. The component does not wait for that answer and never touches the firewall itself; until it is allowed,
other PCs cannot connect and the page shows no connected PCs.

Up to 16 PCs can be connected at once. After an edit, connected PCs are told about two seconds after the last
change, or at most ten seconds after the first one while editing goes on.

## A follower

Set **Role of this foobar2000** to **Follower** at Preferences > Tools > Unison.

- **Main PC to follow**: press **Search** to list the main PCs that answer on the local network and pick one. The
  search takes about two seconds.
- **Its address, if the search does not find it**: for a main PC that the search cannot reach, type its address,
  for example `192.168.1.20` or `192.168.1.20:47816`, and leave the list on "Whichever main PC answers at the
  address below".
- **Network key**: the same key as on the main PC, if it has one.
- **A mirrored playlist deleted here comes back from the main PC**: off by default, so a mirror you delete on this
  PC stays gone.
- **Read the tags of new tracks in the background**: on by default. Tracks that arrive in a mirror are known to
  this foobar2000 only by their path until their tags are read.

After Apply the follower connects, creates a playlist for every playlist the main PC shares and fills it. From then
on it follows the main PC: new playlists, added, removed and reordered tracks, renames and deletions arrive a few
seconds after they happen there. The page shows which main PC it is connected to and how many playlists are
mirrored, or why it is not connected; it keeps trying by itself. **Sync now** drops the connection, connects again
and checks every mirror against the main PC.

A follower's own playlists are left alone. So are playlists whose names are on its "never sync" list, and the main
PC's tab order is not copied: new mirrors are added at the end.

If the main PC is closed, restarted or crashes, followers keep their mirrors as they are and connect again when it
is back.

### Editing or deleting a mirror on a follower

A mirror can be edited like any playlist. About a second and a half after the last change, the edited playlist is
kept as a copy named after it with "(local)" added, and the mirror is put back to what the main PC has. If the
mirror was the playlist on screen, the copy takes its place. A renamed mirror works the same way: the copy gets
your name and the mirror its old one.

A mirror you delete on a follower stays gone, unless the option above says otherwise. It is listed under
**Decisions** and comes back with **Mirror again**.

### Decisions

The **Decisions** button opens a window for the cases the component does not settle by itself. The page and the
console say when one is waiting.

- **A playlist of the same name already exists on the follower with other tracks.** Nothing happens to it until
  you choose: keep yours as a "(local)" copy beside the mirror, replace yours with the main PC's, or do not mirror
  that playlist on this PC. A playlist with the same name and the same tracks simply becomes the mirror.
- **The main PC removed five or more playlists at once, or more than a quarter of them.** They are kept until
  you choose **Delete them** or **Keep them**; kept ones become ordinary playlists. Fewer deletions are carried
  out without asking. A deleted mirror goes to foobar2000's own list of deleted playlists and can be restored
  from there.
- **Playlists not mirrored on this PC**, with **Mirror again**.

All PCs are expected to reach the music under the same paths, for example on one network drive. It works on
foobar2000 1.6 and on 2.x, 32-bit and 64-bit.

## Building

Needs Visual Studio 2022 Build Tools with the C++ x86 and x64 toolsets. The foobar2000 SDK is in the repository
under `third_party/`.

```
powershell -ExecutionPolicy Bypass -File tools\build.ps1 -Package
```

This builds the SDK libraries, the component for 32-bit and 64-bit and the tests, runs the tests, and writes
`build\package\foo_unison.fb2k-component` with the debug symbols beside it in `build\package\pdb`.
