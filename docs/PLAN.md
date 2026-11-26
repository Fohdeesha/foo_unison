# foo_unison: design and build plan

Written 2026-11-26. This is the document to build from. Section 2 holds the decisions Jon made; everything after it
follows from them. Where the plan chooses something he was not asked about, it says "plan's choice" so it can be
overruled. Section 18 lists what must be checked before the code that depends on it is written.

## 1. What the component does

One foobar2000 is the **main** PC. It is only read from. Other foobar2000 installs are **followers**: they find the
main PC on the LAN by themselves, mirror its playlists, and keep them in step within seconds of a change. All PCs see
the same network drive under the same paths, so a playlist entry is a path and nothing is translated.

Separately, on foobar2000 1.x the component saves foobar2000's configuration and playlists to disk shortly after they
change, so a crash no longer loses days of edits. foobar2000 2.x does this by itself.

"Main" and "follower" are working words. The words shown in the user interface are not decided (section 19).

In version 1:

- role per install: off, main, follower
- followers discover main PCs automatically; a manual address is the fallback
- mirror: new playlists, content changes, renames, deletions
- a follower's own playlists are never touched; edits to a mirror are split off into a local copy
- crash-protection autosave on 1.x
- one build for foobar2000 1.6.20 (32-bit), 2.x 32-bit and 2.x 64-bit

Designed for now, built later (section 17): followers push their own playlists to the main PC, where they appear as
separate playlists named after the follower and never change the main PC's own.

Not planned: syncing other foobar2000 settings, syncing over the internet, translating paths.

## 2. Decisions (Jon, 2026-11-26)

| # | Question | Decision |
|---|---|---|
| 1 | How the PCs talk | Direct on the LAN: the main PC listens on one TCP port, followers find it with a UDP broadcast and stay connected. |
| 2 | Editing a mirrored playlist on a follower | Allowed. The edited version is split off as a separate playlist "Name (local)" and the mirror is put back to match the main PC. |
| 3 | A playlist is deleted on the main PC | Followers delete their mirror too. Generated playlists such as "Selection" must never be synced or deleted. |
| 4 | A playlist is renamed on the main PC | The follower's copy is renamed. Names pair playlists the first time; after that a hidden ID inside each playlist tracks it. |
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
| 19 | Two-machine tests | A second test PC is available and scripts can be run on it. It is a PC in real use with its own foobar2000, which is never touched. |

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
| `WSAAsyncSelect` sockets on a message-only window work in 1.6.20 and 2.26.3: 4 MB over loopback in 27 to 46 ms, intact, also while a modal box or a menu is open. A send loop that runs until the socket would block held the thread for up to 26 ms | probe in the test driver |
| Three instances on one machine can bind one UDP port with `SO_REUSEADDR`; a limited and a directed broadcast reach all three, a unicast datagram reaches only the first that bound | probe, 1.6.20 with 2.26.3 x86 and x64 |
| Making 40,000 handles from distinct paths (4.7 MB of path text) takes 115 to 120 ms; inserting them takes 1 to 3 ms | timed in the test driver |
| `load_info_async` with the background, delayed-window and no-error flags shows a "Processing Files" window once a call runs longer than about half a second, on both generations. `op_flag_silent` (2.x only) shows none; the task from `metadb_io_v4::spawn_load_info` run on a worker shows none on either | 6,000 files, 1.3 to 1.9 s, window titles polled |
| The core's own generated playlist is named "Library Viewer Selection" in 1.6.20 and 2.26.3; "Selection" comes from foo_facets | strings in the binaries |
| 1.6.20's default interface has no "Duplicate playlist"; 2.26.3's has | strings in the binaries |
| On 1.6.20, Apply in Preferences writes the configuration to disk but not the playlists: a setting applied there survived a kill, a playlist made after it did not | autosave scenario |
| Each `main_saveconfig()` on 1.6.20 rewrites `playlists-v1.4\index.dat`, `library\filters`, `library\folders`, `theme.fth` and `version.txt` even when nothing changed, and the playlist files that changed | profile files compared before and after |
| A package is installed with `foobar2000.exe /addcomponent <file>`; only the DLL for the running architecture is extracted, to `user-components\foo_unison` or `user-components-x64\foo_unison` in the profile | install scenario |

