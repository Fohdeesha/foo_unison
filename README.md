# foo_unison

A foobar2000 component that keeps playlists in step between several PCs. One foobar2000 is the leader and is only
read from; the others, its followers, find it on the local network and mirror its playlists.

It works on foobar2000 1.6 and 2.x, 32-bit and 64-bit, and a leader and its followers may run different ones.
All PCs are expected to reach the music under the same paths, for example on one network drive: playlists travel
as track locations, not as music.

It also protects foobar2000 1.x against losing playlist changes in a crash (below).

The design and build plan is [docs/PLAN.md](docs/PLAN.md).

## Installing

Download `foo_unison.fb2k-component` from the repository's Releases page and open it with foobar2000 (double-click
it, or Preferences > Components > Install), press Apply and let foobar2000 restart. The component then shows as
Unison under Preferences > Components, and its settings are at Preferences > Tools > Unison.

## Crash protection on foobar2000 1.x

foobar2000 1.x writes its playlists and configuration to disk only when it closes, so a crash or a power cut loses
every playlist change made since it was started. Unison asks foobar2000 to save shortly after playlists change.

Settings, at Preferences > Tools > Unison:

- **Save configuration and playlists to disk after playlists change**: on by default.
- **Minutes to wait after the first unsaved change**: 5 by default, 1 to 1440. The save happens this long after the
  first change that has not been saved yet; further changes in that time do not push it back. Tracks added to,
  removed from or moved in an autoplaylist or a playlist named on the never-sync list ("Selection" and "Library
  Viewer Selection" at first) do not count as a change, since those playlists fill themselves as you click around;
  they are saved with the next save or at the interval below.
- **Also save every so many minutes, changed or not**: 60 by default, 0 turns it off. This catches settings changes
  that foobar2000 does not report to components.

The page shows when the last save happened. While nothing changes, nothing is written, apart from that slow
interval. A playlist changed less than the set number of minutes before a crash can still be lost. Pressing Apply on
the page also saves once, so a role just chosen survives a crash.

foobar2000 2.x saves changes by itself, so there the settings are greyed out and Unison does not save playlists.
It only asks 2.x to write its configuration after Unison's own settings change or Apply is pressed, which 2.x would
otherwise keep in memory until it closes.

## The leader

Set **Role of this foobar2000** to **Leader** at Preferences > Tools > Unison and press Apply. Nothing is opened on
the network while the role is Off, which is how the component starts.

- **Name shown to other PCs**: starts as the computer name.
- **TCP port of the leader**: 47816 unless you change it. Other PCs connect to this port. They find the leader
  with a broadcast on UDP port 47816; that port is under Preferences > Advanced > Tools > Unison and has to be the
  same on every PC.
- **Network key (optional)**: when set, only PCs with the same key are let in. The key itself is never sent and is
  stored as plain text in foobar2000's configuration. It is checked only when a PC connects: what travels afterwards
  is neither encrypted nor signed, so on a network you do not trust, someone who can intercept the traffic could
  read the playlists or change what a follower receives, and a recording of one connection is enough to try keys
offline, so a long key is better than a short one. Without a key, a follower trusts whichever leader answers; such a
leader could also list tracks on a network share of its own, which the follower opens when it reads tags in the
background.
  A PC that gives a wrong key is turned away for a second, then for twice as long after each further wrong key up
  to a minute, and one address can hold at most 4 connections. A follower that has a key does not connect to a
  leader without one.

A leader serves up to 16 followers. A follower whose connection died without a word does not hold its place: when it
connects again it replaces its old connection.
- **Never sync playlists with these names**: one name per line, upper and lower case treated alike. It starts with
  "Selection" and "Library Viewer Selection", the playlists that foobar2000 and some components fill by themselves.
  Autoplaylists are never shared either.

The page shows what the leader is doing: the port it listens on, which PCs are connected and how many playlists
are shared, or why it cannot listen (for example because another program uses the port; it tries again every 30
seconds). The same events are written to the console.

The leader is only read from. The one thing the component writes there is a hidden id on each shared playlist, so
that a rename or an edit is recognised as the same playlist.

Each foobar2000 also has a hidden id of its own, by which followers recognise their leader. A foobar2000 profile
copied to another PC, or kept through a Windows reinstall, makes itself a new id the first time it starts there, so
two PCs never share one. If that happens to the leader, choose it again once on each follower: their mirrors are then
paired with its playlists by name, identical ones simply continue, and ones holding changes of yours are listed under
**Decisions**.

A playlist that cannot be sent (more than a million tracks, a track location longer than 32,768 bytes, more than
256 MB of track locations in all, or a name longer than 1,024 bytes) is reported once in the console, and followers
keep their copy of it as it is until it can be sent again.

If Windows Firewall is on, Windows asks once whether foobar2000 may accept connections when the leader first
listens ("Allow access" needs an administrator). The component does not wait for that answer and never touches
the firewall itself; until it is allowed, other PCs cannot connect and the page shows no connected PCs, while a
follower's page says the leader gives no answer and that its firewall may be the reason. Followers never cause
that question. If the question is cancelled or left unanswered, Windows adds its own rules that block foobar2000
and does not ask again: open Windows Defender Firewall, "Allow an app or feature through Windows Defender
Firewall", and tick foobar2000 for the network the PCs share (or remove the blocking foobar2000 entries under
Inbound Rules in its advanced settings). Windows may show the question for foobar2000 2.x even when foobar2000 is
already allowed; answering it changes nothing then. It has been tried with the firewall on, off, on without its
notices, and with the firewall service stopped and disabled: foobar2000 starts, syncs where Windows lets it and
closes as it does without the component.

