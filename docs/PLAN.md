# foo_unison: design and build plan

Written 2026-11-26. This is the document to build from. Section 2 holds the decisions Jon made; everything after it
follows from them. Where the plan chooses something he was not asked about, it says "plan's choice" so it can be
overruled. Section 18 lists what must be checked before the code that depends on it is written.

## 1. What the component does

One foobar2000 is the **leader**. It is only read from. Other foobar2000 installs are **followers**: they find the
leader on the LAN by themselves, mirror its playlists, and keep them in step within seconds of a change. All PCs see
the same network drive under the same paths, so a playlist entry is a path and nothing is translated.

Separately, on foobar2000 1.x the component saves foobar2000's configuration and playlists to disk shortly after they
change, so a crash no longer loses days of edits. foobar2000 2.x does this by itself.

The user interface says "Leader" and "Follower" (Jon, 2026-11-26, first "Main PC" by question prompt, then in his
words: "change "main pc" to Leader, so its leader and follower, that makes more sense doesnt it"). Inside the
code, and in the protocol tables below, the leader is still called main.

In version 1:

- role per install: off, leader, follower
- followers discover leaders automatically; a manual address is the fallback
- mirror: new playlists, content changes, renames, deletions
- a follower's own playlists are never touched; edits to a mirror stay in it, or are split off into a local copy (8.5)
- crash-protection autosave on 1.x
- one build for foobar2000 1.6.20 (32-bit), 2.x 32-bit and 2.x 64-bit

Designed for now, built later (section 17): followers push their own playlists to the leader, where they appear as
separate playlists named after the follower and never change the leader's own.

Not planned: syncing other foobar2000 settings, syncing over the internet, translating paths.

## 2. Decisions (Jon, 2026-11-26)

| # | Question | Decision |
|---|---|---|
| 1 | How the PCs talk | Direct on the LAN: the leader listens on one TCP port, followers find it with a UDP broadcast and stay connected. |
| 2 | Editing a mirrored playlist on a follower | Allowed. Tracks moved, removed or added stay that way in the mirror (2026-11-27, each with a setting). Any other edit is split off as a separate playlist "Name (local)" and the mirror is put back to match the leader. |
| 3 | A playlist is deleted on the leader | Followers delete their mirror too. Generated playlists such as "Selection" must never be synced or deleted. |
| 3b | A playlist is put on the leader's never-sync list, or becomes an autoplaylist | Followers keep their copy as an ordinary playlist that just stops updating (2026-12-24). |
| 4 | A playlist is renamed on the leader | The follower's copy is renamed. Names pair playlists the first time; after that a hidden ID inside each playlist tracks it. |
| 5 | Which playlists sync | Everything except names on an ignore list, which starts with the generated names and can be edited. New playlists sync automatically. |
| 6 | Autoplaylists | Skipped. |
| 7 | First sync finds a follower playlist with the same name but other tracks | Ask each time, per playlist. |
| 8 | A follower deletes a mirror | Both behaviours are settings. Default: it stays gone on that PC. |
| 9 | Tab order on followers | Left alone. New mirrors are added at the end; the follower never moves tabs. |
| 10 | When autosave saves | After changes only: N minutes after the first unsaved playlist change (default 5), plus a slow fallback save (default 60 minutes). |
| 11 | Access control | Optional shared key, empty by default. |
| 12 | How fast changes arrive | Within seconds, over a connection that stays open. A "Sync now" button exists too. |
| 13 | foobar2000 2.x | Built and tested from the first build, 32-bit and 64-bit. |
| 14 | Windows versions | Not known; assume Windows 7 and up, as foobar2000 1.6 does. |
| 15 | Technical setup | Visual Studio project files driven by one PowerShell build script; SDK inside the repository under `third_party/`; settings page as a plain Windows dialog; no third-party libraries; sync logic in its own library with unit tests that run without foobar2000. |
| 16 | Many mirrors deleted at once | Pause and ask: if one update would delete 5 or more mirrors, or more than a quarter of them. |
| 17 | Autosave default | On, 5 minutes, on any 1.x install whatever its role. |
| 18 | After a split | foobar2000 switches to the local copy. |
| 19 | Two-machine tests | A second test PC is available and scripts can be run on it. It is a PC in real use; its own foobar2000 is a production follower since 2026-12-06 and no test runs against it. |

| 20 | Windows Firewall off, stopped or disabled | The component must still work, and must never hang or fail to install because of the firewall (section 6.3). |

Earlier, in his own words: followers match "by playlist display name, since the backend names wont be the same on
other foobars"; "all foobars have access to the same network drivem, so file paths will be the same"; the component
"needs to be very lightweight and effiicent though, takign it easy on disk acticity, cpu, etc"; later "slaves push
THEIR changes or new unique playlists back to the master, but under separate playlists called slave - XXX or
something, so they never overwrite or change the masters own existing playlists".

## 3. Facts the design rests on

All seen on 2026-11-26 in real foobar2000 installs on the build VM. The sources, scripts and logs are in the local
reference folder `extras/sdk-probe/` (not part of the repository); `extras/RESEARCH.md` is the wider digest.

| Fact | Seen |
|---|---|
| SDK 2026-10-01 with `FOOBAR2000_TARGET_VERSION` 80 builds clean for Win32 and x64; the x86 DLL runs in 1.6.20 and 2.26.3 x86, the x64 DLL in 2.26.3 x64 | zero warnings in the SDK libraries; six clean starts and exits |
| 1.6.20 has no playlist GUIDs and no `fb2k::configStore`; it has persistent playlist properties | interface present or absent at run time |
| A playlist property survives rename, reorder and restart, on 1.6.20 and 2.26.3 | set, changed, restarted, read back |
| Callbacks for a change arrive inside the call that makes it | log order |
| 1.6.20 fires `on_playlist_created` for every stored playlist at startup, before `initquit::on_init`; 2.26.3 does not | second-run logs |
| Without a save, a killed 1.6.20 loses every playlist made since start | 101 of 102 playlists gone after kill |
| `standard_commands::main_saveconfig()` writes configuration and playlists; they survive a kill | 102 playlists, 50,000 entries back after kill |
| That save took 90 ms for 102 playlists and 50,000 entries; a repeat with nothing changed took 24 ms and rewrote no playlist file | timed inside the probe |
| Reading every playlist and every path (102 playlists, 50,000 entries, 2.85 MB of paths) takes 6 ms | timed |
| 20,000 handles from paths: 14 ms. Inserting 20,000 entries into a playlist: under 1 ms | timed |
| A handle can be made and inserted for a file that does not exist; the entry stays | 5 of 5 entries in the playlist |
| Tags of entries added by path are not read by themselves; `metadb_io_v2::load_info_async` with background flags reads them and shows no window, also when some files are missing | before and after, screenshot |
| Non-ASCII playlist names and file names pass through unchanged | read back |
| After a kill, 1.6.20 starts with a dialog "foobar2000 was terminated abnormally last time" and waits for a click | screenshot; removing `profile\running` avoids it in tests |
| A /MD build crashes foobar2000 where a 2020 Visual C++ runtime is loaded, unless `_DISABLE_CONSTEXPR_MUTEX_CONSTRUCTOR` is defined for every file | crash report; same code ran with the define |
| Writing a playlist property fires no playlist callback, on 1.6.20 and 2.26.3 | event recorder, 0 events |
| A property written to an otherwise unchanged playlist is saved by `main_saveconfig()` on 1.6.20 and is lost by a kill without it; 2.26.3 saves it by itself | kill, restart, read back |
| `main_saveconfig()` returns true from a timer handler and while a modal box is open (with and without `modal_dialog_scope`); about 20 ms on 1.6.20 | called from the test driver's timer |
| A playlist copied through its side info (`playlist_get_sideinfo`, `create_playlist_ex`) carries the source's properties | copy read back, both generations |
| A removed playlist goes to foobar2000's recycler and is restored from it with its entries and its properties | `recycler_restore`, read back, both generations |
| `WSAAsyncSelect` sockets on a message-only window work in 1.6.20 and 2.26.3: 4 MB over loopback in 27 to 46 ms, intact, also while a modal box or a menu is open. A send loop that runs until the socket would block held the thread for up to 26 ms. Measured, but no longer what the component does: sockets live on a worker thread (section 4) | probe in the test driver |
| Three instances on one machine can bind one UDP port with `SO_REUSEADDR`; a limited and a directed broadcast reach all three, a unicast datagram reaches only the first that bound | probe, 1.6.20 with 2.26.3 x86 and x64 |
| Making 40,000 handles from distinct paths (4.7 MB of path text) takes 115 to 120 ms; inserting them takes 1 to 3 ms | timed in the test driver |
| `load_info_async` with the background, delayed-window and no-error flags shows a "Processing Files" window once a call runs longer than about half a second, on both generations. `op_flag_silent` (2.x only) shows none; the task from `metadb_io_v4::spawn_load_info` run on a worker shows none on either | 6,000 files, 1.3 to 1.9 s, window titles polled |
| Undo and redo, from the menu and by call, empty the playlist and fill it again in one go: items removed with none left, then all items added at row 0. During these callbacks undo and redo are both reported as available, whichever of the two it was; afterwards redo is available after every undo, and after a redo only when there is more to redo. An edit by hand makes an undo point first, which ends what could be redone | event recorder with the flags read inside the callbacks, 1.6.20 and 2.26.3 x64, 2026-12-25 |
| The configuration is written before `initquit::on_quit`: a setting changed in `on_quit` is lost on both generations; a playlist property written there is lost on 1.6.20 and kept on 2.26.3 | written in both places, read back after the restart, 2026-12-25 |
| `fb2k::splitTask` keeps foobar2000 from closing until the work is done, but it lets go of that hold before it frees what the work had captured. A load task whose last reference goes after that ends 1.6.20 with its own bug check (code AA67913C) and a crash report that is often empty; the exit code stays 0 | caught by a recorder in the test driver: about one close in twenty under load, while tags were being read, 2026-12-25 |
| The core's own generated playlist is named "Library Viewer Selection" in 1.6.20 and 2.26.3; "Selection" comes from foo_facets | strings in the binaries |
| 1.6.20's default interface has no "Duplicate playlist"; 2.26.3's has | strings in the binaries |
| On 1.6.20, Apply in Preferences writes the configuration to disk but not the playlists: a setting applied there survived a kill, a playlist made after it did not | autosave scenario |
| Each `main_saveconfig()` on 1.6.20 rewrites `playlists-v1.4\index.dat`, `library\filters`, `library\folders`, `theme.fth` and `version.txt` even when nothing changed, and the playlist files that changed | profile files compared before and after |
| A package is installed with `foobar2000.exe /addcomponent <file>`; only the DLL for the running architecture is extracted, to `user-components\foo_unison` or `user-components-x64\foo_unison` in the profile | install scenario |

Jon's own 1.x profile (read only, 2026-11-26): 112 playlists, 8.9 MB of playlist files, the largest 3.6 MB; one
playlist named "Selection".

## 4. Architecture

```
            leader                                      follower PC
  +---------------------------+                 +---------------------------+
  | foobar2000 playlists      |                 | foobar2000 playlists      |
  |   read only by us         |                 |   mirrors + own playlists |
  +------------+--------------+                 +-------------^-------------+
               | callbacks mark playlists dirty               | apply, split off
  +------------v--------------+   UDP query /   +-------------+-------------+
  | main role                 |<---announce---->| follower role             |
  |  ids, hashes, manifest    |                 |  manifest diff, fetch     |
  |  serves playlists on TCP  |<======TCP======>|  mirror plan              |
  +---------------------------+                 +---------------------------+
        autosave (1.x only, any role)                 autosave (1.x only, any role)
```

Three layers:

- **core**: plain C++20, no foobar2000 SDK, no windows, no sockets, no threads. Message encoding, the two session
  state machines, the manifest diff, the mirror plan, the split and clash rules. It takes bytes and events in and
  gives bytes and actions out. Everything in it is unit-tested without foobar2000.
- **net**: plain C++20 and Winsock, no foobar2000 SDK. One worker thread that owns every socket and every timer,
  and three objects on top of it: the server a leader runs, the client a follower runs, and the finder that asks
  the LAN for leaders. It is tested by its own program with real sockets and threads, outside foobar2000.
- **host**: the foobar2000 component. Reads and changes playlists through the SDK, shows the settings page, and
  connects the other two.