Jon's own 1.x profile (read only, 2026-11-26): 112 playlists, 8.9 MB of playlist files, the largest 3.6 MB; one
playlist named "Selection".

## 4. Architecture

```
            main PC                                      follower PC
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

Two layers:

- **core**: plain C++20, no foobar2000 SDK, no windows. Message encoding, the two session state machines, the
  manifest diff, the mirror plan, the split and clash rules. It takes bytes and events in and gives bytes and actions
  out; it never touches a socket or a playlist itself. Everything in it is unit-tested without foobar2000.
- **host**: the foobar2000 component. Reads and changes playlists through the SDK, owns the sockets and timers, shows
  the settings page, and feeds the core.

**Threads (plan's choice):** everything runs on foobar2000's main thread, with one exception: reading tags of new
tracks, which is foobar2000's own load task run on a short-lived worker (8.3). Sockets are non-blocking and report through
window messages (`WSAAsyncSelect`) to one hidden message-only window that also owns the timers. Reasons: every
playlist call must be on the main thread anyway; the measured cost of reading, hashing and applying playlists is a
few milliseconds; with no worker thread there is nothing to lock, nothing to join at exit and no way to block
shutdown on a stalled socket. Rules that keep this safe:

- no blocking call on the main thread: no blocking `connect`, `send`, `recv`, no name lookup. A host name typed by
  hand is resolved in a short worker (`fb2k::splitTask`) that posts the address back.
- no single step may hold the main thread for long: one playlist is read, sent or applied per message, then control
  returns to the message loop. Within a playlist the work is capped per message too: at most 256 KiB sent or
  received, and at most 4,000 handles made (a send loop without a cap held the thread for 26 ms; 40,000 handles take
  about 118 ms).
- a timer or socket message can arrive while another component runs a modal loop. Every playlist change the
  component makes checks the result of the call; on refusal it stops and retries on the next timer tick.
- playlist changes are never made from inside a playlist callback. Callbacks only set flags and start timers.

## 5. Identity and the data that travels

- **Instance id**: every install makes a random 16-byte id on first run and keeps it. **Instance name**: defaults to
  the computer name, editable.
- **Playlist id (main PC)**: a random 16-byte id stored in the playlist as a persistent property (property GUID
  `P_MAIN_ID`), given the first time the main role sees the playlist. If two playlists carry the same id (the user
  duplicated one), the one at the lower index keeps it and the other gets a new id.
- **Mirror tag (follower)**: a persistent property (`P_MIRROR`) on each mirror: format version, main instance id,
  playlist id, the content hash last applied, the name last applied. It is saved by foobar2000 together with the
  playlist's contents, so the two cannot disagree after a crash. If two follower playlists carry the same mirror tag,
  the lower index stays the mirror and the tag is removed from the other.
- **Entry**: the exact path string from `metadb_handle::get_path()` plus the subsong index.
- **Content hash**: the first 16 bytes of SHA-256 over all entries in order (for each: length-prefixed path, subsong).
  The name is not part of it. SHA-256 and HMAC come from Windows (`bcrypt.dll`), behind a small interface so the core
  tests can use them too.
- **Manifest**: the main PC's list of synced playlists: id, name, entry count, content hash, in tab order, with a
  generation number that rises with every change.

A playlist is **synced** by the main PC when all are true: its name is not on the ignore list (compared without
regard to case), it is not an autoplaylist (`autoplaylist_manager::is_client_present`), and it did not come from a
follower (reserved for section 17).

## 6. Network

### 6.1 Discovery (UDP)

- Port 47816 by default (plan's choice; changeable under Advanced preferences, and it must match on all PCs).
- A main PC binds UDP `0.0.0.0:47816` with `SO_REUSEADDR` and answers queries. It sends nothing by itself.
- A follower sends one query from a throwaway socket to `255.255.255.255` and to the directed broadcast address of
  each IPv4 adapter, then collects answers for 1.5 s. It never listens on a fixed port, so a follower needs no
  inbound firewall rule.
- A follower queries: when the settings page asks for the list; at start; and while it has no connection, after 2 s,
  5 s, 15 s and then every 30 s. Before each query it first tries a plain TCP connect to the last address that
  worked, which also covers networks where broadcast does not pass.
- IPv4 only in version 1.
- Several instances on one machine (the test rigs) all receive a broadcast query, because every main PC binds with
  `SO_REUSEADDR`; a query sent to one address reaches only one of them, so rigs give each main PC its own TCP port.

```
query     "FUNI" | kind=1 | proto_major | nonce[8]
announce  "FUNI" | kind=2 | proto_major | nonce[8] (echo) | main_id[16] | tcp_port u16 | flags u8 | name_len u16 | name
          flags bit 0: a key is required