Up to 16 PCs can be connected at once. After an edit, connected PCs are told about two seconds after the last
change, or at most ten seconds after the first one while editing goes on.

## A follower

Set **Role of this foobar2000** to **Follower** at Preferences > Tools > Unison.

- **Leader to follow**: choosing Follower searches the local network by itself, and **Search** searches again.
  When exactly one leader answers and none was chosen before, it is picked for you; with more, pick one. The
  search takes about two seconds.
- **Its address, if the search does not find it**: for a leader that the search cannot reach, type its IP address
  or its name, for example `192.168.1.20`, `192.168.1.20:47816`, `studio-pc` or `studio-pc.lan:47816`, and leave the
  list on "The address typed below". A name is looked up each time the follower connects, so it keeps working when
  the leader's IP address changes. Looking up names needs Windows 8 or newer; on Windows 7 type the IP address.
- **Network key**: the same key as on the leader, if it has one.
- **A mirrored playlist deleted here comes back from the leader**: off by default, so a mirror you delete on this
  PC stays gone.
- **Read the tags of new tracks in the background**: on by default. Tracks that arrive in a mirror are known to
  this foobar2000 only by their path until their tags are read. Only files (and tracks inside archives) are read;
  streams and CD tracks are left until they are played.

After Apply the follower connects, creates a playlist for every playlist the leader shares and fills it. From then
on it follows the leader: new playlists, added, removed and reordered tracks, renames and deletions arrive a few
seconds after they happen there. The page shows which leader it is connected to and how many playlists are
mirrored, or why it is not connected; it keeps trying by itself. **Sync now** drops the connection, connects again
and checks every mirror against the leader.

A follower's own playlists are left alone. So are playlists whose names are on its "never sync" list, and the
leader's tab order is not copied: new mirrors are added at the end.

If the leader is closed, restarted or crashes, followers keep their mirrors as they are and connect again when it
is back.

### Backups

A follower saves playlists to files before it changes anything that could be missed later:

- every playlist it has, when it becomes a follower or is set to follow another leader, before anything is synced
  (for a leader given by its address, once it has been reached: an address where nothing answers, or the same
  leader at another address, makes no new backup);