**Threads (Jon, 2026-11-26: "Change to a worker thread no 1990s fake windows thoroughly test for locks issues races
etc").** The component creates no hidden or helper window of any kind; the only windows it makes are the ones a
person opens: the settings page, its dialogs, and the Unison Playlist Manager (section 20). One thread is its own: the
network thread below. Two kinds of short work run on foobar2000's own worker threads: reading the tags of new tracks
(8.3), and writing or reading a backup (8.9). Both start through `runtime::in_background`, which frees everything the
work holds while foobar2000 still waits for it (section 3).

- **The network thread** waits on socket events (`WSAEventSelect`) and a wake event in one
  `WaitForMultipleObjects` call, with the time-out set to the nearest deadline; while nothing is due it does not
  wake. Sockets are non-blocking. The session state machines of the core run on this thread, so reading, parsing,
  hashing a playlist that is being sent, and writing never run on foobar2000's main thread.
- **Each object is touched by one thread only.** The main thread gives the network thread work by putting a command
  into a queue (the one lock in the design, held only to add or take commands) and setting the wake event. The
  network thread hands results to the main thread with foobar2000's main-thread callback queue
  (`main_thread_callback_manager::add_callback`, what `fb2k::inMainThread` uses). Data crosses by value or as
  immutable shared objects. Neither thread ever waits for the other, with three bounded exceptions on the main
  thread: destroying a server, client or finder waits up to 2 s for the network thread to close its sockets,
  destroying the object that looks names up waits up to 6 s, and stopping the thread at exit waits up to 3 s. The
  network thread makes one call that can wait: giving up a name lookup waits up to 5 s for Windows to let go of it
  (0 to 31 ms in 12 tries, 2026-12-24). If the thread ever failed to stop it is left behind and the console says so,
  instead of holding up the exit.
- **Nothing arrives after it was cancelled.** Every hand-over to the main thread carries a token that the owner
  clears when it is destroyed, when the thread is stopped, when a timer is cancelled or replaced, and when a
  follower starts a new connection; a result whose token is cleared is dropped unrun.
- **Timers** (autosave, the leader's scan delay, retries) are kept by the network thread and fire on the main
  thread through the same hand-over.
- no blocking call on the main thread: no `connect`, `send`, `recv`, no name lookup.
- no single step may hold the main thread for long: one playlist is read or applied per step; at most 4,000
  handles are made per step (40,000 take about 118 ms). Steps run back to back for at most 8 ms plus the step in
  progress; then the next one is started by a 1 ms timer of the network thread, so the message loop gets its turn
  between slices. (Steps handed over one after another without that pause held the main thread for 0.2 s while
  20,000 tracks were replaced.)
- a hand-over can run while another component runs a modal loop. Every playlist change the component makes checks
  the result of the call; on refusal it stops and tries again after 30 s.
- playlist changes are never made from inside a playlist callback. Callbacks only set flags and start timers.
- an exception in a step on the main thread is caught, written to the console, and the step is skipped. After ten
  failures in a row the next try waits 30 s, so a step that always fails cannot keep the thread busy.

## 5. Identity and the data that travels

- **Instance id**: every install makes a random 16-byte id on first run and keeps it, together with a hash of the
  Windows installation's machine id (`MachineGuid`). A profile that is started under another Windows installation (a
  profile copied to another PC) makes a new id there, so two PCs never share one; renaming the PC keeps it (Jon,
  2026-12-01: "New id on another Windows"). A profile from before 0.4.0 adopts the machine it first starts on.
  **Instance name**: defaults to the computer name, editable.
- **Playlist id (leader)**: a random 16-byte id stored in the playlist as a persistent property (property GUID
  `P_MAIN_ID`), given the first time the main role sees the playlist. If two playlists carry the same id (the user
  duplicated one), the one that had it at the last scan keeps it (same name first, then same position, then the
  lower index) and the other gets a new id (7.5).
- **Mirror tag (follower)**: a persistent property (`P_MIRROR`) on each mirror: format version, main instance id,
  playlist id, the content hash last applied, the name last applied, and two marks about content the component knows
  is not the applied one: "needs content" (set just before the component replaces entries, and after a split until
  the mirror is put back) and the hash of the content last split off into a local copy. What a mirror keeps of its own
  is in there too (8.5). On 1.x it is saved by
  foobar2000 together with the playlist's contents, so the two cannot disagree after a crash. 2.x keeps properties
  in a separate file per playlist; in every test (rig `persist`, kills 2 to 70 s after a write) the two were kept or
  lost together, but 2.x does not promise it, so the marks are what keeps a disagreement safe: a mirror marked "needs
  content" is fetched again rather than taken for an edit. If two follower playlists carry the same mirror tag, the
  one whose name and content match its tag stays the mirror (the lower index when both or neither do) and the tag is
  removed from the other.
- **Entry**: the path string from `metadb_handle::get_path()` plus the subsong index. A path is 1 to 32,768 bytes
  and holds no zero byte; a playlist holding anything else is not shared, and the leader says so in the console.
  Bytes 0x01 to 0x1F are shared as `_`: 2.x stores them that way when it saves a playlist (rig `probe`,
  2026-12-01: every other byte, invalid UTF-8 included, came back unchanged; 1.6.20 kept them all), so a mirror
  holding them would differ from its tag after every restart. A follower given such bytes by an older leader stores
  them as `_` too and keeps the hash of what it holds in the tag.
- **Content hash**: the first 16 bytes of SHA-256 over all entries in order; for each entry the path length as a
  varint, the path bytes, and the subsong as four little-endian bytes. The name is not part of it. SHA-256 and HMAC
  come from Windows (`bcrypt.dll`), behind a small interface so the core tests can use them too.
- **Manifest**: the leader's list of synced playlists: id, name, entry count, content hash, in tab order, with a
  generation number that rises with every change.

A playlist is **synced** by the leader when both are true: its name is not on the ignore list (compared without
regard to case), and it is not an autoplaylist (`autoplaylist_manager::is_client_present`).

## 6. Network

### 6.1 Discovery (UDP)

- Port 47816 by default (plan's choice; changeable under Advanced preferences, and it must match on all PCs). A
  changed port is used at once, by a running leader too.
- A leader binds UDP `0.0.0.0:47816` with `SO_REUSEADDR` and answers queries. It sends nothing by itself. It
  answers at most 50 queries a second, and at most 4 of them to one sending address, so one host that floods it
  cannot use up the answers meant for others (up to 256 senders are counted in each second).
- A follower sends one query from a throwaway socket to `255.255.255.255` and to the directed broadcast address of
  each IPv4 adapter, then collects answers for 1.5 s. It never listens on a fixed port, so a follower needs no
  inbound firewall rule.
- A follower queries: when the settings page asks for the list; at start; and while it has no connection, after 2 s,
  5 s, 15 s and then every 30 s. Before each query it first tries a plain TCP connect to the last address that
  worked, which also covers networks where broadcast does not pass.
- A follower for which no leader was chosen yet searches every 30 s and follows the one leader that answers. When
  several answer it follows none, the page says to pick one, and it goes on looking.
- IPv4 only in version 1.
- Several instances on one machine (the test rigs) all receive a broadcast query, because every leader binds with
  `SO_REUSEADDR`; a query sent to one address reaches only one of them, so rigs give each leader its own TCP port.

```
query     "FUNI" | kind=1 | proto_major | nonce[8]
announce  "FUNI" | kind=2 | proto_major | nonce[8] (echo) | main_id[16] | tcp_port u16 | flags u8 | name_len u16 | name
          flags bit 0: a key is required
```

### 6.2 Session (TCP)

- The leader listens on TCP 47816 by default (a setting). If the port is taken it says so in the settings page and
  the console and does not serve. At most 16 followers at a time, and at most 4 connections from one address. A
  connection refused for a wrong key turns that address away for 1 s, then twice as long after each further wrong
  key up to 60 s, until a connection from it gets in (Jon, 2026-11-28: "Limits only"); a refusal for a wrong
  version or for a full leader does the same, and the console notes a refusal once a minute per address (the
  verbose log notes every one). The key is
  checked only in the greeting; nothing afterwards is encrypted or signed.
- Whether there is room is decided when the follower has greeted and is known by its id. Towards the 16 count only
  other followers heard from within the last ping interval and a sixth, so a follower whose old connection died
  silently is not shut out by it. When 24 connections are open, a new one takes the place of the oldest connection
  that has not finished its greeting after 1 s, so connections that never speak cannot keep followers out.
- A follower id that connects again replaces its older session only when that one is dead. If the older one was heard
  from lately, it is asked with a ping: while the answer is out, and when it came, the new connection is refused
  (REFUSED 5) and tries again; no answer within the time means the old one is gone and the new one gets in. So two
  running foobar2000s with one identity (a profile copied within one PC) no longer throw each other out in turn; the one
  refused three times in a row takes a new identity.
- Sockets are created not inheritable, so a program foobar2000 starts does not hold the leader's port open.
- The listening socket does not use `SO_EXCLUSIVEADDRUSE`. With it a restarted role cannot bind its port while
  connections it accepted before are in TIME_WAIT (up to 4 minutes after every Apply that restarts the leader). The
  case it guards against needs a program already running on the leader's PC under the same Windows, which can read
  the playlists anyway.
- A follower connects out, and the connection stays open. The follower sends a ping whenever it has sent nothing for
  30 s and the leader answers each one, so both sides see a frame at least every 30 s and an idle connection costs
  one ping and one pong per 30 s. Each side drops the connection after 90 s without any frame. A side that has not
  finished the greeting within 10 s is dropped. A follower gives up a playlist request that makes no progress for
  60 s.
- Frame: `length u32 | type u8 | payload`, little-endian; the length counts the payload only, at most 1 MiB. Numbers
  inside payloads are little-endian; "varint" is the usual 7-bits-per-byte form, in its shortest encoding. A name is
  a u16 length and that many bytes, at most 1,024. A frame of an unknown type, a payload that is too short or has
  bytes left over, and any value outside its limit close the connection.
- Limits: 16,384 playlists in a manifest, 1,000,000 entries and 256 MiB of path text in a playlist, 8 requests
  waiting on the leader, 2 MiB of unsent answers per follower. The 1 MiB frame binds before the 16,384: a manifest
  entry is 55 bytes plus its name, so about 13,000 playlists with 25-byte names fit (audit P9). A longer list is
  not sent; the leader keeps sending its last one and says so in the console, and followers keep their mirrors. A
  larger frame for the manifest alone was tried and dropped (2026-12-01 review): the session's 2 MiB output guard
  closes on any message queued behind it, the frame size is checked before the greeting so it would let anyone
  make the leader buffer it, and 0.3.0 followers refuse it.

| Type | Direction | Payload |
|---|---|---|
| 1 CHALLENGE | main to follower | proto_major, proto_minor, main_id[16], nonce_m[16], flags (bit 0: key required) |
| 2 HELLO | follower to main | proto_major, proto_minor, follower_id[16], nonce_f[16], proof_f[32], name |
| 3 WELCOME | main to follower | proof_m[32], main name |
| 4 REFUSED | main to follower | reason: 1 version, 2 key, 4 full, 5 another follower with the same id is connected (0.9.0; older followers treat it as an unreadable message and try again) |
| 5 MANIFEST | main to follower | generation u64, count u32, then per playlist: id[16], hash[16], entry count u32, origin[16] (zero in version 1), flags u8, name. Flag 1, held: the playlist exists on the leader but cannot be sent now (too many tracks, a track location over the limits, or a name over 1,024 bytes, which is then cut at a character boundary); its hash and count are zero. Flag 2, not shared (always together with flag 1; 0.9.0): the playlist still exists on the leader but is not shared any more; its name is empty. Older followers know only flag 1 and leave the mirror as it is |
| 6 GET | follower to main | id[16] |
| 7 PLAYLIST_PART | main to follower | id[16], hash[16], total entries u32, part index u32, last u8, bytes |
| 8 GONE | main to follower | id[16] |
| 9 PING / 10 PONG | both | token u64 |
| 11 BYE | both | none |
| 32 to 47 | reserved | follower push (section 17) |

- `proof_f = HMAC-SHA256(key, "F" | nonce_m | nonce_f | follower_id | main_id)`,
  `proof_m = HMAC-SHA256(key, "M" | nonce_f | nonce_m | main_id | follower_id)`. With an empty key on the leader the
  proofs are not checked. A follower with a key set refuses a leader whose proof is wrong, and a leader that does not
  ask for a key, before it sends its own proof. The key itself never
  travels. Playlist data is not encrypted. The key is stored as plain text in foobar2000's configuration.
- Versions: the major number must match or the leader answers REFUSED 1. A
  follower that sees another major number in the CHALLENGE closes the connection itself and shows both versions. The
  minor number is sent and not used: every decoder wants a message to end exactly where it expects, so any change of a
  message's layout, and any new message, takes a new major number and all PCs are updated together. A new value in a
  field that exists (a flag, a reason) is fine when older versions do something harmless with it.
- A follower that connects to an address and finds another leader's id in the CHALLENGE than the one it follows
  closes the connection and goes on looking.
- Entries inside PLAYLIST_PART are front-coded, because neighbouring tracks share most of their path:
  `shared varint | rest_len varint | rest bytes | subsong varint`, where `shared` is the number of leading bytes equal
  to the previous entry's path. The byte stream runs across parts; a part is at most 256 KiB.
- The leader builds a playlist's bytes when it is asked, from the live playlist, and keeps nothing afterwards. The
  hash in PLAYLIST_PART is the hash of what was sent; if the playlist changed since the manifest, the follower simply
  ends up with the newer state and the next manifest agrees. Followers that ask for one playlist while it is still
  being sent to another get the same read, shared, as long as no change of that playlist was seen in between; so 16
  followers asking after one edit cost one read on the main thread, not 16.
- A decoded playlist may hold at most 16 MiB of path text plus 1,024 times the bytes received beyond that, so a few
  kilobytes of front-coded entries cannot make a follower allocate hundreds of megabytes; the leader checks the same
  rule before it sends.
- A follower asks for one playlist at a time, checks that the parts arrive in order with one id, hash and entry
  count, and takes the playlist only if the entries it decoded hash to the hash that was sent.
- A changed manifest is sent only when nothing else is waiting to be sent to that follower, so a slow follower gets
  the latest one and not a pile of old ones, and a manifest never lands inside a playlist transfer.

### 6.3 Windows Firewall

Requirement (Jon, 2026-11-26): the component must work the same whether Windows Firewall is on, switched off, or its
service is stopped or disabled. He has seen programs that ask about the firewall lock up or refuse to install on such
systems.

So the component has nothing to do with the firewall at all:

- It never calls a firewall interface (`INetFwPolicy2`, `INetFwMgr`), never runs `netsh`, never queries or starts the
  firewall service, never asks for elevation. It only opens ordinary sockets.
- Installing the component and starting foobar2000 with it open no socket: the role is off until the user picks one.
- Every socket call is non-blocking and every failure (`WSAStartup`, `socket`, `bind`, `listen`, `setsockopt`,
  `WSAEventSelect`, `connect`, `sendto`) is handled: the reason is shown in the settings page and the console, the
  role stays chosen, and it tries again on a slow timer (30 s). No message box, no wait, nothing that can hold up
  foobar2000's start or exit.
- Where the firewall is on, Windows itself shows its "allow access" prompt the first time foobar2000 listens. That
  prompt belongs to Windows, comes after `listen` has already returned, and the component neither waits for it nor
  knows its answer. Until it is allowed, followers simply do not get through; the settings page shows "listening on
  port N, followers connected: K" so that is noticeable, and the README explains it.
- Followers only make outgoing connections and need nothing.

The three machines looked at on 2026-11-26 (Jon's desktop, the build VM, the second test PC) all have the firewall
service running with every profile switched off, so "switched off" is the everyday test condition. "On" and "service
disabled" need a machine put into that state on purpose (15.2, scenario 15).

## 7. Leader role

1. On switching to leader: give ids to synced playlists that lack one, hash each (one playlist per message), build the
   manifest, open the sockets.
2. A dynamically registered `playlist_callback` (items added, removed, reordered, replaced; playlist created, renamed,
   removed, reordered, locked) marks playlists dirty and starts a timer: 2 s after the last event, at most 10 s after
   the first.
3. On the timer: re-check ids, re-hash only the dirty playlists, rebuild the manifest. If it differs from the last
   one, raise the generation and send it to every connected follower.
4. On GET: read that playlist, encode, send in parts. An unknown id, or a playlist that cannot be sent: GONE. When
   what was read does not have the hash that was listed, a new manifest is sent after the next scan even if it equals the
   last one, so a change that was undone in between cannot leave a mirror with the short-lived version.
5. The leader role changes nothing in foobar2000 except writing `P_MAIN_ID` properties. If foobar2000 refuses that
   write, the playlist is left out for now and the playlists are checked again 30 s later. A playlist that already
   has an id but cannot be sent, or could not be read, stays in the manifest as held (6, MANIFEST), so followers keep
   their copy. A playlist that has an id and is not shared any more (its name was put on the never-sync list, or it
   became an autoplaylist) stays in the manifest as "not shared", so followers can tell it from a deleted one.
   Where two playlists carry one id (a duplicate), the one that had it at the last scan keeps it (same name first,
   then same position, then the lower index), so a copy inserted before the original does not take its mirrors. If
   ids keep disappearing between a scan and the hashing (another component removing the property), the leader stops
   rescanning after 3 tries in a row and looks again 30 s later.
6. The startup burst of `on_playlist_created` on 1.x happens before the role starts and is not seen. Callbacks are
   registered only after `on_init`.

## 8. Follower role

### 8.1 Connecting

The follower follows one leader, chosen once from the discovered list (or typed). It stores that leader's id, name
and last address. With nothing chosen it searches by itself and takes the only leader it finds (6.1). On WELCOME it
checks its mirrors (8.4), then processes the manifest.

A typed address may be an IPv4 address or a host name, either with `:port`; the port is digits only. Text made of
digits and dots is an address or nothing, never a name ("192.168.1" is refused, not looked up). A name is looked up at every connect
attempt with `GetAddrInfoExW` in its asynchronous form, whose event the network thread waits on beside its sockets;
it is cancelled (and waited for) when the follower stops, and gives up after 10 s. That form exists from Windows 8;
on Windows 7 a name gives a message to type the IP address (Jon, 2026-12-05: "Win 8+ only"). When the name cannot be
looked up and the leader's id is known, the follower searches for it as before; a name the user typed is kept as the
saved address even when the search connects by IP. When the search finds the leader on several addresses, the one
saved before is preferred, so a leader on two networks does not rewrite the settings at every reconnect.

Why there is no connection is said once per reason in the console, and all the time on the page and in the tooltips of
the Sync column ("not connected to the leader: the leader refused the network key"). A leader that asks for a key while
none is set says so in those words. The wait between tries starts again from 2 s only after a connection that held for
a minute, so a leader that accepts and drops at once is not asked every 2 s.

### 8.2 Processing a manifest

For each entry, in order, skipping entries whose name is on the follower's own ignore list and ids on its "not wanted
here" list, and entries the leader marks as held (section 6, MANIFEST: it has the playlist but cannot send it
now). A held entry leaves an existing mirror exactly as it is, creates nothing and asks nothing, and does not count
as a deletion; once the leader can send it again it is an ordinary entry.

An entry marked "not shared" (its name was put on the leader's never-sync list, or it became an autoplaylist) takes the
mark off the mirror: the playlist stays with its name and tracks as an ordinary one and stops updating (Jon,
2026-12-24: "Followers keep their copy"). When the leader shares it again it meets that playlist like any other of the
same name: identical is adopted, different is asked about.

1. **A mirror with this id exists.** If its name differs from the entry's name and the user did not rename it
   (8.5), rename it. If its applied hash differs from the entry's hash, fetch and apply (8.3).
2. **No mirror with this id, but a mirror of this leader with this name whose own id is no longer in the manifest.**
   The leader gave the playlist a new id (it lost its ids: on 1.x a kill before the next save loses them, as does a
   restored profile). The mirror is kept and takes the new id; content is fetched only if the hash differs. Where
   several share the name, one whose applied hash equals the entry's is preferred, and one that is the exact partner of
   another entry of the name is left for that one. Which old mirror takes which new playlist is settled once at the
   start of a pass, so a playlist deleted or edited during the pass cannot move the pairing to another mirror. Mirrors
   whose tracks will change that way are saved to one backup first (8.9), since the "new id" may as well be a playlist
   deleted and made again under its name. A mirror whose deletion waits for an answer takes over only a playlist with
   exactly its tracks. The same pairing by name keeps an
   entry of the "not wanted here" list attached to its playlist, but only for the leader the entry was made under:
   each entry records that leader's id (a setting of its own beside the list, so an older version still reads the
   list), so a name not wanted from one leader never hides a playlist of another (audit 2026-12-05, E1). A playlist
   deleted on the leader and replaced by another of the same name within one manifest ends the same way as a delete
   and a create would.
3. **No mirror, and no local playlist has that name.** Create a playlist at the end, fetch, apply, tag it.
4. **No mirror, and a local untagged playlist has that name.**
   - It is an autoplaylist or locked: leave it alone and go to case 3 (two playlists then share the name).
   - Its content hash equals the entry's hash: adopt it (write the tag).
   - It is empty: adopt it and fill it (Jon, 2026-11-26: "Becomes the mirror"; nothing can be lost).
   - Adoption happens after the pass, once the playlists to be adopted are saved to one backup (8.9), and only if
     the playlist still has the content it had when the pass looked at it; otherwise the next pass looks again.
   - Otherwise it is a **clash**: nothing happens to it until Jon decides (8.6).
   Where several playlists share the name, a local playlist that is waiting for a decision is not offered to the next
   entry of that name, and a question stays on the playlist it was asked about while the list is rearranged; playlists
   are told apart by their tracks, never by their row. A playlist tagged as a mirror of another
   leader counts as untagged here.

Then, for every mirror of this leader whose id is not in the manifest: it was deleted on the leader.

- If it has unsplit local edits, split them off first (8.5). Changes kept in the mirror (8.5) count: such a mirror
  is copied as "(local)" before it is deleted, once even if the deletion is retried.
- If this manifest would delete 5 or more mirrors, or more than a quarter of all mirrors (plan's reading of "a
  quarter": strictly more than 25 percent, counted before deleting), delete none of them and ask (8.7).
- Otherwise save the mirrors to be deleted to one backup (8.9), then delete them. The mirror tag is removed first: foobar2000 keeps removed playlists in its recycler and
  restores them with their properties, so a playlist the user brings back that way is an ordinary playlist and is
  not deleted again. If foobar2000 refuses the removal, the tag is put back and the deletion is tried again later.
- Once a question about deletions is open it stays open until it is answered or nothing is missing any more, even
  if fewer playlists are missing by then. An answer covers the playlists that were listed; ones that go missing
  afterwards are judged afresh. An approval survives a dropped connection until that mirror is deleted or is listed
  again.
- With few mirrors the quarter rule asks about single deletions: one of three is more than a quarter. Jon, 2026-11-26:
  "Keep asking".

A playlist with an ignored name is never adopted, renamed, changed or deleted by the follower, whatever the leader
says.

### 8.3 Applying content to a mirror

- Decode the entries. Compare with the mirror's current entries: rows whose track is still wanted stay the rows they
  are, whatever their place. Rows that are gone are removed in one call, new tracks are inserted in runs where they
  belong, and when rows changed places one reorder puts them right (`plan_change`). With more than 8 separate runs, or
  a reorder anyway, the new tracks go in at the end in one call and the reorder brings them to their places. So a
  track that only moved keeps its focus, its selection and its place in playback: a follower playing "05" goes on with
  what follows "05" now (2026-12-23 audit, F21: before, everything between two changes was put in anew).
- Handles for new entries come from `metadb::handle_create(path, subsong)` with the path exactly as received, at
  most 4,000 per message.
- The handles are made first, over as many messages as it takes. The change itself is one step: mark the tag
  "needs content", remove and insert, write the tag with the new hash. A kill inside that step leaves a mirror that
  is marked, so after a restart it is fetched again and not taken for an edit. If the playlist changed while the
  handles were being made, the difference is worked out again.
- Before content is applied, and before a mirror is deleted, the mirror is checked for an edit that was not split
  off yet (8.5), so an update from the leader never overwrites one.
- No undo point is made for these changes.
- New entries whose tags are not known are queued and read 500 at a time, one batch at a time, with no window. While
  any wait, a setting says so, and the next start as a follower queues the tracks of the mirrors again; so closing
  foobar2000 in the middle of a first sync does not leave tracks without tags for good. The
  task from `metadb_io_v4::spawn_load_info` (there since 1.5) is started on the main thread, run in the background
  (`runtime::in_background`), and finished on the main thread. Its abort flag is set at `initquit::on_quit`. Tracks are
  handed to it in batches of 500 without asking each handle whether its tags are known: on 2.26.3 that question
  (`is_info_loaded`) cost 2.2 s of main thread per 20,000 new tracks; the load itself skips known ones.
  `load_info_async` is not used: it shows a "Processing Files" window whenever a batch takes over half a second. A
  setting turns tag reading off. Only `file://` and `unpack://` paths are read: a stream, a CD track or another
  component's protocol is left to be read when it is played.
- A mirror that another component locks (`playlist_lock_is_present`, an autoplaylist for example) is left as it is:
  no fetch, no change, no copy, no deletion, said once in the console; the follower listens for lock changes and
  takes it up again when it is unlocked.
- If a mirror has been split off 3 times within 10 minutes (something keeps changing it after it is put back), it
  is left alone like a locked one until Sync now or a restart, and the page and the console say so (Jon,
  2026-11-28: "Stop after 3 in 10 min").
- While the component changes playlists, a guard flag is set; callbacks seen under the guard are its own and are
  ignored.

- Content that cannot be put in (an exception from foobar2000) is not asked for again until it changes on the leader,
  or with Sync now; the mirror says "held" and the console has the reason.

### 8.4 Checking mirrors after connect

For each mirror of the followed leader: compute the content hash and compare with the tag. A difference means it was
edited when the component was not looking (foobar2000 killed between edit and split, component disabled for a while).
Treat it as a local edit (8.5). One playlist per message.

### 8.5 Local edits: split off

A dynamically registered `playlist_callback` on the follower watches mirrors. An event outside the guard that changes
entries or order is looked at in the next step, before anything else is done with that mirror: an edit the options allow
is written into the tag at once (Changes kept in the mirror, below). Edits that need a copy, and renames, wait for a
1.5 s timer (restarted by further edits), so a drag of many tracks or an edit undone at once makes no copies. When the
role stops within that time, the edits still waiting are looked at once more first; what cannot be kept in the mirror is
found by 8.4 at the next start. On the timer, for each edited mirror:

1. If its content hash equals the tag's hash and its name equals the tag's name, the user undid the edit: nothing to
   do.
2. If its content equals the last copy split from it (the hash kept in the tag), nothing to do.
3. Otherwise create a new playlist directly after the mirror holding the mirror's current entries, with no tag. It
   is made from the mirror's own track handles, in one step. Its name is the user's new name if they renamed the
   mirror, else "Name (local)"; if that name exists, "Name (local 2)", "Name (local 3)" and so on. If the mirror was
   the active playlist, make the new copy active. The engine remembers that this content has a copy.
4. If the user renamed the mirror, rename it back to the tag's name, and keep in the tag the name foobar2000 then
   reports.
5. Record the copied content's hash in the tag, mark the tag "needs content", and fetch and apply the leader's
   content. If there is no connection, the mirror stays as it is and is put back after the next connect; further
   edits or renames of that waiting mirror are not copied each time but once, by the check after the next connect.
6. If foobar2000 refuses step 4 or 5, it is tried again later without a new copy, since the copy of that content
   already exists. The copy comes first so that a crash between the steps can leave a spare copy but never a mirror
   marked as copied whose copy does not exist.

The copy is the follower's own playlist from then on. It is never changed or deleted by the component.

Changes kept in the mirror (Jon, 2026-11-27, his request and question-prompt answers): three options, on by default, in the window
**Mirror options** opens from the page: moving tracks, removing tracks and adding tracks each "does not split it off
as a local copy". As built:

- Each mirror's tag (version 2, written only when there is something to carry; ordinary mirrors keep version 1, which
  0.1.0 reads; version 3 from 0.4.0, only when a kept-out record carries a position or is a stand-in) holds: the
  follower's own order (a flag), the tracks kept out (a 64-bit key per removed occurrence, with the key of the
  track before it, not counting tracks added here, 1 when it was first, 0 when not known (records from 0.3.0, and
  removals made together with a reorder), and a stand-in flag),
  the tracks kept in (a key and the key of the leader track it followed, or none for the top), the hash of the
  playlist as the component last left it, and a "fetch again" flag. A key is a 64-bit hash of the path, eight bytes at a time
  with MurmurHash3's 64-bit finaliser as the mixer, and of the subsong.
- In memory the engine keeps, per mirror, the keys of the playlist as it last left it (8 bytes a track), filled when
  a mirror is checked clean, after each apply, and after a kept change.
- A changed mirror is compared with that record: counts per key give the removed and added tracks, and a walk of both
  lists that skips them shows whether the order changed. If each part is allowed by its option, it is recorded in the
  tag and the mirror stays a mirror. Which rows were added here is told by where they were put (the record's key and
  the leader track before it), so a track copied to another place whose original is then removed is one track added
  and one removed, and stays where it was put; removing the row added here cancels its record. Of two equal rows side
  by side the one added here goes first. A track added that had been removed here cancels the removal: put back after
  the same track it was removed from (looking past tracks put back in the same edit and past neighbours that were
  removed too), or with no known position, it is an undo; anywhere else it is a move, which needs the moving option
  and gives the mirror its own order. Neither needs the adding option. A kept edit that leaves the mirror's tracks
  exactly the leader's, in the leader's order (an undo of a move, say), clears the own order, so the mirror shows as
  synced again and follows the leader's order. Otherwise, or with no record (a change made while the component was not
  running), the mirror is split as above, its local changes cleared; but a mirror whose tracks are then exactly the
  leader's is not split: its records are cleared and it is an exact copy again. The record of what a mirror holds is
  also taken for a playlist taken over as a mirror without a fetch, and, while a first backup is pending at start, for
  every mirror that matches its tag, so edits made then are kept too (audit 2026-11-30, P3 and P10).