```

### 6.2 Session (TCP)

- The main PC listens on TCP 47816 by default (a setting). If the port is taken it says so in the settings page and
  the console and does not serve. At most 16 followers at a time.
- A follower connects out, and the connection stays open. Either side sends a ping after 30 s of silence and drops
  the connection after 90 s without any frame.
- Frame: `length u32 | type u8 | payload`, little-endian, payload at most 1 MiB. Numbers inside payloads are
  little-endian; "varint" is the usual 7-bits-per-byte form.

| Type | Direction | Payload |
|---|---|---|
| 1 CHALLENGE | main to follower | proto_major, proto_minor, main_id[16], nonce_m[16], flags (bit 0: key required) |
| 2 HELLO | follower to main | proto_major, proto_minor, follower_id[16], nonce_f[16], proof_f[32], name |
| 3 WELCOME | main to follower | proof_m[32], main name |
| 4 REFUSED | main to follower | reason: 1 version, 2 key, 3 not serving, 4 full |
| 5 MANIFEST | main to follower | generation u64, count u32, then per playlist: id[16], hash[16], entry count u32, origin[16] (zero in version 1), name |
| 6 GET | follower to main | id[16] |
| 7 PLAYLIST_PART | main to follower | id[16], hash[16], total entries u32, part index u32, last u8, bytes |
| 8 GONE | main to follower | id[16] |
| 9 PING / 10 PONG | both | token u64 |
| 11 BYE | both | none |
| 32 to 47 | reserved | follower push (section 17) |

- `proof_f = HMAC-SHA256(key, "F" | nonce_m | nonce_f | follower_id | main_id)`,
  `proof_m = HMAC-SHA256(key, "M" | nonce_f | nonce_m | main_id | follower_id)`. With an empty key on the main PC the
  proofs are not checked. A follower with a key set refuses a main PC whose proof is wrong. The key itself never
  travels. Playlist data is not encrypted. The key is stored as plain text in foobar2000's configuration.
- Versions: the major number must match or the main PC answers REFUSED 1; the lower minor number is used.
- Entries inside PLAYLIST_PART are front-coded, because neighbouring tracks share most of their path:
  `shared varint | rest_len varint | rest bytes | subsong varint`, where `shared` is the number of leading bytes equal
  to the previous entry's path. The byte stream runs across parts; a part is at most 256 KiB.
- The main PC builds a playlist's bytes when it is asked, from the live playlist, and keeps nothing afterwards. The
  hash in PLAYLIST_PART is the hash of what was sent; if the playlist changed since the manifest, the follower simply
  ends up with the newer state and the next manifest agrees.
- A follower asks for one playlist at a time.

### 6.3 Windows Firewall

Requirement (Jon, 2026-11-26): the component must work the same whether Windows Firewall is on, switched off, or its
service is stopped or disabled. He has seen programs that ask about the firewall lock up or refuse to install on such
systems.

So the component has nothing to do with the firewall at all:

- It never calls a firewall interface (`INetFwPolicy2`, `INetFwMgr`), never runs `netsh`, never queries or starts the
  firewall service, never asks for elevation. It only opens ordinary sockets.
- Installing the component and starting foobar2000 with it open no socket: the role is off until the user picks one.
- Every socket call is non-blocking and every failure (`WSAStartup`, `socket`, `bind`, `listen`, `setsockopt`,
  `WSAAsyncSelect`, `connect`, `sendto`) is handled: the reason is shown in the settings page and the console, the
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

## 7. Main role

1. On switching to main: give ids to synced playlists that lack one, hash each (one playlist per message), build the
   manifest, open the sockets.
2. A dynamically registered `playlist_callback` (items added, removed, reordered, replaced; playlist created, renamed,
   removed, reordered, locked) marks playlists dirty and starts a timer: 2 s after the last event, at most 10 s after
   the first.
3. On the timer: re-check ids, re-hash only the dirty playlists, rebuild the manifest. If it differs from the last
   one, raise the generation and send it to every connected follower.
4. On GET: read that playlist, encode, send in parts. Unknown id: GONE.
5. The main role changes nothing in foobar2000 except writing `P_MAIN_ID` properties.
6. The startup burst of `on_playlist_created` on 1.x happens before the role starts and is not seen. Callbacks are
   registered only after `on_init`.

## 8. Follower role

### 8.1 Connecting

The follower follows one main PC, chosen once from the discovered list (or typed). It stores that main PC's id, name
and last address. On WELCOME it checks its mirrors (8.4), then processes the manifest.

### 8.2 Processing a manifest

For each entry, in order, skipping entries whose name is on the follower's own ignore list and ids on its "not wanted
here" list:

1. **A mirror with this id exists.** If its name differs from the entry's name and the user did not rename it
   (8.5), rename it. If its applied hash differs from the entry's hash, fetch and apply (8.3).
2. **No mirror, and no local playlist has that name.** Create a playlist at the end, fetch, apply, tag it.
3. **No mirror, and a local untagged playlist has that name.**
   - It is an autoplaylist or locked: leave it alone and go to case 2 (two playlists then share the name).
   - Its content hash equals the entry's hash: adopt it (write the tag).
   - Otherwise it is a **clash**: nothing happens to it until Jon decides (8.6).

Then, for every mirror of this main PC whose id is not in the manifest: it was deleted on the main PC.

- If it has unsplit local edits, split them off first (8.5).
- If this manifest would delete 5 or more mirrors, or more than a quarter of all mirrors (plan's reading of "a
  quarter": strictly more than 25 percent, counted before deleting), delete none of them and ask (8.7).
- Otherwise delete it. The mirror tag is removed first: foobar2000 keeps removed playlists in its recycler and
  restores them with their properties, so a playlist the user brings back that way is an ordinary playlist and is
  not deleted again.

A playlist with an ignored name is never adopted, renamed, changed or deleted by the follower, whatever the main PC
says.

### 8.3 Applying content to a mirror

- Decode the entries. Compare with the mirror's current entries: keep the common leading and trailing runs, remove
  the middle, insert the new middle at that position. An append therefore only inserts; a small edit touches few
  items; selection and playback elsewhere in the playlist are not disturbed.
- Handles for new entries come from `metadb::handle_create(path, subsong)` with the path exactly as received, at
  most 4,000 per message.
- No undo point is made for these changes.
- After the change, update the mirror tag (hash, name).
- New entries whose tags are not known are queued and read 500 at a time, one batch at a time, with no window: the
  task from `metadb_io_v4::spawn_load_info` (there since 1.5) is started on the main thread, run on a worker made
  with `fb2k::splitTask`, and finished on the main thread. Its abort flag is set at `initquit::on_quit`.
  `load_info_async` is not used: it shows a "Processing Files" window whenever a batch takes over half a second. A
  setting turns tag reading off.
- While the component changes playlists, a guard flag is set; callbacks seen under the guard are its own and are
  ignored.

### 8.4 Checking mirrors after connect

For each mirror of the followed main PC: compute the content hash and compare with the tag. A difference means it was
edited when the component was not looking (foobar2000 killed between edit and split, component disabled for a while).
Treat it as a local edit (8.5). One playlist per message.

### 8.5 Local edits: split off

A dynamically registered `playlist_callback` on the follower watches mirrors. An event outside the guard that changes
entries or order, or renames the playlist, marks that mirror edited and starts a 1.5 s timer (restarted by further
edits). On the timer, for each edited mirror:

1. If its content hash equals the tag's hash and its name equals the tag's name, the user undid the edit: nothing to
   do.
2. If its content equals the last copy split from it, nothing to do.
3. Otherwise create a new playlist directly after the mirror holding the mirror's current entries, with no tag.
   Its name is the user's new name if they renamed the mirror, else "Name (local)"; if that name exists, "Name
   (local 2)", "Name (local 3)" and so on.
4. If the mirror was the active playlist, make the new copy active.
5. Put the mirror back: rename it to the tag's name if needed, and fetch and apply the main PC's content. If there is
   no connection, the mirror stays as it is and is put back after the next connect.

The copy is the follower's own playlist from then on. It is never changed or deleted by the component.

A follower deletes a mirror (`on_playlists_removing` reads the tag before it is gone):

- default: the id goes on the "not wanted here" list with its name; the settings page lists it with a "Mirror again"
  button. If the user restores the playlist from foobar2000's recycler it comes back with its tag; a tagged mirror
  that exists takes the id off the list again.
- with "Deleted mirrors come back" ticked: nothing is remembered, and the next manifest pass recreates it.

### 8.6 Clashes (same name, other tracks, first pairing)

Clashes are collected and shown in one window, once per connection when there are new ones, and reachable from the
settings page while any are open ("3 playlists are waiting for your decision"). Per playlist:

- **Keep mine as "(local)"**: the follower's playlist is renamed "Name (local)" (numbered if taken) and a fresh
  mirror takes the plain name.
- **Replace mine**: the follower's playlist becomes the mirror; its content is replaced.
- **Do not mirror this one here**: the id goes on the "not wanted here" list.

Until a choice is applied, that playlist is not touched and that id is not mirrored. The window is not modal and
never opens from inside a callback.

### 8.7 Many deletions at once

A window: "The main PC removed N playlists: [names]. Delete them here too?" with **Delete them** and **Keep them**.
Keep removes the mirror tags, so they become ordinary playlists. Until answered, those mirrors stay as they are and
the rest of the manifest is applied.

### 8.8 Changing roles

- Follower to off: mirrors stay as they are, tags included.
- Follower to another main PC: mirrors of the old one are no longer managed (their tag names another main PC). A
  same-named playlist on the new main PC is adopted if identical, else it is a clash.
- Any role change takes effect on Apply, without a restart.

## 9. Autosave (foobar2000 1.x)

- Active when the running foobar2000 is older than 2.0 (`core_version_info_v2::test_version(2,0,0,0)` false) and the
  setting is on. On 2.x the controls are greyed with a note that foobar2000 saves by itself.
- A playlist callback (content, order, created, renamed, removed, reordered; not selection, focus or tag updates)
  sets a dirty flag. The first dirty event starts a one-shot timer of N minutes (default 5).
- On the timer: call `standard_commands::main_saveconfig()` on the main thread, clear the flag. If the call returns
  false, try again after 30 s.
- Fallback: if no save of this kind happened for M minutes (default 60, 0 turns it off), save once. This catches
  settings changes that no callback reports.
- Nothing is saved while nothing changed, apart from the fallback. No save is started during shutdown.
- Changes the follower role makes count as changes, so synced playlists are saved by the same rule. The component
  marks the flag itself whenever it writes a playlist property, because property writes fire no callback.

## 10. Settings

Stored as legacy `cfg_var` objects (target 80), one GUID each; seen to persist on 1.6.20 and 2.26.3.

| Setting | Default | Where |
|---|---|---|
| Role: off / main / follower | off | page |
| This PC's name | computer name | page |
| TCP port (main) | 47816 | page |
| Network key | empty | page |
| Ignore list, one name per line | Selection, Library Viewer Selection | page |
| Followed main PC: id, name, last address | none | page (list + manual address) |
| Deleted mirrors come back | off | page |
| "Not wanted here" list | empty | page (list + Mirror again) |
| Read tags of new tracks in the background | on | page |
| Autosave on | on | page |
| Autosave minutes | 5 | page |
| Fallback save minutes | 60 | page |
| Discovery UDP port | 47816 | Advanced preferences |
| Verbose console log | off | Advanced preferences |
| Instance id | random at first run | hidden |

The page (Preferences, under Tools) is a plain Win32 dialog resource implementing `preferences_page_v3` with Apply and
Reset, dark mode on 2.x through `fb2k::CCoreDarkModeHooks` (needs no extra library; does nothing on 1.x). It shows:
the role; for main, "listening on port N, K followers connected" or the error; for follower, the discovered main PCs
with a Refresh button, a manual address box, the state ("connected to X, 87 playlists mirrored, last change 14:02"),
a **Sync now** button, and the waiting decisions. Sync now reconnects if needed, asks for the manifest again and
re-checks every mirror.

Console: one line for each connect, disconnect, refusal with its reason, and each sync pass with counts ("3 updated,
1 created, 0 deleted"). Per-message detail only with the verbose switch.

## 11. Efficiency budget

These are requirements, checked in milestone 6.

| Situation | Allowed |
|---|---|
| Any role, nothing changing | no timer shorter than 30 s, no playlist reads, no disk writes |
| Main PC, connected follower, idle | one ping and pong per 30 s |
| Follower without a main PC | one small UDP datagram and one TCP attempt per 30 s |
| Main PC after an edit | re-hash only the playlists that changed, once per 2 to 10 s of editing |
| Any step on the main thread | under 20 ms for a 20,000-entry playlist |
| Memory held while idle | under 1 MB beyond the DLL itself; no playlist copies kept |
| Disk | only foobar2000's own saving: at exit, and by autosave under its rule |
| DLL size | under 400 KB per architecture |

## 12. When things go wrong

| Event | Behaviour |
|---|---|
| Main PC not running | Followers keep their mirrors, retry quietly under 6.1. |
| Main PC restarts | Followers reconnect within about 30 s, check mirrors, process the manifest. |
| Connection drops in the middle of a playlist | The partial data is thrown away; the mirror is untouched; fetched again after reconnect. |
| foobar2000 on a follower is killed while applying | Tag and content are saved together by foobar2000; after restart 8.4 finds any mismatch. On 1.x, changes since the last save are simply gone and are fetched again. |
| Main PC lost playlists (crash without autosave, restored backup) | Deletions above the threshold wait for an answer (8.7); content changes are applied. |
| Wrong key | REFUSED 2; the follower shows "key refused" and retries only every 30 s. |
| Version mismatch | REFUSED 1; shown in the settings page with both versions. |
| Port in use on the main PC | Not serving; reason shown in the settings page and console; tried again every 30 s. |
| Firewall service stopped or disabled, or any socket call failing | Never a hang or a message box. If sockets work, the component works; if a call fails, the reason is shown and it retries every 30 s. |
| Firewall on and the prompt unanswered or refused | The main PC shows "listening" with no followers connected; followers keep retrying quietly. |
| A track's file is missing on the follower | The entry stays in the playlist, as it would in foobar2000. |
| Two playlists with one name on the main PC | Both sync; ids keep them apart. First pairing by name takes them in order. |
| A playlist call is refused (modal loop elsewhere, shutdown) | Stop the pass, retry on the next tick; give up at shutdown. |
| A malformed or oversized frame | Close the connection; never crash. Every length is checked against the frame and the limits. |
| More than 16 followers | REFUSED 4. |

## 13. Repository layout

```
src/core/            model, codec, protocol, hash interface, sessions, manifest diff, mirror plan, ignore list
src/host/            component entry, settings, playlist host, callbacks, sockets and timers, roles, autosave,
                     preferences page, decision windows, crypto (bcrypt), log, resources