- its own playlists that are about to become mirrors (one of the same name with the same tracks, an empty one, or
  one you chose **Replace mine** for);
- mirrors it is about to delete because the leader deleted them;
- mirrors with changes of yours, before **Make exact copies again** (below).

Each backup is a folder named with the date, time and reason, for example `2026-11-26 19-05-12 before following`,
in `unison-backups` in foobar2000's profile folder; **Open backups** on the page opens it. Each playlist is one
`.fpl` file named after it, with characters Windows does not allow in file names replaced by `_` and very long names
shortened. To bring one back, use File > Load playlist and pick the file. Each kind of backup keeps its newest 30
and older ones of that kind are removed, so backups made before deletions never push out one made before your own
playlists were taken over. The oldest "before following" backup, which holds your playlists as they were before
Unison changed anything, is never removed and does not count among the 30. A backup just written is never the one
removed, even when the PC's clock was set back, and files of your own in that folder are left alone.

Until a backup is on disk, nothing it covers is changed. If it cannot be saved (the disk is full, or the folder
cannot be written), the page and the console say so, and the follower tries again every 30 seconds; after a
failed first backup it changes nothing at all until one succeeds.

### Editing or deleting a mirror on a follower

A mirror can be edited like any playlist. Three options, all on by default, keep your changes in the mirror itself;
they are in the window that **Mirror options** on the page opens:

- **Moving tracks around in a mirror does not split it off as a local copy**: the mirror keeps your order. Tracks the
  leader adds later go right after the track they follow on the leader, and a new order on the leader does not
  change yours.
- **Removing tracks from a mirror does not split it off as a local copy**: a track you removed stays out, however
  often the leader sends the playlist again, until the leader removes it too. Where a track is in the playlist
  twice, the one you removed is the one that stays out.
- **Adding tracks to a mirror does not split it off as a local copy**: a track you added stays in, after the track it
  followed when you added it. If the leader adds the same track, it is there once, where you put it, and it stays
  if the leader later removes it again.

Removing a track and adding it back somewhere else is a move: the mirror keeps your order from then on (with moving
switched off, it is kept as a copy instead). Adding it back where it was simply undoes the removal.

Everything else the leader does still arrives. The same window has two buttons for every mirror on this PC: **Use the
leader's order** puts tracks back in the leader's order and keeps your removed and added tracks as they are; **Make
exact copies again** makes every mirror with changes of yours an exact copy of the leader's playlist again, after
saving each one to a backup.

A change that one of these options does not cover (with an option switched off, or a rename) is kept as a copy named
after the mirror with "(local)" added, about a second and a half after the last change, and the mirror is put back
to what the leader has. If the mirror was the playlist on screen, the copy takes its place. A renamed mirror works
the same way: the copy gets your name and the mirror its old one. A change made while the component was not running
is also kept as a copy, because there is no record of what the mirror looked like before it. An edit that leaves the
mirror exactly as the leader has it makes no copy: the mirror is simply an exact copy again. While the leader cannot
be reached, a mirror that already gave up a copy and waits for the leader is not copied again at every further edit:
the copy of its latest state is made once the leader is back.

When the leader deletes a playlist whose mirror holds changes of yours, those changes are kept as a "(local)" copy
before the mirror goes. A mirror that another component locks (an autoplaylist, for example) is left as it is until it
is unlocked. If something keeps changing a mirror right after it is put back, so that 3 copies are made within 10
minutes, that mirror is left alone; the page and the console say so, and **Sync now** or a restart tries again.

A mirror you delete on a follower stays gone, unless the option above says otherwise. It is listed under
**Decisions** and comes back with **Mirror again**. This holds also for a mirror deleted while the PC was not
following: Unison notes which mirrors there were when following stopped (the role set to Off, or foobar2000 closed),
and ones missing at the next start stay gone the same way. After a crash there is no such note, and mirrors deleted
since come back.