- Cost on the main thread: the records touch only the keys they name, and a reorder kept as the follower's own order
  is merged with one sort of both key lists; the keys of the leader's playlist are worked out once per arrival, those
  of the mirror come from the check that precedes the merge. Steps under 100 ms are acceptable here (Jon,
  2026-11-28: "50ms is fine, under 100ms even is fine ... i just dont want the code bloated and complicated and
  touchy"), so nothing is cached across steps for speed.
- When the leader's content arrives it is merged: for each key the leader's earlier count is worked out from the
  playlist and the records; a track the leader removes that was removed here ends that record. A track the leader
  adds that was added here is taken as the one added here: a stand-in record keeps the leader's copy out, the one
  added here stays where it was put, and if the leader removes it again the stand-in ends and the track added here
  stays (audit P11). There are never more stand-ins than tracks added here, so a second copy the leader adds is
  shown; the user's own edits never cancel a stand-in (removing the track added here leaves the leader's copy out,
  putting it back is a new track added here). Without an own order the result is the leader's order without the kept-out tracks, each
  kept-out record taking the first occurrence after the first occurrence of the track it followed (the first
  occurrence if there is none), with each kept-in track after the first occurrence of the track it followed (at the
  end if that one is gone; several there keep the order they had). Where the leader's own list holds a track several
  times, that rule can put a removal or an addition at another copy of it than the one the user changed at the next
  leader edit (audit 2026-12-05, C2): the order of identical tracks moves, no track is lost or added. When an edit in such a
  list leaves no record although the order is not the leader's, it counts as a move. A track added after one that the
  leader later removes stays at the end.
  With an own order the
  follower's playlist stays as it is except that tracks the leader removed leave (the last occurrences) and tracks
  the leader added go right after the track they follow on the leader (Jon: "Next to its neighbours"); a reorder on
  the leader changes nothing (Jon: "Keep the follower's order").