tests/core_tests/    console program, own small test runner
tests/testdriver/    foo_unison_testdriver: a test-only component that performs scripted playlist edits and dumps
                     playlists to a file; never packaged
tests/rigs/          PowerShell scenarios that set up portable installs and drive them; Rig.psm1 holds what they share
tools/build.ps1      builds SDK libraries, core, component (Win32 and x64), tests; checks the DLL's size, imports
                     and export; packages
tools/vm.ps1         sends a commit or the working tree to the build VM, builds and runs scenarios there under the
                     machine locks, brings results back to build/vm/<task>/
tools/desktop-task.ps1   runs one scenario in the VM's logged-in desktop session and waits for its result
tools/msbuild/       the compiler and linker settings every project of ours imports
third_party/foobar2000-sdk/   SDK 2026-10-01 as shipped plus the one edit below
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
  files for `pfc`, `foobar2000_SDK`, `foobar2000_component_client`; the component links those and
  `shared-Win32.lib` / `shared-x64.lib`. libPPUI, the SDK helpers, ATL and WTL are not used.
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
just over).

### 15.2 Rigs (real foobar2000)

Portable installs made from the official installers (`extras/foobar2000.org/downloads/`), as the probe did. The test
driver component gives the scenarios hands and eyes: it reads commands from a file (create, add paths, remove,
reorder, rename, delete, duplicate, save, dump all playlists to a file) and is only ever installed in rigs. A result
counts only when read back from the receiving foobar2000's dump.

