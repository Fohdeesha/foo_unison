#requires -Version 5.1
param(
    [string]$Platform = 'x64',
    [string]$Only = '',
    [string]$Case = ''
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent $PSScriptRoot
$build = Join-Path $root 'tools\build.ps1'
$tab = "`t"
$suites = @{
    net = @{ only = 'unison_net+net_tests'; program = 'net_tests' }
    core = @{ only = 'unison_core+core_tests'; program = 'core_tests' }
}

$cases = @(
    @{
        suite = 'net'
        name = 'results are handed to the main thread after stop'
        file = 'src\net\reactor.cpp'
        find = "$tab$tab${tab}if (alive->load()) task();"
        replace = "$tab$tab${tab}task();"
        filter = 'reactor_hands_nothing_to_the_main_thread_after_stop'
    },
    @{
        suite = 'net'
        name = 'a replaced timer runs for the hand-over of the old one'
        file = 'src\net\reactor.cpp'
        find = 'if (found == m_timers.end() || found->second.first != generation) return;'
        replace = 'if (found == m_timers.end() || generation == 0) return;'
        filter = 'reactor_timer_cancelled_after_it_was_handed_over_does_not_run'
    },
    @{
        suite = 'net'
        name = 'commands given while the thread is stopped run at the next start'
        file = 'src\net\reactor.cpp'
        find = "$tab${tab}if (!m_accepting) return;"
        replace = ''
        filter = 'net_thread_may_stop_before_the_objects_that_use_it'
    },
    @{
        suite = 'net'
        name = 'events of an older connection attempt are delivered'
        file = 'src\net\client.cpp'
        find = 'if (alive->load() && current->load() == attempt) task();'
        replace = 'if (alive->load()) task();'
        filter = 'net_only_the_newest_connection_of_a_follower_reports'
    },
    @{
        suite = 'net'
        name = 'the follower limit is decided when a connection opens, not at its greeting'
        file = 'src\net\server.cpp'
        find = 'if (!peer.session->accepted()) peer.session->set_room(followers() < m_config.most_followers);'
        replace = ''
        filter = 'net_connections_opened_before_the_main_filled_up_are_refused_at_the_greeting'
    },
    @{
        suite = 'net'
        name = 'discovery answers without a rate limit'
        file = 'src\net\server.cpp'
        find = 'if (++m_answers > kAnswersPerSecond) continue;'
        replace = ''
        filter = 'net_discovery_ignores_junk_and_answers_at_a_limited_rate'
    },
    @{
        suite = 'net'
        name = 'a destroyed server still reports events'
        file = 'src\net\server.cpp'
        find = "$tab$tab${tab}if (alive->load()) task();"
        replace = "$tab$tab${tab}task();"
        filter = 'net_survives_random_followers_restarts_and_abuse'
    },
    @{
        suite = 'net'
        name = 'a second request while one is in flight is dropped'
        file = 'src\net\client.cpp'
        find = 'if (!queued && m_wanted.size() < kMaxManifestEntries) m_wanted.push_back(playlist);'
        replace = 'if (!queued && m_wanted.empty() && !m_session->busy()) m_wanted.push_back(playlist);'
        filter = 'net_fetches_playlists_of_every_size_intact'
    },
    @{
        suite = 'net'
        name = 'the leader reads a closing connection only so many chunks at a time'
        file = 'src\net\server.cpp'
        find = 'for (std::size_t round = 0; to_the_end || round < (std::max)(m_config.reads_per_event, std::size_t{1}); ++round) {'
        replace = 'for (std::size_t round = 0; (to_the_end && false) || round < (std::max)(m_config.reads_per_event, std::size_t{1}); ++round) {'
        filter = 'net_main_notices_a_follower_that_closes_with_much_left_unread'
    },
    @{
        suite = 'net'
        name = 'a follower reads a closing connection only so many chunks at a time'
        file = 'src\net\client.cpp'
        find = 'for (std::size_t round = 0; to_the_end || round < (std::max)(m_config.reads_per_event, std::size_t{1}); ++round) {'
        replace = 'for (std::size_t round = 0; (to_the_end && false) || round < (std::max)(m_config.reads_per_event, std::size_t{1}); ++round) {'
        filter = 'net_follower_notices_a_leader_that_closes_with_much_left_unread'
    },
    @{
        suite = 'core'
        name = 'a change of the follower is never kept in the mirror'
        file = 'src\core\follower_engine.cpp'
        find = 'if (keep_local_edit(found, tag, entries, hash)) {'
        replace = 'if (m_host.count() > 1000000000 && keep_local_edit(found, tag, entries, hash)) {'
        filter = 'follower_keeps_its_own_order_in_a_mirror_and_still_takes_the_leaders_changes'
    },
    @{
        suite = 'core'
        name = 'a reorder is kept although its setting is off'
        file = 'src\core\local_changes.cpp'
        find = "`tif (edit.reordered && !rules.keep_order) return false;`n"
        replace = ''
        filter = 'follower_splits_an_edit_whose_setting_is_off'
    },
    @{
        suite = 'core'
        name = 'a track removed on the follower comes back with the leader''s next update'
        file = 'src\core\local_changes.cpp'
        find = '			if (found != skip.end() && found->second > 0) {'
        replace = '			if (found != skip.end() && found->second > leader.size()) {'
        filter = 'a_removed_track_stays_out_while_the_leader_changes'
    },
    @{
        suite = 'core'
        name = 'a track the leader adds goes to the end of an own order'
        file = 'src\core\local_changes.cpp'
        find = 'else if (match[i] == kInsert) placed.push_back(Placed{last, i});'
        replace = 'else if (match[i] == kInsert) placed.push_back(Placed{static_cast<long long>(kept_total) - 1, i});'
        filter = 'an_own_order_is_kept_while_tracks_come_and_go'
    },
    @{
        suite = 'core'
        name = 'a track added here and on the leader is there twice'
        file = 'src\core\local_changes.cpp'
        find = '		if (change > 0 && of(kept_in, key) > 0) {'
        replace = '		if (change > 0 && of(kept_in, key) > leader_keys.size()) {'
        filter = 'a_track_added_here_and_on_the_leader_is_there_once'
    },
    @{
        suite = 'core'
        name = 'use the leader''s order waits for the leader''s next change'
        file = 'src\core\follower_engine.cpp'
        find = "`t`ttag.local.own_order = false;`n`t`ttag.refresh = true;`n"
        replace = "`t`ttag.local.own_order = false;`n"
        filter = 'follower_puts_mirrors_back_in_the_leaders_order_on_request'
    },
    @{
        suite = 'core'
        name = 'mirrors are made exact copies without a backup'
        file = 'src\core\follower_engine.cpp'
        find = 'if (already_saved(SavedContent{id, std::string(), hash})) continue;'
        replace = 'if (m_host.count() < 1000000000) continue;'
        filter = 'follower_makes_exact_copies_again_after_saving_a_backup'
    },
    @{
        suite = 'core'
        name = 'a mirror changed while its backup was saved is made an exact copy without saving it again'
        file = 'src\core\follower_engine.cpp'
        find = 'if (already_saved(SavedContent{id, std::string(), hash})) continue;'
        replace = 'if (!m_saved_content.empty()) continue;'
        filter = 'follower_saves_a_mirror_changed_during_its_backup_again_before_making_it_an_exact_copy'
    },
    @{
        suite = 'core'
        name = 'an edit that brings a mirror back to the leader''s tracks is split off as a copy'
        file = 'src\core\follower_engine.cpp'
        find = "`t`tif (hash == tag.applied_hash) {"
        replace = "`t`tif (m_host.count() > 1000000000) {"
        filter = 'follower_makes_no_copy_when_an_edit_brings_a_mirror_back_to_the_leaders_tracks'
    },
    @{
        suite = 'core'
        name = 'the faster merge keeps a track the leader removed'
        file = 'src\core\local_changes.cpp'
        find = 'for (std::size_t k = kept_count; k < in_current; ++k) keep[static_cast<std::size_t>(items[g + k].place)] = 0;'
        replace = 'for (std::size_t k = kept_count; k + 1 < in_current; ++k) keep[static_cast<std::size_t>(items[g + k].place)] = 0;'
        filter = 'the_faster_local_change_code_gives_the_same_results_as_the_plain_one'
    },
    @{
        suite = 'core'
        name = 'the backup just written can be pruned'
        file = 'src\core\backup_names.cpp'
        find = 'if (name == just_written || name == always_kept) continue;'
        replace = 'if ((name == just_written && just_written.empty()) || name == always_kept) continue;'
        filter = 'the_backup_just_written_is_never_pruned_even_when_the_clock_went_back'
    },
    @{
        suite = 'core'
        name = 'the newest backup before following is pruned like the rest'
        file = 'src\core\backup_names.cpp'
        find = 'if (name == just_written || name == always_kept) continue;'
        replace = 'if (name == just_written) continue;'
        filter = 'the_newest_backup_before_following_is_never_pruned_and_the_other_thirty_rotate'
    },
    @{
        suite = 'core'
        name = 'a mirror with changes of its own is deleted without a copy'
        file = 'src\core\follower_engine.cpp'
        find = 'if (current && !current->local.empty() && !contains(m_kept_before_deleting, id)) {'
        replace = 'if (m_host.count() > 1000000000 && current && !current->local.empty() && !contains(m_kept_before_deleting, id)) {'
        filter = 'follower_keeps_changes_of_its_own_as_a_copy_when_the_leader_deletes_the_mirror'
    },
    @{
        suite = 'core'
        name = 'content saved long ago is trusted to be in a backup'
        file = 'src\core\follower_engine.cpp'
        find = 'return item.first + kTrustedBackups > m_backups_written && item.second == content;'
        replace = 'return item.second == content;'
        filter = 'follower_saves_content_again_once_its_earlier_backup_may_have_been_pruned'
    },
    @{
        suite = 'core'
        name = 'a half-done change hides a later edit'
        file = 'src\core\follower_engine.cpp'
        find = '			tag.split_hash = content_hash(m_platform, m_host.entries(found->index));
'
        replace = ''
        filter = 'follower_splits_off_an_edit_made_while_a_change_is_half_done'
    },
    @{
        suite = 'core'
        name = 'a new mirror keeps the name it asked for, not the one stored'
        file = 'src\core\follower_engine.cpp'
        find = 'tag.applied_name = m_host.describe(*created).name;'
        replace = 'tag.applied_name = entry.name;'
        filter = 'follower_takes_the_name_foobar_stored_and_never_piles_up_copies'
    },
    @{
        suite = 'core'
        name = 'a renamed mirror keeps the name it asked for, not the one stored'
        file = 'src\core\follower_engine.cpp'
        find = 'if (stored == tag.applied_name) return;'
        replace = 'if (m_host.count() < 1000000000) return;'
        filter = 'follower_takes_the_name_foobar_stored_and_never_piles_up_copies'
    },
    @{
        suite = 'core'
        name = 'a locked mirror is changed like any other'
        file = 'src\core\follower_engine.cpp'
        find = 'if (!found.info.locked) return false;'
        replace = 'if (m_host.count() < 1000000000) return false;'
        filter = 'follower_leaves_a_locked_mirror_alone_until_it_is_unlocked'
    },
    @{
        suite = 'core'
        name = 'a mirror that keeps being changed is split off for ever'
        file = 'src\core\follower_engine.cpp'
        find = 'if (times.size() < kSplitsBeforeLeftAlone) return;'
        replace = 'if (m_host.count() < 1000000000) return;'
        filter = 'follower_leaves_a_mirror_alone_after_three_copies_within_ten_minutes'
    },
    @{
        suite = 'core'
        name = 'a split that is retried makes a new copy each time'
        file = 'src\core\follower_engine.cpp'
        find = 'if (copied == m_copied.end() || copied->second != hash) {'
        replace = 'if (m_host.count() < 1000000000 || copied == m_copied.end() || copied->second != hash) {'
        filter = 'follower_never_loses_an_edit_when_marking_a_split_is_refused'
    },
    @{
        suite = 'net'
        name = 'one address can open any number of connections'
        file = 'src\net\server.cpp'
        find = 'return from_there >= m_config.connections_per_address;'
        replace = 'return from_there > 1000000;'
        filter = 'net_main_takes_at_most_four_connections_from_one_address'
    },
    @{
        suite = 'net'
        name = 'a wrong key does not slow down the next try'
        file = 'src\net\server.cpp'
        find = 'if (closed->reason == CloseReason::refused_key && m_config.pause_after_wrong_key) pause(peer.ip);'
        replace = 'if (closed->reason == CloseReason::refused_key && m_config.pause_after_wrong_key && peer.ip == 1) pause(peer.ip);'
        filter = 'net_main_turns_an_address_away_for_a_while_after_a_wrong_key'
    },
    @{
        suite = 'core'
        name = 'a mirror tag loses the hash of what the follower shows'
        file = 'src\core\mirror.cpp'
        find = "`tif (tag.shown_hash) more |= kTagHasShown;`n"
        replace = ''
        filter = 'tags_carry_local_changes_and_plain_mirrors_keep_the_old_format'
    },
    @{
        suite = 'core'
        name = 'backup file names may be Windows device names'
        file = 'src\core\backup_names.cpp'
        find = "`tif (reserved(clean)) clean = `"_`" + clean;`n"
        replace = ''
        filter = 'backup_file_names_avoid_device_names'
    },
    @{
        suite = 'core'
        name = 'a long backup file name is cut inside a character'
        file = 'src\core\backup_names.cpp'
        find = "`t`twhile (cut > 0 && (static_cast<unsigned char>(clean[cut]) & 0xC0) == 0x80) --cut;`n"
        replace = ''
        filter = 'backup_file_names_cut_long_names_on_a_character_boundary'
    },
    @{
        suite = 'core'
        name = 'backup file names that differ only in case overwrite each other'
        file = 'src\core\backup_names.cpp'
        find = 'm_taken.push_back(m_platform.fold_case(candidate));'
        replace = 'm_taken.push_back(candidate);'
        filter = 'backup_file_names_never_repeat_ignoring_case'
    },
    @{
        suite = 'core'
        name = 'a playlist the leader cannot send is left out of its list'
        file = 'src\core\main_engine.cpp'
        find = 'if (listed.held || !cached->second.sendable) next->entries.push_back(ManifestEntry{listed.id, ContentHash(), 0, Id(), listed.name, kEntryHeld});'
        replace = 'if (listed.held || !cached->second.sendable) continue;'
        filter = 'follower_a_playlist_the_main_cannot_send_keeps_its_mirror_as_it_is'
    },
    @{
        suite = 'core'
        name = 'an empty same-named playlist waits as a clash'
        file = 'src\core\follower_engine.cpp'
        find = 'if (hash == entry.hash || local.empty()) {'
        replace = 'if (hash == entry.hash) {'
        filter = 'follower_an_empty_playlist_of_the_same_name_becomes_the_mirror'
    },
    @{
        suite = 'core'
        name = 'a refused id write is not retried until the next change'
        file = 'src\core\main_engine.cpp'
        find = "`t`t`t`tm_retry_wanted = true;`n"
        replace = ''
        filter = 'main_engine_a_playlist_that_cannot_take_an_id_is_left_out_until_it_can'
    },
    @{
        suite = 'core'
        name = 'a leader waits forever for a follower that stopped reading'
        file = 'src\core\session.cpp'
        find = 'm_state == State::serving && !m_output.empty() && elapsed(now_ms, m_drain_mark) >= m_timings.stall_ms'
        replace = 'm_state == State::serving && m_output.empty() && elapsed(now_ms, m_drain_mark) >= m_timings.stall_ms'
        filter = 'session_main_gives_up_on_a_follower_that_stops_reading'
    },
    @{
        suite = 'core'
        name = 'a leader that filled up still welcomes at the greeting'
        file = 'src\core\session.h'
        find = 'void set_room(bool has_room) { m_room = has_room; }'
        replace = 'void set_room(bool) {}'
        filter = 'session_a_main_that_filled_up_after_the_connection_opened_refuses_at_the_greeting'
    },
    @{
        suite = 'core'
        name = 'mirrors are not kept when the leader gives its playlists new ids'
        file = 'src\core\follower_engine.cpp'
        find = 'if (const auto orphan = find_orphan(entry)) {'
        replace = 'if (const auto orphan = find_candidate(std::string(), 1000000)) {'
        filter = 'follower_a_main_that_lost_its_ids_keeps_every_mirror'
    },
    @{
        suite = 'core'
        name = 'the follower goes on while a backup is still being saved'
        file = 'src\core\follower_engine.cpp'
        find = "`tif (m_backup && !backup_finished()) return false;`n"
        replace = "`tif (m_backup) backup_finished();`n"
        filter = 'follower_that_starts_following_saves_every_playlist_before_changing_anything'
    },
    @{
        suite = 'core'
        name = 'the follower asks to be stepped while a backup is being saved'
        file = 'src\core\follower_engine.cpp'
        find = "`tif (m_backup) return m_host.backup_progress(m_backup->ticket) != BackupProgress::writing;`n"
        replace = ''
        filter = 'follower_that_starts_following_saves_every_playlist_before_changing_anything'
    },
    @{
        suite = 'core'
        name = 'a follower whose first backup failed asks to be stepped'
        file = 'src\core\follower_engine.cpp'
        find = "`tif (m_first_backup == FirstBackup::failed) return false;`n"
        replace = ''
        filter = 'follower_whose_first_backup_cannot_be_saved_changes_nothing_and_tries_again'
    },
    @{
        suite = 'core'
        name = 'a follower whose first backup failed syncs anyway'
        file = 'src\core\follower_engine.cpp'
        find = "`t} else if (m_first_backup == FirstBackup::failed) {`n`t} else if (m_arrived) {"
        replace = "`t} else if (m_arrived) {"
        filter = 'follower_whose_first_backup_cannot_be_saved_changes_nothing_and_tries_again'
    },
    @{
        suite = 'core'
        name = 'mirrors are deleted without a backup'
        file = 'src\core\follower_engine.cpp'
        find = 'if (!contains(m_saved_deletions, m_delete_queue.front())) {'
        replace = 'if (m_host.count() > 1000000000) {'
        filter = 'follower_saves_mirrors_before_deleting_them'
    },
    @{
        suite = 'core'
        name = 'mirrors whose backup failed are asked about again'
        file = 'src\core\follower_engine.cpp'
        find = "`t`telse add_once(m_approved_deletions, id);`n"
        replace = ''
        filter = 'follower_keeps_mirrors_whose_backup_failed_and_deletes_them_later_without_asking_again'
    },
    @{
        suite = 'core'
        name = 'own playlists are taken over without a backup'
        file = 'src\core\follower_engine.cpp'
        find = 'if (!m_takeovers.front().saved) {'
        replace = 'if (m_host.count() > 1000000000) {'
        filter = 'follower_saves_its_own_playlists_before_taking_them_over'
    },
    @{
        suite = 'core'
        name = 'a playlist changed while its backup was saved is taken over anyway'
        file = 'src\core\follower_engine.cpp'
        find = 'const auto index = find_by_content(item.name, item.local_hash, {});'
        replace = 'const auto loose = find_candidate(item.name, 0); const auto index = loose ? std::optional<std::size_t>(loose->index) : std::nullopt;'
        filter = 'follower_does_not_take_over_a_playlist_changed_while_its_backup_was_saved'
    },
    @{
        suite = 'core'
        name = 'replace mine takes the playlist over without a backup'
        file = 'src\core\follower_engine.cpp'
        find = "`tif (!takeover_pending(id)) {`n`t`tTakeover item;"
        replace = "`tif (!takeover_pending(id)) {`n`t`tif (m_host.count() < 1000000000) { MirrorTag tag; tag.main_id = m_settings.main_id; tag.playlist_id = id; tag.applied_hash = clash.local_hash; tag.applied_name = clash.name; m_host.set_tag(*candidate, &tag); want_fetch(id); return true; }`n`t`tTakeover item;"
        filter = 'follower_replace_mine_saves_the_playlist_before_replacing_it'
    },
    @{
        suite = 'core'
        name = 'a mirror is saved again at every retry while foobar2000 refuses to delete it'
        file = 'src\core\follower_engine.cpp'
        find = 'if (already_saved(SavedContent{id, std::string(), hash})) {'
        replace = 'if (m_host.count() > 1000000000) {'
        filter = 'follower_saves_a_mirror_only_once_while_foobar_refuses_to_delete_it'
    },
    @{
        suite = 'core'
        name = 'a playlist is saved again at every retry while foobar2000 refuses to mark it'
        file = 'src\core\follower_engine.cpp'
        find = 'if (already_saved(SavedContent{Id(), item.name, item.local_hash})) {'
        replace = 'if (m_host.count() > 1000000000) {'
        filter = 'follower_saves_its_playlist_only_once_while_foobar_refuses_to_mark_it'
    },
    @{
        suite = 'core'
        name = 'a mirror deleted here comes back when the leader gives it a new id'
        file = 'src\core\follower_engine.cpp'
        find = 'if (item.name != entry.name || listed(item.id)) continue;'
        replace = 'if (item.name != entry.name || !listed(item.id)) continue;'
        filter = 'follower_a_mirror_deleted_here_stays_gone_when_the_main_loses_its_ids'
    }
)

$results = @()
foreach ($mutation in $cases) {
    if ($Only -and $mutation.suite -ne $Only) { continue }
    if ($Case -and @($Case -split '\+' | Where-Object { $_ -and $mutation.filter -like "*$_*" }).Count -eq 0) { continue }
    $suite = $suites[$mutation.suite]
    $log = Join-Path $root "build\logs\$($suite.program)-$Platform.txt"
    $path = Join-Path $root $mutation.file
    $original = [IO.File]::ReadAllText($path)
    $first = $original.IndexOf($mutation.find)
    if ($first -lt 0 -or $original.IndexOf($mutation.find, $first + 1) -ge 0) {
        $line = "NOT RUN        $($mutation.name): the text to change is not there exactly once in $($mutation.file)"
        Write-Host $line
        $results += $line
        continue
    }
    $outcome = 'NOT RUN      '
    try {
        [IO.File]::WriteAllText($path, $original.Remove($first, $mutation.find.Length).Insert($first, $mutation.replace))
        if (Test-Path $log) { Remove-Item $log -Force }
        $output = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $build -Platforms $Platform -Only $suite.only -TestFilter $mutation.filter)
        $code = $LASTEXITCODE
        if (-not (Test-Path $log)) {
            $outcome = 'DID NOT BUILD'
            $output | Select-Object -Last 15 | ForEach-Object { Write-Host "    $_" }
        } elseif ($code -ne 0) {
            $outcome = 'CAUGHT       '
            Get-Content $log | Where-Object { $_ -match 'FAILED|FAIL ' } | Select-Object -First 3 | ForEach-Object { Write-Host "    $_" }
        } else {
            $outcome = 'MISSED       '
        }
    } finally {
        [IO.File]::WriteAllText($path, $original)
    }
    $line = "$outcome  $($mutation.name)  [$($mutation.filter)]"
    Write-Host $line
    $results += $line
}

Write-Host '==== mutation results'
$results | ForEach-Object { Write-Host $_ }
$summary = Join-Path $root 'results\mutations\mutations.txt'
New-Item -ItemType Directory -Force (Split-Path -Parent $summary) | Out-Null
[IO.File]::WriteAllLines($summary, [string[]]$results)
$missed = @($results | Where-Object { $_ -notmatch '^CAUGHT' }).Count
$restore = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $build -Platforms $Platform -Only 'unison_core+unison_net+core_tests+net_tests' -SkipTests)
if ($LASTEXITCODE -ne 0) { Write-Host 'the unchanged sources did not build again'; $restore | Select-Object -Last 10 | Out-Host; exit 2 }
if ($missed -gt 0) { exit 1 }
exit 0