- **Undo and redo.** foobar2000 undoes by putting back the tracks a playlist had, whatever the component changed
  since, so an undone removal can bring back a playlist without what the leader added in between. The host tells an
  undo or a redo from an edit by hand in the callback (everything replaced at once while a redo is available, section
  3); the engine asks afterwards whether a redo is available, which tells the direction. It keeps the last 32 states
  of each mirror in the order the person made them: the tracks shown (a hash), the leader's content they were based on
  (a hash) and the changes kept. An undo goes to the nearest earlier state with those tracks, a redo to the nearest
  later one; its record of changes is taken over as it was, and when the leader's content has moved on since, it is
  fetched and merged again. An edit by hand is never taken for either, even when it gives the same tracks. The states
  live in memory only, as foobar2000's own undo does.
- **Use the leader's order** clears the own-order flag of every mirror that has one and asks for the leader's content
  again. It asks first and says how many mirrors it means; no backup (Jon, 2026-12-24: "Ask first, no backup"). Mirrors
  that are left alone (locked, on this PC's never-sync list) are not counted and not changed. When the leader's order
  turns out to be the mirror's own, or an undo leads back to it, the mirror follows the leader's order again.
  **Revert all to leader** (Jon: "Two buttons"; called "Make exact copies again" up to 0.8.0) first saves every mirror with
  changes to one backup ("before reverting"), then clears their records and asks for the leader's content again; a mirror
  whose tracks changed while that backup was being saved is saved again first. It asks for confirmation first, as it
  removes tracks the user added.
  The wish is written into each mirror's tag (a "reset" mark) before the backup, so an Apply or a restart in between
  does not lose it. A backup that fails takes the marks off again and says so.
- **Revert to leader** (Jon, 2026-12-14, section 20.4) does the same for the playlists chosen in the Unison Playlist
  Manager only: the mirrors among them with changes of their own (not on the never-sync list) go into the same queue,
  so they are saved to one backup ("before reverting") and then made exact copies; other mirrors keep
  their changes. No question is asked (Jon: "No question, just do it"). While the leader cannot be reached the
  backup is saved and the records cleared at once, and the leader's content is applied at the next connect.
- A move made with the mouse in the Default UI playlist view is kept like any other, in a synced mirror, in one
  already edited by a removal, an addition or a move, and in an own playlist (rig `drag`, real mouse, 1.6.20 and
  2.26.3 x86 and x64; 2026-12-22, after Jon's report from robot-pc). foobar2000 moves only selected tracks: a press on
  a track that is not selected followed by a drag selects a range and moves nothing, in any playlist.

- **Detach from leader** (Jon, 2026-12-24, section 20.5) lets go of the mirrors chosen in the Unison Playlist Manager:
  the tag comes off, the playlist stays as it is as one's own, and its id goes on the "not wanted here" list, so the
  leader's version is not mirrored beside it until Mirror again under Decisions. A mirror whose deletion waits for an
  answer is taken out of that question instead.

A follower deletes a mirror (`on_playlists_removing` reads the tag before it is gone):

- default: the id goes on the "not wanted here" list with its name; the Decisions window lists it with a "Mirror again"
  button. If the user restores the playlist from foobar2000's recycler it comes back with its tag; a tagged mirror
  that exists takes the id off the list again. The window shows only playlists the leader has now; Mirror again also
  takes out older entries of the same name.
- with "Deleted mirrors come back" ticked: nothing is remembered, and the next manifest pass recreates it.

When the follower role stops while foobar2000 goes on (Off, another role), the ids and names of its mirrors are stored
with the leader's id. At the next start that record is read and cleared; mirrors of the same leader in it that no
playlist holds any more are added to the "not wanted here" list, so a mirror deleted while the component was not
following stays gone too (Jon, 2026-12-05: "Remember them"). Closing foobar2000 writes no record: both generations save
the settings before components are told to stop, so it would never reach the disk. A mirror deleted while the component
is not installed therefore comes back.

### 8.6 Clashes (same name, other tracks, first pairing)

Where the leader and the follower each have several playlists of one name, a leader playlist is paired first with a
follower playlist of that name that holds exactly its tracks; one without such a partner takes the first remaining
playlist of that name that is not the exact partner of another leader playlist of the name, else the first
remaining one. So identical playlists are adopted without a question whatever their order, and a playlist is
never paired so that "Replace all mine" swaps two contents.

The answers, per playlist or for several selected at once:

- **Keep mine as a local copy**: the follower's playlist is renamed "Name (local)" (numbered if taken) and a fresh
  mirror takes the plain name.
- **Replace mine**: the follower's playlist is saved to a backup (8.9), becomes the mirror and its content is
  replaced.
- **Do not mirror it here**: the id goes on the "not wanted here" list.

Three more buttons answer every listed clash at once with one of these choices: **Keep all mine as local copies**,
**Replace all mine** and **Mirror none of them** (Jon, 2026-12-05: "Buttons that answer all at once", after 39 clashes
at robot-pc's first follow of the studio PC). An answer for more than one playlist asks Yes/No first and says how many
and what happens to them (Jon, 2026-12-24: "Ask first").

An answer goes to the playlist that was asked about: the one with the tracks it had then, or, if they changed since, the
only one of that name. With several changed ones it is not carried out and the next pass asks again. An answer given
while the leader is away is kept and carried out at the next connection (the page says how many wait), also after an
Apply or a restart in between, and Replace mine is not dropped when its backup fails.

Until a choice is applied, that playlist is not touched and that id is not mirrored. The window is not modal and
never opens from inside a callback.

As built: one window, "Unison: decisions", holds the clashes with their three choices, the
deletion question of 8.7, and the "not mirrored on this PC" list with **Mirror again**. It opens from the
**Decisions** button of the settings page and never by itself (Jon, 2026-11-26: "Only from the page"), so it
cannot interrupt a fullscreen program; the page, its button and the console say how many decisions are waiting. Since
2026-12-24 (Jon, all four):

- "Show what differs": a row says "the same tracks in another order", or "3 only here, 5 only on the leader". While the
  window is open the follower fetches each waiting playlist once, after everything that has to be synced, and keeps only
  the counts; they are worked out again when either side changes. Until then the row says "not compared yet".
- "Answer several at once": rows are selected as in Explorer (Ctrl+A takes all) and one button answers for them.
- "Resizable window": its place and size are kept.
- "Double-click opens the playlist": it becomes the active one.

### 8.7 Many deletions at once

In the Decisions window: "The leader deleted 6 playlists. Delete them here too? They are saved to a backup first.", the
names in a list, **Delete them** and **Keep them** ("it" for a single playlist).
Keep removes the mirror tags, so they become ordinary playlists; one whose tag foobar2000 will not let go stays in the
question. Until answered, those mirrors stay as they are and
the rest of the manifest is applied. The question outlives a lost connection and a restart, and can be answered without
the leader.

### 8.8 Changing roles

- Becoming a follower, or following another leader, first saves every playlist to a backup (8.9).
- Follower to off: mirrors stay as they are, tags included, and are taken up again when the role is Follower again.
- A name put on a follower's own never-sync list leaves its mirror as it is ("held"); on the leader's list see 8.2.
- Follower to another leader: mirrors of the old one are no longer managed (their tag names another leader). A
  same-named playlist on the new leader is adopted if identical, else it is a clash.
- Any role change takes effect on Apply, without a restart.

### 8.9 Backups

Jon, 2026-11-26: "it should be safe to accidentally set any foobar to follower, they shoiuldnt just lose all their
playlists etc. maybe we should back them up first?". Question prompt, same day: back up "When it starts following",
"Before deleting mirrors" and "Before overwriting one of mine"; keep the "Last 30"; in "foobar2000's profile folder".

- **When**: every playlist, when the follower role starts with a leader (id, or address while the id is not known)
  other than the one the last such backup was made for; that record is cleared whenever the role is not Follower,
  so switching to Follower always saves. When a follower that has made that backup is given only an address
  (no leader id yet), the backup waits until it reaches a leader there and learns its id, and is skipped when that
  is the leader it was made for: a mistyped address, one where nothing answers, or the same leader at another
  address makes no backup (two-PC test 2026-12-05: five full backups in a minute from typing addresses). Until
  then no playlist is replaced, taken over or deleted, since nothing has come from a leader; the check of 8.4 may
  set a mirror edited here aside as a copy, which only adds, and the earlier backup still holds everything as it
  was when following began. A leader the follower found by itself is backed up for at the first connection to it, by
  the same rule. Before playlists of this PC become mirrors (same name and content, empty,
  or Replace mine), those playlists. Before mirrors are deleted because the leader deleted them (with or without
  the question of 8.7), those mirrors; before mirrors take over another playlist of their name (8.2, case 2), those
  whose tracks will change. Before Revert all to leader or Revert to leader, the mirrors with changes (8.5).
- **Order**: the playlists are read on the main thread (names and track handles), written one backup at a time
  on a worker thread (`runtime::in_background`), and the follower takes no further step until the result is
  handed back to the main thread. A backup still waiting for its turn when its follower stops (the role was
  switched again) is not written. Until the first backup is written nothing at all is changed; a backup before adopting or deleting
  holds back everything while it is written, which takes moments. A failed write leaves those playlists as they
  are, says so once in the console and on the page, and is tried again after 30 seconds, then every 5 minutes; the
  reason is written to the console when it changes. Deletions and answers the user
  approved stay approved. The write is aborted when foobar2000 closes; nothing it covers has changed then.
- **Where**: `<profile>\unison-backups\<YYYY-MM-DD HH-MM-SS> <reason>\<playlist name>.fpl`, the reasons being
  "before following", "before deleting mirrors", "before taking over playlists" and "before reverting" ("before making
  exact copies" up to 0.8.0). Beside the files lies `names.txt`, one line per playlist: its file name, a tab, its real name (with `\\`, `\t`, `\r` and `\n`
  for a backslash, a tab and line ends in it), since a file name cannot hold every playlist name. A backup is written into a
  folder whose name ends in `.writing` and renamed when complete, so a folder without that ending is always
  complete; one left by a crash is removed at the next backup. Names are cut to 80 bytes, characters Windows refuses
  become `_`, device names get a leading `_`, and names that clash ignoring case get " (2)", " (3)" (the rules are
  `core/backup_names`, with unit tests). The component's own folder calls use the `\\?\` form, so a backup path
  may pass 260 characters. Files are written with `playlist_loader::g_save_playlist`, the writer foobar2000 itself
  uses, and load back with File > Load playlist (on 2.x that dialog runs in foobar2000's `fooHelper` process).
- **How many**: after each backup, folders whose names start with a date and time are grouped by their reason, and
  each reason keeps its newest 30, oldest removed first (Jon, 2026-12-01: "Each kind keeps its own 30"), so
  deletions by the leader never push out a backup made before taking over a playlist or before reverting.
  The newest "before following" one is always kept (Jon, 2026-11-28: "Always keep it"), now within its own 30, and
  so is the oldest, which holds the playlists as they were before the component changed anything: it is not counted
  in the 30 (Jon, 2026-12-05: "Also keep the oldest"; each Off to Follower makes a new one). The
  folder just written is never removed, even when the clock was set back and its name sorts first; older ones are
  ordered by the time in their names, so after the clock went back (or the autumn change to standard time) a
  newer folder can be taken for an older one when more than 30 of one kind exist (audit 2026-12-05, C Q6). Only
  files whose extension is exactly `.fpl`, and `names.txt`, are deleted; a folder that still holds anything else stays
  (`core/backup_names`).
- The engine remembers which content it has saved, so a retry does not save it again; it trusts only the last 10
  backups for that, since only 30 are kept on disk. A backup folder deleted by hand within that time is not noticed
  (C Q7).
- The settings page has **Open backups**, which creates the folder if needed and opens it in Explorer.
- **Restore backup** on the page (Jon, 2026-12-24: "Add a Restore button": "Pick a backup and all its playlists come
  back under their real names, added beside what you have. Nothing existing gets replaced.") opens a window with the
  backups, newest first: when, why, how many playlists. Restore reads the files on a worker thread and adds the
  playlists at the end of the list, under the names in `names.txt` (backups from before 0.9.0 have none: then the file
  names), as ordinary playlists without any mark. A file that cannot be read is named and the others come back. It works
  in every role; on a leader the window says that followers get the restored playlists too.

## 9. Autosave (foobar2000 1.x)

- Active when the running foobar2000 is older than 2.0 (`core_version_info_v2::test_version(2,0,0,0)` false), the
  setting is on, and foobar2000 does not run in quiet mode. On 2.x the page does not show this part and gives its room
  to the sync part: foobar2000 saves by itself there.
- A playlist callback (content, order, created, renamed, removed, reordered; not selection, focus or tag updates)
  sets a dirty flag. The first dirty event starts a one-shot timer of N minutes (default 5). Content changes of an
  autoplaylist or of a playlist named on the never-sync list do not set it (Jon, 2026-12-05: "Ignore them"): those
  fill themselves as the user clicks around; the fallback still saves them.
- On the timer: call `standard_commands::main_saveconfig()` on the main thread, clear the flag. If the call returns
  false, try again after 30 s.
- Fallback: if no save of this kind happened for M minutes (default 60, 0 turns it off), save once. This catches
  settings changes that no callback reports.
- Nothing is saved while nothing changed, apart from the fallback. No save is started during shutdown.
- Changes the follower role makes count as changes, so synced playlists are saved by the same rule. The component
  marks the flag itself whenever it writes a playlist property, because property writes fire no callback.

## 10. Settings

Stored as legacy `cfg_var` objects (target 80), one GUID each; seen to persist on 1.6.20 and 2.26.3. 2.x writes
them only at exit, so a kill loses them while it keeps the playlists (audit 2026-11-30, P1; rig `probe`
2026-12-01: lost even 10 s after the write, kept after `main_saveconfig()`, which took 13 to 15 ms; 2.x's
`configStore` lost a value killed within 300 ms). So whenever the follower changes its own state (the leader it
learned, the "before following" record, the "not wanted here" list, an open question about deletions, answers that wait
for the leader), the component asks foobar2000 to save the configuration on the next main-thread turn on 2.x. On 1.x
that counts as a change for autosave (section 9), which saves settings and playlists together. Apply on the settings
page saves on both generations, after the role has restarted, so a new role, a new leader's id and the leader chosen
survive a crash right after Apply (audit 2026-12-05, H10 and H13); on 1.x that is one save of configuration and
playlists per Apply.
The "not wanted here" list stores names in hex, so names keep leading and trailing spaces and line breaks.

The page keeps what the follower learned while it was open: Apply writes the leader id, name and address the
follower has stored unless the user changed the leader choice or the address on the page, so a page opened before
the follower first connected does not write the empty id back (H4). A number box whose text is not the value that
would be used (a port of 0 or above 65535, a delay of 0 or above 1440, a leading zero) counts as a change, and Apply
shows the value used (H3). A change of the port alone does not restart a follower, which does not use it.

| Setting | Default | Where |
|---|---|---|
| Role: off / leader / follower | off | page |
| This PC's name | computer name | page |
| TCP port (leader) | 47816 | page |
| Network key | empty | page |
| Ignore list, one name per line | Selection, Library Viewer Selection | page |
| Followed leader: id, name, last address | none | page (list + manual address) |
| Deleted mirrors come back | off | page |
| Moving tracks around in a mirror does not split it off as a local copy | on | Mirror options window |
| Removing tracks from a mirror does not split it off as a local copy | on | Mirror options window |
| Adding tracks to a mirror does not split it off as a local copy | on | Mirror options window |
| "Not wanted here" list | empty | decisions window (list + Mirror again) |
| Deletions waiting for an answer; answers waiting for the leader; the last leader reached; whether tags of new tracks are still unread; mirrors at the last stop | empty | hidden |
| Read tags of new tracks in the background | on | page |
| Autosave on | on | page |
| Autosave minutes | 5 | page |
| Fallback save minutes | 60 | page |
| Discovery UDP port | 47816 | Advanced preferences |
| Verbose console log | off | Advanced preferences |
| Instance id | random at first run | hidden |

The page (Preferences, under Tools) is a plain Win32 dialog resource implementing `preferences_page_v3` with Apply and
Reset, dark mode on 2.x through `fb2k::CCoreDarkModeHooks` (needs no extra library; does nothing on 1.x). It shows:
the role; for the leader, the addresses it listens on, the PC's name, the port, the followers connected, how many
playlists are shared and how many cannot be sent, or the error; for a follower, the discovered leaders
with a Search button (a search also starts when Follower is chosen; with exactly one leader found and nothing
chosen yet it is picked, Jon 2026-11-26: "Pick it automatically"), a manual address box, the state ("Connected to X. Last
change from it at 14:02. Playlists mirrored: 87. Waiting for your decision: 2."), and the buttons **Sync now**,
**Decisions** (with the number waiting), **Open backups** and **Restore backup** (8.9). A status longer than its room is
whole in a tooltip. While something on the page is not applied yet, the status says what Apply will do. Sync now drops
the connection and connects again, which brings a fresh manifest, and re-checks every mirror against it. The page is
told of changes; it does not look for them on a timer.

**Mirror options** separates what holds for changes from now on (three boxes, taken over with OK and Apply) from what
happens right away (**Use the leader's order**, **Revert all to leader**; both ask first, and say what they did).

Console: one line for each connect, disconnect and refusal with its reason, and when a round of work is done, what it
did: "synced: 1 new playlist, 3 playlists changed" for the leader's changes, "kept: 1 change of yours in a mirror, 1
local copy" for the person's own. Per-message detail only with the verbose switch.

## 11. Efficiency budget

These are the plan's own proposal, from Jon's "needs to be very lightweight and efficient", checked in milestone 6.
Rows Jon has ruled on say so.

| Situation | Allowed |
|---|---|
| Any role, nothing changing | no timer shorter than 30 s, no playlist reads, no disk writes |
| Leader, connected follower, idle | one ping and pong per 30 s |
| Follower without a leader | one small UDP datagram per adapter and one TCP attempt per 30 s |
| Leader after an edit | re-hash only the playlists that changed, once per 2 to 10 s of editing |
| Any step on the main thread | under 100 ms (Jon, 2026-11-28: "under 100ms even is fine, humans wont notice that"; rig `budget` fails above it) |
| Memory held while idle | under 1 MB beyond the DLL itself; no playlist copies kept |
| Disk | only foobar2000's own saving (at exit, and by autosave under its rule) and a follower's backups (8.9) |
| DLL size | no target; the build stops above 2 MB, as a guard against a broken build (Jon, 2026-11-26: "why is there a 400kb dll limit? I never asked for that. Raise it") |

Measured on the build VM, 2026-11-26 (scenario `budget`, foobar2000 1.6.20 and 2.26.3 x64, verbose log on):

| What | Seen |
|---|---|
| Leader and follower connected, two idle minutes | 0 ms of processor time each, no console line |
| Leader: reading and hashing one playlist of 20,000 tracks | 16 to 25 ms per step |
| Follower: the step that replaces tracks in a mirror of 20,000 (one appended, one removed, all reversed) | 22 to 27 ms |
| Follower: longest pause of the main thread while 20,000 tracks were replaced | 32 to 42 ms |
| Follower: first sync of 120,000 tracks in 6 playlists | no step of 15 ms or more |
| DLL | 321,536 bytes (Win32), 392,192 (x64) |

The step that replaces tracks reads the mirror once (20,000 paths), hashes it and replaces the range; that is the
22 to 27 ms.

## 12. When things go wrong

| Event | Behaviour |
|---|---|
| Leader not running | Followers keep their mirrors, retry quietly under 6.1. |
| Leader restarts | Followers reconnect within about 30 s, check mirrors, process the manifest. |
| Connection drops in the middle of a playlist | The partial data is thrown away; the mirror is untouched; fetched again after reconnect. |
| foobar2000 on a follower is killed while applying | Tag and content are saved together by foobar2000; after restart 8.4 finds any mismatch. On 1.x, changes since the last save are simply gone and are fetched again. |
| Leader lost playlists (crash without autosave, restored backup) | Deletions above the threshold wait for an answer (8.7); content changes are applied. |
| Wrong key | REFUSED 2; the follower shows "the leader refused the network key" (or, with none set, "the leader asks for a network key") and tries again every 30 s. |
| Two foobar2000s with one identity (a profile copied within one PC) | The one that is connected stays; the other is refused (REFUSED 5) and takes a new identity after three refusals. |
| A playlist on the leader cannot be read | It is listed as held, followers keep their copy, and it is tried again every 30 s; the other playlists go on. |
| Version mismatch | REFUSED 1; shown in the settings page with both versions. |
| Port in use on the leader | Not serving; reason shown in the settings page and console; tried again every 30 s. |
| Firewall service stopped or disabled, or any socket call failing | Never a hang or a message box. If sockets work, the component works; if a call fails, the reason is shown and it retries every 30 s. |
| Firewall on and the prompt unanswered or refused | The leader shows "listening" with no followers connected; followers keep retrying quietly. |
| A track's file is missing on the follower | The entry stays in the playlist, as it would in foobar2000. |
| Two playlists with one name on the leader | Both sync; ids keep them apart. First pairing by name takes exact partners by content first, then the rest in order (8.6). |
| A playlist call is refused (modal loop elsewhere, a lock) | Said in the console, tried again after 30 s; give up at shutdown. |
| A malformed or oversized frame | Close the connection; never crash. Every length is checked against the frame and the limits. |
| More than 16 followers | REFUSED 4. Followers not heard from within the ping interval and a sixth do not count (6.2). |

## 13. Repository layout

```
src/core/            model, codec, protocol, hash interface, sessions, manifest diff, mirror plan, ignore list
src/net/             the network thread, and the server, client, finder and name lookup that run on it; no SDK
src/host/            component entry, settings, playlist host, callbacks, roles, autosave, backups, preferences
                     page, Decisions and Restore windows, Unison Playlist Manager, crypto (bcrypt), log, resources
tests/core_tests/    console program, own small test runner
tests/net_tests/     console program: the network thread with real sockets and threads on loopback
tests/linux/         builds the core tests with g++ and memory checkers on a Linux machine, and runs the mutation cases
                     of the core there, several at a time
tests/mutations.json, tests/mutations.ps1   guards to break one at a time, each with the test that must notice; the
                     script runs them on Windows
tests/testdriver/    foo_unison_testdriver: a test-only component that performs scripted playlist edits and dumps
                     playlists to a file; never packaged
tests/client/        unison_client: a console program built on the core that plays a follower against a real
                     leader (discover, fetch everything, watch) and misbehaves on purpose (garbage, silence, floods,
                     seventeen connections); never packaged
tests/rigs/          PowerShell scenarios that set up portable installs and drive them; Rig.psm1 holds what they share
tools/build.ps1      builds SDK libraries, core, component (Win32 and x64), tests; checks the DLL's size, imports
                     and export; packages
tools/common.psm1    what the scripts below share: SSH, locks, a staging folder of their own, results
tools/lan.ps1        the two-machine test: leader on the build VM and followers on the second PC, or reversed,
                     optionally with the VM's firewall on; cleans the second PC afterwards
tools/firewall.ps1   scenario 15 on the build VM, with firewall-remote.ps1 and firewall-guard.ps1 on the VM side
tools/vm.ps1         sends a commit or the working tree to the build VM, builds and runs scenarios there under the
                     machine locks, brings results back to build/vm/<task>/
tools/desktop-task.ps1   runs one scenario in the VM's logged-in desktop session and waits for its result
tools/msbuild/       the compiler and linker settings every project of ours imports
tools/robot.ps1      the test on robot-pc's own foobar2000 of 2026-12-01; refuses to run without an extra switch
tools/twopc.ps1      sends step scripts to a real desktop session on the studio PC or robot-pc
third_party/foobar2000-sdk/   SDK 2026-10-01 as shipped plus the one edit below
third_party/wtl/     WTL headers, which libPPUI needs
docs/PLAN.md         this file
```

Rules for whoever writes the code (from the project's working rules):

- No comments in the project's own sources, build files or scripts. Names and structure carry the meaning; reasons go
  in commit messages.
- Third-party code under `third_party/` stays exactly as its authors wrote it, except the single edit named below,
  which is recorded in `third_party/README.md`.
- Nothing is built or run on Jon's desktop; nothing is installed into his foobar2000. Builds and tests run on the
  build VM in throwaway portable installs.
- A new regression test is run against the code from before the fix and must be seen to fail.

## 14. Build and packaging

- Toolset: Visual Studio 2022 Build Tools (v143), C++20, Win32 and x64, Release with debug information.
- SDK: `foobar2000-versions.h` edited to make `FOOBAR2000_TARGET_VERSION 80` active. Built from the SDK's own project
  files for `pfc`, `foobar2000_SDK`, `foobar2000_component_client`, the SDK helpers and `libPPUI`; the component links
  those and `shared-Win32.lib` / `shared-x64.lib`. The last two, with ATL (Visual Studio's) and WTL (`third_party/wtl`),
  are there for the Unison Playlist Manager and for the Decisions and Restore windows.
- Flags for every file, SDK included: `/MD`, `/d2notypeopt`, `/D_DISABLE_CONSTEXPR_MUTEX_CONSTRUCTOR`, `/W4` for the
  project's own files with warnings as errors, UTF-8 sources. The define is passed to the SDK projects through the
  `CL` environment variable, as in `extras/sdk-probe/build-define.cmd`.
- Windows target: `_WIN32_WINNT 0x0601` (Windows 7), since the participating Windows versions are not known.
- Package: `foo_unison.fb2k-component`, a zip written with forward-slash entry names: `foo_unison.dll` at the root,
  `x64/foo_unison.dll`. The PDBs of every packaged build are kept beside it, never inside it.
- `DECLARE_COMPONENT_VERSION` once, `VALIDATE_COMPONENT_FILENAME("foo_unison.dll")`. The version text comes from one
  header. Jon is asked before the first version number is given and before each bump.

## 15. Testing

### 15.1 Core tests (no foobar2000)

Run on the build VM as a console program for Win32 and x64. They cover: varint and front coding (round trip, hostile
input, limits); every message (round trip, truncated, oversized, unknown type); the key proofs; both session state
machines driven against each other in memory, including refusals, ping timeouts and a connection cut at every byte
position of a playlist transfer; manifest diff; the mirror plan against a fake playlist host for every case of 8.2 to
8.7 and section 12; the ignore list; naming of local copies; the deletion threshold at its edges (4, 5, 25 percent,
just over); undo and redo; what the Decisions window compares; detaching; the names in a backup.

**Random histories.** Five tests make up histories of 40 steps and check the result against a second, plain model of
what the leader and the person did: tracks added, removed and moved on both sides, undone and redone by foobar2000's
rules, names changed, playlists deleted and answered for, the connection dropped, foobar2000 restarted, calls refused,
ids lost. A mirror must end as the leader's list with the person's changes in it; no track the person added may be
missing, no playlist changed without its backup, no mark wrong. 400 histories per test in an ordinary run; a second
argument multiplies that (`core_tests random_histories_with_moves 12`).

**On Linux.** `tests/linux` builds the same program with g++ and address and undefined-behaviour checkers, which the
Windows build does not have. It stands in for what the tests need of Windows (random bytes, SHA-256, case folding).

**Guards.** `tests/mutations.json` lists the guards of `src/core`, `src/net` and `src/host`: what to break, and which test
must then fail. `tests/mutations.ps1` runs them one after another on Windows, `tests/linux/mutations.py` those of the
core several at a time on Linux. A case is added with every new guard.

### 15.1b Network tests (no foobar2000)

A second console program, Win32 and x64, runs the network thread with real sockets on loopback and a queue that
stands in for foobar2000's main thread. Every test runs under a watchdog that ends the program and names the test
if it does not finish, so a deadlock is a failure and not a hang. Every callback checks that it runs on the main
thread and that its object still exists. They cover: commands in order and from many threads at once; timers (not
early, once, replaced, cancelled, set again from their own callback, cancelled after being handed over); 300 starts
and stops; stopping while other threads post; nothing handed over after a stop; a worker that does not stop in time
is reported and not waited for; the socket limit; the handshake, the manifest and playlists of 0 to 250,000 entries
compared entry by entry; the key in every combination; 16 followers and the 17th; 24 arriving at once; followers
that leave politely, abruptly, silently; a leader closed in the middle of a transfer; a follower that asks and
stops reading; garbage, oversized, early and half messages; a port nobody listens on and an address that never
answers; forty reconnects in a row; discovery (found, key flag, nothing there, junk, the answer rate limit);
objects destroyed inside their own callbacks; the thread stopped before its users; processor time of 16 idle
followers; the time every kind of shutdown takes; handle counts over 210 connect and leave cycles; and a
randomized run of followers connecting, asking, leaving, the leader changing its list and restarting, and
abusive connections, with fixed seeds and one new seed each run (printed, and settable with `UNISON_NET_SEED`).

### 15.2 Rigs (real foobar2000)

Portable installs made from the official installers (`extras/foobar2000.org/downloads/`), as the probe did. The test
driver component gives the scenarios hands and eyes: it reads commands from a file (create, add paths, remove,
reorder, rename, delete, duplicate, save, dump all playlists to a file) and is only ever installed in rigs. A result
counts only when read back from the receiving foobar2000's dump.

Rig sets: leader 1.6.20 with followers 1.6.20, 2.26.3 x86 and 2.26.3 x64; leader 2.26.3 x64 with a 1.6.20
follower; and leader 2.26.3 x64 with followers 1.6.20 and 2.26.3 x86.
On one machine each leader gets its own TCP port, and every rig searches on a discovery port of its own, so a rig can
never find or follow a leader that is not its own (Jon's desktop is one since 2026-12-06). Each rig also watches the
connections its foobar2000s make and fails on one it did not mean.
The test driver records every fault of any thread with its place and stack at the moment it happens, because
foobar2000 can end before its own crash report is written; a rig fails on any such record.

Scenarios:

1. First sync of 112 playlists and 50,000 entries (the size of Jon's own set, with room), timed; idle afterwards with
   CPU and network measured.
2. Create, append, remove, reorder, sort, rename, delete on the leader; each seen on every follower.
3. Non-ASCII names and paths; two playlists with one name; an empty playlist; a 20,000-entry playlist.
4. "Selection" on leader and follower: never synced, never touched. An autoplaylist on the leader: not synced.
5. Follower edits a mirror: copy appears, becomes active, mirror restored. Edit twice. Rename a mirror. Undo an edit
   inside the timer.
6. Follower deletes a mirror: stays gone; "Mirror again" brings it back; with the other setting it comes back by
   itself.
7. Clash at first pairing: each of the three choices; identical content is adopted without a question.
8. Six deletions at once: held, both answers. Four deletions: silent.
9. Follower off while the leader changes, then back. Leader restarted. Leader killed. Follower killed in the
   middle of a large apply (with and without the "running" marker removed), then restarted.
10. Wrong key, right key, key only on one side. Two followers at once. Seventeen connections.
11. Port already in use. Garbage sent to the port. A client that connects and says nothing.
12. Autosave: edit, wait for the save, kill, restart, playlists there. The same with autosave off must lose them
    (this is the test that proves the test). No disk writes during an idle hour. Fallback save.
13. The same DLL in a 1.6.20 rig carrying the 2020 runtime files.
14. Install from the packaged `.fb2k-component` through foobar2000's own component installer, on 1.6.20 and 2.26.3.
15. The firewall in each state, on the leader and on the follower in turn: profiles switched off (the usual state of
    the test machines); profiles on with no rule for foobar2000 (the Windows prompt appears, is left unanswered, then
    refused, then allowed); the firewall service (`MpsSvc`) stopped and set to disabled, also with the Base Filtering
    Engine stopped. In every state: install the package, start foobar2000, choose each role, open and close the
    settings page, exit. Passing means no hang, no error box, start and exit times as without the component, and sync
    working wherever Windows lets the traffic through. Changing a machine's firewall state is asked of Jon first
    (section 19) and put back afterwards.
    As run (2026-11-26, `tools/firewall.ps1` with `tests/rigs/firewall.ps1`, build VM): off; on with notices (the
    prompt is left unanswered, then cancelled); on with the rule "Allow access" creates (that button needs an
    administrator on a secure screen, so the rule is made beforehand); on without notices; the firewall service
    stopped and disabled after a restart. Windows refuses to stop the Base Filtering Engine even for an
    administrator, so that state cannot be reached. A guard task on the VM puts the services back and restarts it
    if contact is lost for 15 minutes, and the state before and after is compared line by line.

16. Role changes and backups (`tests/rigs/roles.ps1`): a leader with its own playlists, an autoplaylist and
    same-named and empty playlists is switched to Follower of another leader, to Off, back to Leader, to Follower
    again, and nine times in a row; a follower becomes a leader; a leader whose backup folder cannot be written
    becomes a follower. Passing means no playlist that existed is missing or has other tracks (empty ones may be
    filled), every backup holds exactly the playlists it should with their tracks as read back by foobar2000, a
    deleted mirror loads back from its backup, only the newest 30 backups remain with the user's own files left
    alone, and nothing changes while a first backup cannot be saved.

17. Backup names and restoring (`tests/rigs/restore.ps1`): followers on 1.6.20 and 2.26.3 x86 installed in a folder
    with spaces and non-ASCII characters, with playlists named "AC/DC: Live?", "CON", "Rock" and "rock" and one of
    over 100 characters, so that one backup path is over 260 characters. Every playlist is in the first backup under
    its expected file name and reads back; a mirror the leader deleted is saved, deleted, and loaded back through
    the real File > Load playlist dialog.

18. Changes kept in mirrors (`tests/rigs/kept.ps1`): a leader on 2.26.3 x64 and followers on 1.6.20 and 2.26.3 x86.
    On each follower a track is moved in one mirror, removed from another and added to a third; no local copy is
    made; the leader then adds and reorders, and each follower shows exactly the merged result; the 1.6.20 follower is
    restarted and keeps everything; both buttons of the Mirror options window are pressed (the second after its
    question and with a backup); with moving switched off a move splits the mirror off again.
19. Other components (`tests/rigs/interop.ps1`): a leader 1.6.20 with the nine components of Jon's PCs (foo_beefweb
    and foo_httpcontrol among them, their DLLs copied from his profile into `extras/components`), a follower 1.6.20
    with the same set, a follower 2.26.3 x64 with his three 64-bit ones, forty WAV files. The leader's playlists are
    made and changed through beefweb's and httpcontrol's HTTP interfaces; each change must arrive exactly on both
    followers; the 1.6.20 follower plays a mirror (Null Output, the VM has no sound device) while the leader
    removes its playing track, reorders and deletes that playlist; a playlist made from a cue sheet (one WAV image,
    three tracks) arrives with the cue file and its subsongs and shows the cue's titles on every follower (the test
    driver's `titles` command formats each track); a mirror edited through beefweb keeps the edit;
    90 s of random HTTP edits on both sides end in step; consoles hold no error from Unison; every close and
    restart is clean.
20. Undo and redo (`undo.ps1`): on each follower a track is removed from one mirror, moved in another and added to a
    third with foobar2000's own commands, then the leader adds a track. Undo leaves exactly the leader's tracks, the
    new one included; redo brings the change back beside it; after another undo the mirrors go on with the leader.
21. Closing right after an edit (`closing.ps1`): a track moved and at once Apply, Off, or foobar2000 closed. The move
    stays in the mirror and no local copy is made. 3,000 new tracks while Off is applied or foobar2000 closes: the
    tags not read yet are read once it follows again.
22. Playing a mirror (`playing.ps1`): the leader moves tracks while the followers play them. Focus, selection, the
    playing track and what Next plays are as after the same change by hand in a playlist of one's own.
23. Not shared any more (`unshare.ps1`): six names go on the leader's never-sync list and one playlist becomes an
    autoplaylist. Followers keep all seven as ordinary playlists, nothing is asked or saved. Shared again, those with
    the leader's tracks are mirrors again and the one that differs is asked about.
24. Detach from leader (`detach.ps1`): where the item is offered and where it is grey; a detached playlist stops
    taking changes, also after a restart; Mirror again brings it back, with a question if its tracks differ.
25. Restore backup (`putback.ps1`): as a follower, while Off and on the leader, with a backup of an older version
    (no `names.txt`) and one with a damaged file. The playlists come back under their real names after those that are
    there, which stay exactly as they were.
26. The Decisions window (`waiting.ps1`): what differs in each row, a double click, size and place, the chosen row
    and the scroll position while playlists come and go, several at once, all at once with its question, and an answer
    given while the leader is closed that outlives Apply and a restart. The list has the focus when the window opens, and
    in Restore backup too.
27. Finding the leader (`search.ps1`): Follower applied before any leader is there; the leader moves to another port,
    wants a key, and moves again without one; addresses that are none; two leaders; the discovery port changed on a
    running leader.
28. The Unison Playlist Manager while things change (`panel.ps1`): a name being typed when the list changes, 2,500
    files dropped on a playlist that then moves, rows painted without the mouse, the reason in each row's
    description, and "updating" while 40,000 tracks are on their way.
29. Copied installs (`twins.ps1`): two followers copied whole and started beside their copies. Each copy takes an
    identity of its own once and nobody loses the connection.
30. Duplicates and edits by command (`edits.ps1`), with a leader on 2.26.3 and one on 1.6.20: the leader duplicates a
    shared playlist; followers sort, reverse and clear mirrors, or copy a track to the end and remove the first one,
    and later changes of the leader still arrive in them.
31. Locks of other components (`locks.ps1`): a lock that refuses only adding, removing, moving, renaming or deleting.
    A locked mirror is left as it was and named once in the console; once the lock is gone it catches up.
32. Updating the component (`update.ps1`): a leader and two followers run the last release, with changes kept in
    mirrors, a deleted and a renamed mirror and two decisions waiting. One follower, the leader and the other follower
    are updated one after another while the leader goes on. Nothing changes but what the leader changes, old and new
    versions work with each other, what waited can be answered, and a follower can go back to the old version. The
    released package lies in `extras/releases`, which is not in the repository.
33. Closing under load (`storm.ps1`): three 1.6.20 followers are closed together, again and again, while they read tags
    and other programs use up the processor. No crash report, and no fault on any thread.

### 15.3 Two machines

Discovery by broadcast and the Windows Firewall prompt can only be shown between two machines. Jon has named a second
test PC. Scenarios 1, 2 and 9 are repeated between it and the build VM with the firewall on, each machine taking each
role once, and the firewall prompt is recorded as a user would see it. The second PC runs a portable foobar2000 in a
throwaway folder like every other rig; nothing is built there, nothing is installed there, and the foobar2000 that
is installed on it is never started or changed. Its Windows Firewall is off, so the firewall prompt is shown with the
build VM as the leader, if the firewall is on there; otherwise that prompt stays untested until Jon's own install.
As run (`tools/lan.ps1`): the VM as leader with its firewall off, on and blocking (prompt unanswered), and on
with foobar2000 allowed; and the second PC as leader with the VM following (`-Reverse`). The followers are
1.6.20 and 2.26.3 x64 each time.

Between the studio PC and robot-pc (`tools/twopc.ps1`, the agent `tests/rigs/twopc-agent.ps1` in each desktop
session): on 2026-12-05 a campaign ran there with portable foobar2000s and step scripts for each PC: a leader with a PC's
real playlists, followers that find it by name, one edit read once for several followers, an edit storm, the network key
both ways, mirrors deleted while not following, killed followers and a killed leader, a second leader, the page kept from
an old page (against 0.6.0), an upgrade from 0.6.0, typed addresses, and idle time. Those steps are in the repository's
history (`tests/twopc`, up to 0.8.0). Both PCs are in production since 2026-12-06, so nothing is run there without Jon's
word; `tools/robot.ps1`, which tests on robot-pc's own foobar2000, refuses to start without `-UseProductionPc`.

### 15.4 Walk

Before anything is called working it is used as Jon will use it, start to finish, in real foobar2000 windows:
install the package on two rigs, set one to leader and one to follower from nothing, watch the follower find the
leader, change playlists, watch them arrive, edit a mirror, delete things. Every slow, confusing or unexplained moment is
written down, fixed and walked again.

## 16. Milestones

Each ends with: clean build for Win32 and x64, core tests passing, the listed rig scenarios passing on 1.6.20, 2.26.3
x86 and 2.26.3 x64, a commit, and a short report of what was seen and what was not tested.

| # | Delivers | Proven by |
|---|---|---|
| 0 | Repository skeleton, SDK in `third_party/`, `build.ps1`, `vm.ps1`, an empty component that loads and shows its version, packaging | loads in all three hosts and in the old-runtime rig; package installs through foobar2000 (scenarios 13, 14); section 18 checks done |
| 1 | Settings storage, preferences page skeleton, autosave | scenario 12 |
| 2 | Core: codec, protocol, sessions, manifest diff, mirror plan | 15.1 in full |
| 3 | Test driver component and rig scripts; leader role with discovery answers and serving | a scripted test client built on the core fetches every playlist from a real leader rig; scenario 11 |
| 4 | Follower role: discovery, connect, create, update, rename, delete mirrors, tag loading, ignore list, autoplaylist skip | scenarios 1 to 4, 9, 10, 15; then 15.3 |
| 5 | Local edits split off, local deletes, clash window, deletion guard | scenarios 5 to 8 |
| 6 | Settings page complete, states and errors shown, Sync now, README; efficiency budget measured; the walk | section 11 numbers; 15.4; all scenarios once more on the final package |
| 7 | Later: follower push (section 17) | its own plan |

Milestone 1 comes first after the skeleton because it is small, useful by itself on Jon's 1.6.20, and exercises the
whole path from settings page to packaged install.

## 17. Later: followers push to the leader

Reserved now so it needs no protocol break:

- Manifest entries carry an `origin` id (zero for the leader's own playlists).
- Message types 32 to 47 are kept for OFFER and PUT from follower to leader, on the same connection the follower
  already holds.
- On the leader a pushed playlist becomes its own playlist named "<follower name> - <playlist name>", tagged with
  the follower's instance id as origin. It never replaces or changes a playlist the leader already has.
- The leader does not sync a playlist back to the follower it came from; whether other followers receive it is a
  question for Jon then.
- What a follower pushes (its "(local)" copies, its other own playlists, chosen ones) is a question for Jon then.

## 18. Check before relying on it

Small experiments for milestone 0, with the probe's method. Each one decides a detail above. They were run on
2026-11-26 with `tests/rigs/checks.ps1` in 1.6.20, 2.26.3 x86 and 2.26.3 x64; the facts are in section 3, and each
item says what it answered and what is still open.

1. Does duplicating a playlist in foobar2000 copy its properties? (Decides whether the duplicate-id rules of
   section 5 ever trigger.) Answer: a copy made through the side info carries them, so the rules are needed. Open:
   the "Duplicate playlist" entry of 2.26.3's own interface was not exercised.
2. Does a property written to a playlist that is otherwise unchanged get saved by `main_saveconfig()` on 1.x, and at
   all on 2.x without an exit? Answer: yes to both.
3. Is a playlist removed with `remove_playlists` recoverable through foobar2000's own "restore deleted playlist"?
   Answer: yes, with its properties, which is why 8.2 removes the tag first.
4. Does `main_saveconfig()` run safely from a `WM_TIMER` handler, and what does it return during a modal dialog?
   Answer: it ran and returned true in both.
5. The exact names foobar2000 and common components give generated playlists, for the default ignore list. Answer:
   "Library Viewer Selection" is the core's; "Selection" in Jon's profile is foo_facets'.
6. `WSAAsyncSelect` sockets on a message-only window inside foobar2000 on 1.6.20 and 2.x: accept, connect, partial
   sends of a 4 MB transfer, behaviour while a menu or modal dialog is open. Answer: all work. Not used since
   2026-11-26: sockets and timers moved to a worker thread on Jon's word (section 4), and the probe was removed
   from the test driver on his word the same day; `threads` now checks that the component's own work goes on
   under a message box and an open menu.
7. UDP broadcast between two foobar2000 instances on one machine with `SO_REUSEADDR` (needed for the rigs). Answer:
   broadcasts reach every instance, a unicast datagram only one. (Measured with the probe removed later; not
   re-runnable since.)
8. How long `load_info_async` takes for a few thousand files on the real network drive, and whether a visible
   progress window ever appears with the chosen flags. Answer: a window does appear with those flags, so 8.3
   changed. Open: the timing on the real network drive; the build VM cannot reach it, so it is measured on the
   second test PC in milestone 4.
9. Whether a playlist callback registered at run time on 1.x sees any event for a property write. Answer: none.
10. A 4 MB playlist transfer and apply on a follower: longest main-thread stall. Answer so far: the parts were timed
    (118 ms for 40,000 handles unless split, 3 ms to insert them, 26 ms for an uncapped send step). Open: the whole
    path in the real follower, measured in milestone 4.

## 19. Open, for Jon

- (Answered 2026-11-26: "Unison"; Off, Leader, Follower; first version 0.1.0.)
- (Answered 2026-11-26: the decisions window opens only from the settings page; the quarter rule keeps asking
  with few mirrors; the measured 22 to 27 ms step is accepted, section 11.)
- (Settled 2026-11-27: MIT; https://github.com/Fohdeesha/foo_unison.)
- (Answered 2026-11-26: scenario 15 runs on the build VM, at a time agreed with its other users, and its firewall
  state is put back afterwards.)
- For the later push feature: the questions in section 17.

## 20. Unison Playlist Manager

Jon, 2026-12-04: the component brings "its own version of the built in playlist manager, but with a column for sync
status", with "feature parity exactly with the default playlist manager", because every mark that shows in
foobar2000's own playlist lists would mean renaming playlists. No playlist is ever renamed to show a state. His
answers: the status column shows short words (first: words by default or symbols as a setting; 2026-12-05, after
seeing ⏸ drawn as an emoji: "No emojis actually words only"); it says something on the leader and on followers; it comes as a Default UI element and as a window opened from
View > Unison Playlist Manager; its name is "Unison Playlist Manager"; it is built on libPPUI's `CListControl`
(ATL on the build VM, WTL under `third_party/wtl`).

### 20.1 What the built-in one does

Measured with rig `manager` on 1.6.20, 2.26.3 x64 and 2.26.3 x86, 2026-12-04; the three behave the same (only the
default playlist's name differs). The panel does each of these the same way.

Window and columns:

1. View > Playlist Manager opens a window titled "Playlist Manager" with a close button only. Choosing it again while
   it is open keeps it open; Esc closes it. Its place and size are kept across closing and restarts; it does not
   reopen by itself at startup.
2. Columns: Playlist name (200 px, always shown), Items (50 px), Duration (75 px), Total size (75 px). Right-clicking
   the header gives Columns > Items, Duration, Total size, each with a tick. A new install shows name and Items. The
   choice is kept across closing and restarts.
3. One row per playlist in playlist order, 19 px each at 96 DPI, every other row faintly shaded, numbers right
   aligned. A name too long for its column ends in "..." and its full text shows in a tooltip while hovered.
4. The active playlist is drawn in blue. Selected rows have a light blue background while the window has focus and
   a grey one when it does not; the focused row has a frame.
5. Duration is the sum of every entry's length: "2:57", "59:59", "1:00:00", "23:59:59", "1d 0:00:00", "1d 1:01:01",
   "1wk 0d 0:00:00", "3wk 2d 4:00:00", cut with "..." when the column is narrow. When some entries have no known
   length it starts with "> " ("> 1:00:00"; "> 0:00" when none is known). Total size counts each distinct file
   once, in binary units ("57.6 KB", "3.43 MB", "> 3.43 MB" with unknown sizes, "0 B" when empty).

Mouse:

6. One click selects; it does not activate. A double click activates without starting playback. A middle click
   does nothing; a double click on empty space does nothing; a slow second click does not start renaming.
   Ctrl+click adds and removes, Shift+click extends.
7. Right-click on a playlist: Activate (Enter, the default item), Rename (F2), Remove (Del), Create new (Ctrl+N), a
   line, Cut (Ctrl+X), Copy (Ctrl+C), Paste (Ctrl+V, greyed while the clipboard holds no playlists or files),
   Restore > (only while foobar2000's list of removed playlists is not empty), a line, Contents > (the context menu of
   the playlist's tracks, only when it has tracks). An autoplaylist adds "Autoplaylist ..." after Create new. On empty
   space only Create new (and Paste) are enabled. With several playlists selected, Activate and Rename are greyed.
8. Dragging selected playlists moves them: dropped between rows they go there, dropped on empty space they go to the
   end, dropped onto the selection itself nothing happens. Files or a folder dragged in from Explorer: over a
   playlist that row gets a frame and the files are added to it (it is not activated); over empty space an insertion
   line shows after the last row and a new "New Playlist (n)" holds them. The drop reports Link to the source
   (measured 2026-12-05).

Keyboard:

9. Enter activates the focused playlist; Space does nothing. Up, Down, Home, End, Page Up and Page Down move the
   focus; Shift extends; Ctrl+A selects all. Typing jumps to the first name starting with what was typed; typing the
   same letter again moves to the next name starting with it. Ctrl or Alt with the arrows does nothing.
10. F2 renames in place (also a locked playlist; the lock decides). Enter or clicking another row keeps the new name,
    Esc cancels, an empty name is accepted as it is.
11. Del removes the selected playlists at once without asking; they go to foobar2000's list of removed playlists.
    Ctrl+Z does nothing.
12. Ctrl+N creates "New Playlist" at the end, activates it and starts renaming it.
13. Ctrl+C puts the selected playlists on the clipboard in foobar2000's own formats (`foobar2000_playable_location_
    format`, {0A40946C-5C1B-4d6c-8A6F-19FC5941FE32}, {6AD9F36A-0948-44e6-A9D7-772868AA08CC}), as files for Explorer
    (`FileGroupDescriptorW`, `FileContents`) and, for a single playlist, its name as text. Ctrl+X does the same and
    removes them. Ctrl+V inserts copied playlists before the focused one; with files on the clipboard it creates
    "New Playlist (2)" (the next free number) holding them; with plain text it does nothing. The panel differs in
    one point: a pasted or dropped playlist keeps Unison's id or mirror mark only when no other playlist holds it
    (after Cut, the playlist goes on being the mirror); a copy of a playlist that is still there gets none, so the
    original stays the mirror, or on a leader keeps its id, and the copy is an ordinary playlist (audit 2026-12-05,
    H9). A copy made by another component or by the built-in Playlist Manager carries the mark; when two
    mirrors carry one mark, the one whose name and tracks match what was last applied keeps it, and on a tie the one
    higher in the list.
14. Renames, new and removed playlists, reorders and changed contents made anywhere else show at once.

Still to measure, side by side with the panel: dragging playlists out to Explorer and to the playlist tabs; how the
playing playlist is drawn while something plays (the VM has no audio); custom Default UI colours and 2.x dark mode
(Jon's own screenshot shows his dark colours followed); resizing and reordering columns and whether that is kept;
clicking a column header; how a sum of lengths with fractions of a second is
rounded.

### 20.2 The status column

A fifth column, "Sync", after the built-in ones and switched on and off in the same Columns menu (on by default).
What it says comes from the role's own state, read on the main thread; the panel never changes a mirror itself.
Words only (Jon, 2026-12-05); there is no setting for the column's look.

| Where | State | Word |
|---|---|---|
| Follower | a mirror that is an exact copy of the leader's playlist | synced |
| Follower | a mirror holding moves, removals or additions made here | edited |
| Follower | a mirror whose newer tracks from the leader are on their way | updating |
| Follower | a mirror while the leader cannot be reached | offline |
| Follower | a mirror left as it is: locked by another component, given up after 3 copies in 10 minutes, on the never-sync list, one the leader cannot send, or one whose last update could not be put in | held |
| Follower | a playlist of its own named like a leader's playlist, or a mirror the leader deleted, waiting under Decisions | decision |
| Follower | a playlist of its own, including "(local)" copies | (blank) |
| Leader | a playlist followers receive | shared |
| Leader | a playlist on the never-sync list, an autoplaylist, or one too large to send | not shared |
| Off | every playlist | (blank) |

The tooltip over the cell is a sentence with the detail, for example "Mirror of ROBOT-PC: 2 removed here, own
order"; the leader's "not shared" says why. Where two playlists of one's own share a name and only one is the
subject of a decision, the one with the tracks it had when it was asked about is marked, wherever it stands now (the
hash of a playlist is kept until it changes, so a paint reads nothing). The roles tell the panel and the page when their
state changed, 200 ms after the first change so that a busy sync does not redraw at every step; nothing looks for changes
on a timer. Each state is worked out in `src/core` (the follower and leader engines answer it per playlist) and tested
there.

For the keyboard and screen readers the same sentence is part of the row's accessible description. When a row whose word
is anything but plain "synced" or "shared" gets the focus, foobar2000's status bar shows the sentence for 8 seconds.

### 20.3 Built how

- A Default UI element (`ui_element`) whose list is libPPUI's `CListControl` with foobar2000's colours
  (`CListControlFb2kColors`) and its dark mode, plus a main menu command that opens the same list in a window of its
  own, as the built-in one does.
- Every action calls the same SDK services the built-in one must use: `playlist_manager` for activate, rename,
  remove, create, reorder and the removed-playlists list; `ole_interaction` for the clipboard and drag-and-drop
  formats; `contextmenu_manager` for the Contents submenu; `pfc::format_time` and `pfc::format_file_size_short`
  for the Duration and Total size text (both read in the SDK's source: they give exactly the strings of 20.1).
- The window opened from the View menu is foobar2000's own element host, which runs the keyboard shortcuts before
  the list sees a key, so Ctrl+N made a playlist without the rename the built-in one starts. The panel takes its
  own keys (F2, Del, Ctrl+N, Ctrl+C, Ctrl+X, Ctrl+V) through a `message_filter` while the list has the focus;
  every other key reaches the shortcuts as before.
- libPPUI's drop target never sets the effect in `Drop`, so a drop reported the source's whole allowed set
  (Copy, Move and Link) back; from Explorer a Move can mean the files are deleted at the source. The panel registers
  its own drop target on the list instead: one effect (Link for files, Copy for playlists, Move only for its own
  reorders), the frame and insertion line of item 8, and libPPUI's own reorder left as it is.
- libPPUI and the helpers are built from the SDK's own project files with the component's flags (`/MD`,
  `/d2notypeopt`, `_DISABLE_CONSTEXPR_MUTEX_CONSTRUCTOR`) put over theirs (`tools/build.ps1`).
- Tests: rig `manager` runs every item of 20.1 against the built-in Playlist Manager and against the Unison one in the
  same foobar2000 and compares what each did; 1.6.20, 2.26.3 x86 and x64.

### 20.4 Revert to leader

Jon, 2026-12-14: "Is there a simple way on a follower to revert an edited playlist back to leader? like right
clicking on it in playlist viewer and pressing revert to leader, it undoes any changes follower has made and goes back
to the exact contents of the leader and continues following the leader entirely". Question prompt, same day
(verbatim): name "Revert to leader (Recommended)"; "No question, just do it" (the backup is the safety net); "Unison
Playlist Manager only (Recommended)"; "Greyed unless edited, all selected (Recommended)".

- The one item the panel adds to the built-in menu of 20.1 item 7: on a follower only (absent while Off or Leader),
  after Create new and a line. It is greyed unless the selection holds a mirror of the followed leader with changes
  of its own that is not on the never-sync list (`FollowerEngine::revertible`), whatever its word in the Sync column
  ("edited", or "offline" or "held" with changes). Own playlists and "(local)" copies never qualify.
- Choosing it reads the selection again and hands the mirrors that qualify to the engine (8.5); the console says
  `reverting "Rock", "Jazz" to the leader's playlists, after a backup`. A mirror left alone (locked, or given up
  after 3 copies) is reverted once it is taken up again.
- Tests: core tests `follower_reverts_*` and `follower_offers_a_revert_*`; rig `revert` (a 1.6.20 leader, followers
  on 1.6.20, 2.26.3 x86 and x64): the item's place and state on each kind of row and on empty space, one and three
  selected, backups, the console line, the mirrors following the leader afterwards, a revert while the leader is
  closed, and the item gone while Off or Leader.

### 20.5 Detach from leader

Jon, 2026-12-24, question prompt: "Detach from leader" (the playlist stays as it is and stops syncing; the leader's
version is not mirrored on that PC again until Mirror again under Decisions). It stands right under Revert to leader,
on a follower only, greyed unless the selection holds a mirror of the followed leader, in whatever state. It asks
nothing, since Mirror again undoes it. What it does is in 8.5. Rig `detach`.

### 20.6 When the list changes meanwhile

- A name being typed is dropped when a playlist is added, removed or moved, as the built-in one does (seen on 1.6.20 and
  2.26.3): the row under the box may be another playlist by then.
- Files dropped on a playlist go into that playlist even if the list changed while they were read: it is marked with a
  runtime property, which moves with it. If it is gone, they go into a new playlist.
- With no row focused, the menu key opens the menu at the list's corner.

## 21. Limits worth knowing

Known and accepted; not in the README unless people meet them.

- **Network key.** It keeps other PCs from following and followers from being led by a stranger. Nothing after the
  greeting is encrypted. Someone who records one greeting can try keys against it offline, so a short key can be found;
  a long random one cannot. The key is stored as plain text in foobar2000's settings.
- **No key.** Anyone on the network can read the leader's playlists, and a stranger who poses as the leader can make
  followers put paths of their choice into mirrors; Windows may then send the user's name and password hash to a server
  named in such a path when the tags are read.
- **"synced"** means: the same as the leader's list as it last arrived.
- **Windows Firewall.** If its question on the leader was closed or refused, Windows has made a rule that blocks
  foobar2000, and it does not ask again: allow foobar2000 in "Allow an app through Windows Firewall".
- **A leader with a new identity** (its profile was made new, or moved to another Windows): followers say that a
  different leader answers at that address. Choosing it once under Leader to follow and pressing Apply continues; mirrors
  are paired by name.
- **Autoplaylist ...** in the panel's menu hands foobar2000 a row number; if the list changes while that window is open, it
  is foobar2000's to notice.
- **Duplicates.** Where the leader's playlist holds a track several times, a change made here to one of the copies can
  move to another copy of the same track at the next edit on the leader (8.5).
- **Never tested**: a leader with more than 16 followers in real foobar2000s, and Windows 7.