### Decisions

The **Decisions** button opens a window for the cases the component does not settle by itself. The page and the
console say when one is waiting.

- **A playlist of the same name already exists on the follower with other tracks.** Nothing happens to it until
  you choose: keep yours as a "(local)" copy beside the mirror, replace yours with the leader's, or do not mirror
  that playlist on this PC. **Keep all mine as local copies**, **Replace all mine** and **Mirror none of them**
  answer every listed playlist at once; Replace all mine asks first, and each playlist it replaces is saved to a
  backup. A playlist with the same name and the same tracks, or an empty one, simply becomes the mirror. Where
  several playlists share a name on both PCs, each of the leader's is matched first with one of yours that holds
  the same tracks, whatever the order.
- **The leader removed five or more playlists at once, or more than a quarter of them.** They are kept until
  you choose **Delete them** or **Keep them** ("it" when there is one); kept ones become ordinary playlists. Fewer
  deletions are carried out without asking. A deleted mirror is saved to a backup first (above), and also goes to
  foobar2000's own list of deleted playlists, from which it can be restored. An answer is remembered if the
  connection drops before the deletions are done.
- **Playlists not mirrored on this PC**, with **Mirror again**.

The window opens only from the button, never by itself, so it cannot get in the way of a program running full
screen.

## The Unison Playlist Manager

View > Unison Playlist Manager opens a copy of foobar2000's own Playlist Manager with one more column, **Sync**, that
says what Unison does with each playlist. It can also be placed in a Default UI layout as an element of the same
name. Its columns, menus, keys, renaming, moving playlists by dragging, dropping files onto it and the clipboard
work as in the built-in one; the Sync column is switched on and off with the others by right-clicking the header.
One difference: a copy of a playlist pasted or dropped into it is an ordinary playlist, so the original stays the
mirror (or, on the leader, stays the playlist followers mirror). A playlist cut and pasted is still the same one.

On a follower:

- **synced**: a mirror that is the same as the leader's playlist as it last arrived. A change on the leader shows
  up a few seconds later, so for those seconds a mirror can say synced while the newer version is on its way.
- **edited**: a mirror holding tracks moved, removed or added on this PC (see the mirror options above).
- **offline**: a mirror while the leader cannot be reached.
- **held**: a mirror left as it is: locked by another component, changed again and again after it was put back,
  named on the never-sync list, or one the leader cannot send.
- **decision**: a playlist waiting under Decisions.
- Nothing for this PC's own playlists, "(local)" copies included.

On the leader, **shared** marks the playlists followers receive and **not shared** the others (names on the
never-sync list, autoplaylists, playlists too large to send). The column is empty while the role is Off.

Hovering over a cell shows the reason, for example "Mirror of ROBOT-PC: 2 removed here, own order".

## The console

Connections, refusals and their reasons, each backup with its folder, and a summary of each round of changes on a
follower ("2 new playlists, 1 playlist changed") are written to foobar2000's console. Preferences > Advanced >
Tools > Unison has a switch that also writes every sync and save step, and any step that held foobar2000 up for
15 ms or more.

## Building

Needs Visual Studio 2022 Build Tools with the C++ x86 and x64 toolsets. The foobar2000 SDK is in the repository
under `third_party/`.

```
powershell -ExecutionPolicy Bypass -File tools\build.ps1 -Package
```

This builds the SDK libraries, the component for 32-bit and 64-bit and the tests, runs the tests, and writes
`build\package\foo_unison.fb2k-component` with the debug symbols beside it in `build\package\pdb`.

## Licence

foo_unison's own code is under the MIT licence ([LICENSE](LICENSE)). The foobar2000 SDK in `third_party/` keeps its
own licence, `third_party/foobar2000-sdk/sdk-license.txt`, and the Windows Template Library headers in
`third_party/wtl/` keep theirs, `third_party/wtl/MS-PL.txt`.