Rig sets: main 1.6.20 with followers 1.6.20, 2.26.3 x86 and 2.26.3 x64; and main 2.26.3 x64 with a 1.6.20 follower.
On one machine each main PC gets its own TCP port.

Scenarios:

1. First sync of 112 playlists and 50,000 entries (the size of Jon's own set, with room), timed; idle afterwards with
   CPU and network measured.
2. Create, append, remove, reorder, sort, rename, delete on the main PC; each seen on every follower.
3. Non-ASCII names and paths; two playlists with one name; an empty playlist; a 20,000-entry playlist.
4. "Selection" on main and follower: never synced, never touched. An autoplaylist on the main PC: not synced.
5. Follower edits a mirror: copy appears, becomes active, mirror restored. Edit twice. Rename a mirror. Undo an edit
   inside the timer.
6. Follower deletes a mirror: stays gone; "Mirror again" brings it back; with the other setting it comes back by
   itself.
7. Clash at first pairing: each of the three choices; identical content is adopted without a question.
8. Six deletions at once: held, both answers. Four deletions: silent.
9. Follower off while the main PC changes, then back. Main PC restarted. Main PC killed. Follower killed in the
   middle of a large apply (with and without the "running" marker removed), then restarted.
10. Wrong key, right key, key only on one side. Two followers at once. Seventeen connections.
11. Port already in use. Garbage sent to the port. A client that connects and says nothing.
12. Autosave: edit, wait for the save, kill, restart, playlists there. The same with autosave off must lose them
    (this is the test that proves the test). No disk writes during an idle hour. Fallback save.
13. The same DLL in a 1.6.20 rig carrying the 2020 runtime files.
14. Install from the packaged `.fb2k-component` through foobar2000's own component installer, on 1.6.20 and 2.26.3.
15. The firewall in each state, on the main PC and on the follower in turn: profiles switched off (the usual state of
    the test machines); profiles on with no rule for foobar2000 (the Windows prompt appears, is left unanswered, then
    refused, then allowed); the firewall service (`MpsSvc`) stopped and set to disabled, also with the Base Filtering
    Engine stopped. In every state: install the package, start foobar2000, choose each role, open and close the
    settings page, exit. Passing means no hang, no error box, start and exit times as without the component, and sync
    working wherever Windows lets the traffic through. Changing a machine's firewall state is asked of Jon first
    (section 19) and put back afterwards.

### 15.3 Two machines

Discovery by broadcast and the Windows Firewall prompt can only be shown between two machines. Jon has named a second
test PC. Scenarios 1, 2 and 9 are repeated between it and the build VM with the firewall on, each machine taking each
role once, and the firewall prompt is recorded as a user would see it. The second PC runs a portable foobar2000 in a
throwaway folder like every other rig; nothing is built there, nothing is installed there, and the foobar2000 that
is installed on it is never started or changed. Its Windows Firewall is off, so the firewall prompt is shown with the
build VM as the main PC, if the firewall is on there; otherwise that prompt stays untested until Jon's own install.

### 15.4 Walk

Before anything is called working it is used as Jon will use it, start to finish, in real foobar2000 windows:
install the package on two rigs, set one to main and one to follower from nothing, watch the follower find the main
PC, change playlists, watch them arrive, edit a mirror, delete things. Every slow, confusing or unexplained moment is
written down, fixed and walked again.

## 16. Milestones

Each ends with: clean build for Win32 and x64, core tests passing, the listed rig scenarios passing on 1.6.20, 2.26.3
x86 and 2.26.3 x64, a commit, and a short report of what was seen and what was not tested.

| # | Delivers | Proven by |
|---|---|---|
| 0 | Repository skeleton, SDK in `third_party/`, `build.ps1`, `vm.ps1`, an empty component that loads and shows its version, packaging | loads in all three hosts and in the old-runtime rig; package installs through foobar2000 (scenarios 13, 14); section 18 checks done |
| 1 | Settings storage, preferences page skeleton, autosave | scenario 12 |
| 2 | Core: codec, protocol, sessions, manifest diff, mirror plan | 15.1 in full |
| 3 | Test driver component and rig scripts; main role with discovery answers and serving | a scripted test client built on the core fetches every playlist from a real main rig; scenario 11 |
| 4 | Follower role: discovery, connect, create, update, rename, delete mirrors, tag loading, ignore list, autoplaylist skip | scenarios 1 to 4, 9, 10, 15; then 15.3 |
| 5 | Local edits split off, local deletes, clash window, deletion guard | scenarios 5 to 8 |
| 6 | Settings page complete, states and errors shown, Sync now, README; efficiency budget measured; the walk | section 11 numbers; 15.4; all scenarios once more on the final package |
| 7 | Later: follower push (section 17) | its own plan |

Milestone 1 comes first after the skeleton because it is small, useful by itself on Jon's 1.6.20, and exercises the
whole path from settings page to packaged install.

## 17. Later: followers push to the main PC

Reserved now so it needs no protocol break:

- Manifest entries carry an `origin` id (zero for the main PC's own playlists).
- Message types 32 to 47 are kept for OFFER and PUT from follower to main, on the same connection the follower
  already holds.
- On the main PC a pushed playlist becomes its own playlist named "<follower name> - <playlist name>", tagged with
  the follower's instance id as origin. It never replaces or changes a playlist the main PC already has.
- The main PC does not sync a playlist back to the follower it came from; whether other followers receive it is a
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
   sends of a 4 MB transfer, behaviour while a menu or modal dialog is open. Answer: all work; the work per message
   is capped (section 4).
7. UDP broadcast between two foobar2000 instances on one machine with `SO_REUSEADDR` (needed for the rigs). Answer:
   broadcasts reach every instance, a unicast datagram only one.
8. How long `load_info_async` takes for a few thousand files on the real network drive, and whether a visible
   progress window ever appears with the chosen flags. Answer: a window does appear with those flags, so 8.3
   changed. Open: the timing on the real network drive; the build VM cannot reach it, so it is measured on the
   second test PC in milestone 4.
9. Whether a playlist callback registered at run time on 1.x sees any event for a property write. Answer: none.
10. A 4 MB playlist transfer and apply on a follower: longest main-thread stall. Answer so far: the parts were timed
    (118 ms for 40,000 handles unless split, 3 ms to insert them, 26 ms for an uncapped send step). Open: the whole
    path in the real follower, measured in milestone 4.

## 19. Open, for Jon

- The words shown for the two roles, and the component's display name. Asked before the settings page is built.
- The first version number. Asked before the first packaged build.
- The licence, and whether there is a GitHub repository.
- Which machine may have its firewall switched on, and its firewall service disabled (that needs a restart), for
  scenario 15, and when. All three known machines run with the firewall profiles off.
- For the later push feature: the questions in section 17.
