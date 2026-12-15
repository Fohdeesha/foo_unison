#requires -Version 5.1
param(
    [string]$Platform = 'x64',
    [string]$Only = '',
    [string]$Case = '',
    [int]$CaseTimeoutSeconds = 900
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

function Get-TestSummary($lines) {
    $last = @($lines | Where-Object { "$_" -match '^[\s\uFEFF]*\d+ tests, \d+ failed\s*$' } | Select-Object -Last 1)
    if ($last.Count -eq 0) { return $null }
    if ("$($last[0])" -match '^[\s\uFEFF]*(\d+) tests, (\d+) failed\s*$') { return @{ ran = [int]$Matches[1]; failed = [int]$Matches[2] } }
    return $null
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
        name = 'a command given while the thread is stopped is kept until the next start'
        file = 'src\net\reactor.cpp'
        find = "$tab${tab}if (!m_accepting) return;"
        replace = ''
        filter = 'reactor_drops_a_command_given_while_it_is_stopped'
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
        find = 'if (!peer.session->accepted()) peer.session->set_room(followers_heard_lately() < m_config.most_followers);'
        replace = ''
        filter = 'net_connections_opened_before_the_main_filled_up_are_refused_at_the_greeting'
    },
    @{
        suite = 'net'
        name = 'discovery answers without a rate limit'
        file = 'src\net\server.cpp'
        find = 'if (++m_answers > kAnswersPerSecond) continue;'
        replace = ''
        filter = 'net_discovery_answers_at_most_fifty_a_second_from_many_askers'
    },
    @{
        suite = 'net'
        name = 'a destroyed server still reports events'
        file = 'src\net\server.cpp'
        find = "$tab$tab${tab}if (alive->load()) task();"
        replace = "$tab$tab${tab}task();"
        filter = 'net_a_destroyed_main_drops_the_events_still_on_their_way_to_the_main_thread'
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
        name = 'a mirror moved back into the leader''s order still counts as edited'
        file = 'src\core\follower_engine.cpp'
        find = "`tif (hash == kept.applied_hash) kept.local.own_order = false;`n"
        replace = ''
        filter = 'follower_shows_a_mirror_moved_back_into_the_leaders_order_as_synced'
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
        find = 'if (pick != SIZE_MAX) skip[pick] = 1;'
        replace = 'if (pick != SIZE_MAX && leader_keys.empty()) skip[pick] = 1;'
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
        find = 'merged_keys.insert(merged_keys.end(), merged, key);'
        replace = 'merged_keys.insert(merged_keys.end(), merged * 0, key);'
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
        name = 'revert to leader reverts every mirror with changes, not only the chosen ones'
        file = 'src\core\follower_engine.cpp'
        find = 'if (!revertible(info) || !contains(ids, info.tag->playlist_id)) continue;'
        replace = 'if (!revertible(info) || ids.empty()) continue;'
        filter = 'follower_reverts_only_the_chosen_mirror_to_the_leader_after_a_backup'
    },
    @{
        suite = 'core'
        name = 'revert to leader counts the playlists it was given, not the ones it reverts'
        file = 'src\core\follower_engine.cpp'
        find = 'return queued.size();'
        replace = 'return ids.size();'
        filter = 'follower_reverts_the_chosen_mirrors_with_changes_and_leaves_the_rest'
    },
    @{
        suite = 'core'
        name = 'revert to leader is offered for a mirror without changes of its own'
        file = 'src\core\follower_engine.cpp'
        find = 'return mine(playlist) && !playlist.tag->local.empty() && !ignored(playlist.name);'
        replace = 'return mine(playlist) && !ignored(playlist.name);'
        filter = 'follower_offers_a_revert_only_for_its_mirrors_with_changes_of_its_own'
    },
    @{
        suite = 'core'
        name = 'revert to leader is offered for a mirror on the never-sync list'
        file = 'src\core\follower_engine.cpp'
        find = 'return mine(playlist) && !playlist.tag->local.empty() && !ignored(playlist.name);'
        replace = 'return mine(playlist) && !playlist.tag->local.empty();'
        filter = 'follower_offers_a_revert_only_for_its_mirrors_with_changes_of_its_own'
    },
    @{
        suite = 'core'
        name = 'revert to leader is offered for a mirror of another leader'
        file = 'src\core\follower_engine.cpp'
        find = 'return mine(playlist) && !playlist.tag->local.empty() && !ignored(playlist.name);'
        replace = 'return playlist.tag && !playlist.tag->local.empty() && !ignored(playlist.name);'
        filter = 'follower_offers_a_revert_only_for_its_mirrors_with_changes_of_its_own'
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
        suite = 'net'
        name = 'a lookup that was replaced or dropped stays watched'
        file = 'src\net\resolver.cpp'
        find = "$tab${tab}m_reactor.unwatch_handle(m_pending->event);`n$tab${tab}api().cancel(&m_pending->cancel);"
        replace = "$tab${tab}api().cancel(&m_pending->cancel);"
        filter = 'net_resolver_drops_a_lookup_when_destroyed_or_replaced'
    },
    @{
        suite = 'net'
        name = 'one asker can use up every discovery answer'
        file = 'src\net\server.cpp'
        find = 'if (++source->second > kAnswersPerSource) continue;'
        replace = '++source->second;'
        filter = 'net_discovery_answers_another_asker_while_one_floods'
    },
    @{
        suite = 'core'
        name = 'a mirror deleted while not following comes back'
        file = 'src\core\follower_engine.cpp'
        find = '		gone.push_back(item);'
        replace = ''
        filter = 'follower_a_mirror_deleted_while_not_following_stays_gone'
    },
    @{
        suite = 'core'
        name = 'the first backup before following is pruned like the others'
        file = 'src\core\backup_names.cpp'
        find = 'const bool keep_first = kind == backup_reason_words(BackupReason::started_following);'
        replace = 'const bool keep_first = false;'
        filter = 'the_first_backup_before_following_is_never_pruned'
    },
    @{
        suite = 'core'
        name = 'superscript device names are not avoided'
        file = 'src\core\backup_names.cpp'
        find = 'return number == "\xC2\xB9" || number == "\xC2\xB2" || number == "\xC2\xB3";'
        replace = 'return false;'
        filter = 'backup_file_names_avoid_device_names'
    },
    @{
        suite = 'core'
        name = 'a playlist that cannot be applied keeps blocking the others'
        file = 'src\core\follower_engine.cpp'
        find = 'const bool prepared = m_arrived->prepared;'
        replace = 'const bool prepared = m_arrived->prepared; if (prepared || !prepared) return;'
        filter = 'follower_a_playlist_that_cannot_be_applied_does_not_stop_the_others'
    },
    @{
        suite = 'core'
        name = 'a name not wanted from one leader hides the playlist of another'
        file = 'src\core\follower_engine.cpp'
        find = 'if (!item.main_id.is_zero() && item.main_id != m_settings.main_id) continue;'
        replace = ''
        filter = 'follower_a_name_not_wanted_from_one_leader_does_not_hide_a_playlist_of_another'
    },
    @{
        suite = 'core'
        name = 'the backup just written can be pruned'
        file = 'src\core\backup_names.cpp'
        find = 'if (names[i] != just_written) prune.candidates.push_back(names[i]);'
        replace = 'if (!just_written.empty() || names[i] != just_written) prune.candidates.push_back(names[i]);'
        filter = 'the_backup_just_written_is_never_pruned_even_when_the_clock_went_back'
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
        find = 'if (!found.info.locked) {'
        replace = 'if (m_host.count() < 1000000000) {'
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
        find = 'if (refused && m_config.pause_after_wrong_key) pause(peer.ip);'
        replace = 'if (refused && m_config.pause_after_wrong_key && peer.ip == 1) pause(peer.ip);'
        filter = 'net_main_turns_an_address_away_for_a_while_after_a_wrong_key'
    },
    @{
        suite = 'net'
        name = 'the pause after a wrong key never grows'
        file = 'src\net\server.cpp'
        find = 'entry.length = entry.length == 0 ? m_config.first_key_pause_ms : (std::min)(entry.length * 2, m_config.longest_key_pause_ms);'
        replace = 'entry.length = (std::min)(entry.length == 0 ? m_config.first_key_pause_ms : entry.length, m_config.longest_key_pause_ms);'
        filter = 'net_main_doubles_the_wrong_key_pause_of_one_address_and_forgets_it_after_a_good_connection'
    },
    @{
        suite = 'net'
        name = 'the pause after a wrong key grows without a cap'
        file = 'src\net\server.cpp'
        find = 'entry.length = entry.length == 0 ? m_config.first_key_pause_ms : (std::min)(entry.length * 2, m_config.longest_key_pause_ms);'
        replace = 'entry.length = entry.length == 0 ? m_config.first_key_pause_ms : entry.length * 2;'
        filter = 'net_main_caps_the_wrong_key_pause_and_keeps_a_bounded_table_of_paused_addresses'
    },
    @{
        suite = 'net'
        name = 'the table of paused addresses grows without a limit'
        file = 'src\net\server.cpp'
        find = 'if (m_pauses.size() >= m_config.most_paused_addresses && m_pauses.find(ip) == m_pauses.end()) return;'
        replace = ''
        filter = 'net_main_caps_the_wrong_key_pause_and_keeps_a_bounded_table_of_paused_addresses'
    },
    @{
        suite = 'net'
        name = 'a full table of paused addresses never makes room for a new one'
        file = 'src\net\server.cpp'
        find = 'for (auto it = m_pauses.begin(); it != m_pauses.end();) it = now >= it->second.until ? m_pauses.erase(it) : std::next(it);'
        replace = ''
        filter = 'net_main_caps_the_wrong_key_pause_and_keeps_a_bounded_table_of_paused_addresses'
    },
    @{
        suite = 'net'
        name = 'a good connection does not end the doubling of the wrong key pause'
        file = 'src\net\server.cpp'
        find = 'm_pauses.erase(peer.ip);'
        replace = ''
        filter = 'net_main_doubles_the_wrong_key_pause_of_one_address_and_forgets_it_after_a_good_connection'
    },
    @{
        suite = 'net'
        name = 'a wrong key from one address turns every address away'
        file = 'src\net\server.cpp'
        find = 'const auto paused = m_pauses.find(ip);'
        replace = 'const auto paused = std::find_if(m_pauses.begin(), m_pauses.end(), [](const auto& item) { return now_ms() < item.second.until; });'
        filter = 'net_main_doubles_the_wrong_key_pause_of_one_address_and_forgets_it_after_a_good_connection'
    },
    @{
        suite = 'net'
        name = 'one address can open any number of connections with the shipped settings'
        file = 'src\net\server.cpp'
        find = 'return from_there >= m_config.connections_per_address;'
        replace = 'return from_there > 1000000;'
        filter = 'net_main_with_the_shipped_limits_takes_four_from_one_address_and_pauses_it_after_a_wrong_key'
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
        replace = 'if (const auto orphan = find_mirror(Id())) {'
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
        replace = 'const auto index = [&]() -> std::optional<std::size_t> { const std::size_t count = m_host.count(); for (std::size_t i = 0; i < count; ++i) { const LocalPlaylist info = m_host.describe(i); if (info.name == item.name && !mine(info)) return i; } return std::nullopt; }();'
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
    },
    @{
        suite = 'core'
        name = 'a mirror with changes of its own is deleted without a copy, seen by the random test'
        file = 'src\core\follower_engine.cpp'
        find = 'if (current && !current->local.empty() && !contains(m_kept_before_deleting, id)) {'
        replace = 'if (m_host.count() > 1000000000) {'
        filter = 'audit_random_kept_changes_restarts_and_refusals_never_lose_a_track_the_user_added'
    },
    @{
        suite = 'core'
        name = 'tracks added here are dropped when the leader content is merged'
        file = 'src\core\local_changes.cpp'
        find = 'placed.push_back(Placed{position, touched.at(item.key).first});'
        replace = '(void)position; (void)touched;'
        filter = 'audit_random_kept_changes_restarts_and_refusals_never_lose_a_track_the_user_added'
    },
    @{
        suite = 'core'
        name = 'an edit of a mirror is never noticed'
        file = 'src\core\follower_engine.cpp'
        find = 'bool edited = hash != expected;'
        replace = 'bool edited = hash != expected && m_host.count() > 1000000000;'
        filter = 'audit_random_kept_changes_restarts_and_refusals_never_lose_a_track_the_user_added'
    },
    @{
        suite = 'core'
        name = 'five mirrors deleted on the leader are deleted without asking'
        file = 'src\core\mirror.cpp'
        find = 'return missing >= kDeletionCountThreshold || missing * 4 > mirrors;'
        replace = 'return missing > kDeletionCountThreshold || missing * 4 > mirrors;'
        filter = 'follower_few_deletions_happen_and_many_wait_for_an_answer'
    },
    @{
        suite = 'core'
        name = 'four mirrors deleted on the leader wait for a question'
        file = 'src\core\mirror.cpp'
        find = 'constexpr std::size_t kDeletionCountThreshold = 5;'
        replace = 'constexpr std::size_t kDeletionCountThreshold = 4;'
        filter = 'follower_few_deletions_happen_and_many_wait_for_an_answer'
    },
    @{
        suite = 'core'
        name = 'exactly a quarter of the mirrors deleted waits for a question'
        file = 'src\core\mirror.cpp'
        find = 'return missing >= kDeletionCountThreshold || missing * 4 > mirrors;'
        replace = 'return missing >= kDeletionCountThreshold || missing * 4 >= mirrors;'
        filter = 'follower_more_than_a_quarter_waits_and_a_quarter_does_not'
    },
    @{
        suite = 'core'
        name = 'just over a quarter of the mirrors deleted is deleted without asking'
        file = 'src\core\mirror.cpp'
        find = 'return missing >= kDeletionCountThreshold || missing * 4 > mirrors;'
        replace = 'return missing >= kDeletionCountThreshold || missing * 4 > mirrors + 1;'
        filter = 'follower_more_than_a_quarter_waits_and_a_quarter_does_not'
    },
    @{
        suite = 'core'
        name = 'a waiting deletion question is dropped and the rest deleted once fewer deletions are left'
        file = 'src\core\follower_engine.cpp'
        find = 'if (!unanswered.empty() && (m_hold || deletions_need_a_question(unanswered.size(), mirrors))) {'
        replace = 'if (!unanswered.empty() && deletions_need_a_question(unanswered.size(), mirrors)) {'
        filter = 'follower_a_waiting_question_stays_until_answered_or_moot'
    },
    @{
        suite = 'core'
        name = 'the leader shares playlists named in the ignore list'
        file = 'src\core\main_engine.cpp'
        find = 'return !playlist.autoplaylist && !playlist.from_follower && !m_ignore.contains(m_platform, playlist.name);'
        replace = 'return !playlist.autoplaylist && !playlist.from_follower;'
        filter = 'main_engine_skips_ignored_names_and_autoplaylists_and_gives_them_no_id'
    },
    @{
        suite = 'core'
        name = 'a follower mirrors a leader playlist named in its own ignore list'
        file = 'src\core\follower_engine.cpp'
        find = 'if (ignored(entry.name) || (entry.flags & kEntryHeld)) return true;'
        replace = 'if (entry.flags & kEntryHeld) return true;'
        filter = 'follower_ignored_names_are_never_adopted_changed_or_deleted'
    },
    @{
        suite = 'core'
        name = 'a mirror renamed to an ignored name is split off when the leader changes it'
        file = 'src\core\follower_engine.cpp'
        find = "`t`tif (ignored(mirror->info.name)) return true;`n"
        replace = ''
        filter = 'follower_ignored_names_are_never_adopted_changed_or_deleted'
    },
    @{
        suite = 'core'
        name = 'a mirror renamed to an ignored name is split off as soon as the edit is noticed'
        file = 'src\core\follower_engine.cpp'
        find = "if (m_edited.empty()) m_edit_due = false;`n`tconst auto found = find_mirror(id);`n`tif (!found || ignored(found->info.name)) return;"
        replace = "if (m_edited.empty()) m_edit_due = false;`n`tconst auto found = find_mirror(id);`n`tif (!found) return;"
        filter = 'follower_ignored_names_are_never_adopted_changed_or_deleted'
    },
    @{
        suite = 'core'
        name = 'a mirror renamed to an ignored name is split off at the next connection'
        file = 'src\core\follower_engine.cpp'
        find = "m_unverified.pop_back();`n`tconst auto found = find_mirror(id);`n`tif (!found || ignored(found->info.name)) return;"
        replace = "m_unverified.pop_back();`n`tconst auto found = find_mirror(id);`n`tif (!found) return;"
        filter = 'follower_ignored_names_are_never_adopted_changed_or_deleted'
    },
    @{
        suite = 'core'
        name = 'a name in the ignore list with spaces around it matches nothing'
        file = 'src\core\mirror.cpp'
        find = 'const std::string_view clean = trimmed(name);'
        replace = 'const std::string_view clean = name;'
        filter = 'ignore_list_compares_without_regard_to_case'
    },
    @{
        suite = 'core'
        name = 'the ignore list matches only names written in the same case'
        file = 'src\core\mirror.cpp'
        find = 'if (!clean.empty()) m_folded.push_back(platform.fold_case(clean));'
        replace = 'if (!clean.empty()) m_folded.push_back(platform.fold_case(clean).size() == clean.size() ? std::string(clean) : platform.fold_case(clean));'
        filter = 'ignore_list_compares_without_regard_to_case'
    },
    @{
        suite = 'core'
        name = 'a playlist the leader cannot send is created empty on the follower'
        file = 'src\core\follower_engine.cpp'
        find = 'if (ignored(entry.name) || (entry.flags & kEntryHeld)) return true;'
        replace = 'if (ignored(entry.name)) return true;'
        filter = 'follower_a_playlist_the_main_cannot_send_is_not_created_here'
    },
    @{
        suite = 'core'
        name = 'the held mark of a playlist is lost on the way to the follower'
        file = 'src\core\messages.cpp'
        find = 'writer.u8(entry.flags);'
        replace = 'writer.u8(std::uint8_t{0});'
        filter = 'messages_round_trip'
    },
    @{
        suite = 'core'
        name = 'the follower drops the held mark of a playlist it reads'
        file = 'src\core\messages.cpp'
        find = 'if (entry.id.is_zero() || entry.entry_count > kMaxPlaylistEntries) return std::nullopt;'
        replace = "if (entry.id.is_zero() || entry.entry_count > kMaxPlaylistEntries) return std::nullopt;`n`t`tentry.flags = 0;"
        filter = 'messages_round_trip'
    },
    @{
        suite = 'core'
        name = 'the leader accepts a follower of a newer major version'
        file = 'src\core\session.cpp'
        find = 'if (hello.major != kProtocolMajor) {'
        replace = 'if (hello.major < kProtocolMajor) {'
        filter = 'session_another_major_version_is_refused_by_the_main'
    },
    @{
        suite = 'core'
        name = 'a follower talks to a leader of a newer major version'
        file = 'src\core\session.cpp'
        find = 'if (challenge.major != kProtocolMajor) {'
        replace = 'if (challenge.major < kProtocolMajor) {'
        filter = 'session_another_major_version_is_noticed_by_the_follower'
    },
    @{
        suite = 'core'
        name = 'the leader lets in a follower without the network key'
        file = 'src\core\session.cpp'
        find = 'if (!equal_in_constant_time(expected, hello.proof)) {'
        replace = 'if (!m_follower_id.is_zero() && !equal_in_constant_time(expected, hello.proof)) {'
        filter = 'session_main_with_a_key_refuses_a_follower_without_or_with_another'
    },
    @{
        suite = 'core'
        name = 'a follower with a network key trusts a leader whose proof is wrong'
        file = 'src\core\session.cpp'
        find = 'if (!equal_in_constant_time(expected, welcome.proof)) {'
        replace = 'if (m_main_id.is_zero() && !equal_in_constant_time(expected, welcome.proof)) {'
        filter = 'session_follower_with_a_key_refuses_a_main_whose_proof_is_wrong'
    },
    @{
        suite = 'core'
        name = 'the leader''s proof is the same as the follower''s own'
        file = 'src\core\platform.cpp'
        find = 'return proof(platform, key, ''M'', follower_nonce, main_nonce, main_id, follower_id);'
        replace = 'return proof(platform, key, ''F'', main_nonce, follower_nonce, follower_id, main_id);'
        filter = 'key_proofs_depend_on_every_input_and_on_the_direction'
    },
    @{
        suite = 'core'
        name = 'proofs that differ only in their last byte are taken as equal'
        file = 'src\core\platform.cpp'
        find = 'for (std::size_t i = 0; i < a.size(); ++i) difference |= static_cast<std::uint8_t>(a[i] ^ b[i]);'
        replace = 'for (std::size_t i = 0; i + 1 < a.size(); ++i) difference |= static_cast<std::uint8_t>(a[i] ^ b[i]);'
        filter = 'constant_time_compare'
    },
    @{
        suite = 'core'
        name = 'a message larger than a frame may hold is sent'
        file = 'src\core\messages.cpp'
        find = 'if (!encoder.valid || payload > kMaxFramePayload) {'
        replace = 'if (!encoder.valid) {'
        filter = 'messages_limits_on_encode'
    },
    @{
        suite = 'core'
        name = 'a playlist list longer than the entry limit is sent'
        file = 'src\core\messages.cpp'
        find = 'if (message.entries.size() > kMaxManifestEntries) {'
        replace = 'if (message.entries.size() > kMaxManifestEntries + 1) {'
        filter = 'messages_limits_on_encode'
    },
    @{
        suite = 'core'
        name = 'a playlist part of exactly the largest size is not sent'
        file = 'src\core\messages.cpp'
        find = 'if (message.data.size() > kMaxPartBytes) {'
        replace = 'if (message.data.size() >= kMaxPartBytes) {'
        filter = 'messages_limits_on_encode'
    },
    @{
        suite = 'core'
        name = 'a playlist part one byte over its limit is sent'
        file = 'src\core\messages.cpp'
        find = 'if (message.data.size() > kMaxPartBytes) {'
        replace = 'if (message.data.size() > kMaxPartBytes + 1) {'
        filter = 'messages_limits_on_encode'
    },
    @{
        suite = 'core'
        name = 'a frame of exactly the largest allowed size is refused'
        file = 'src\core\messages.cpp'
        find = 'if (size > kMaxFramePayload) {'
        replace = 'if (size >= kMaxFramePayload) {'
        filter = 'frame_reader_refuses_an_oversized_frame_and_stays_refusing'
    },
    @{
        suite = 'core'
        name = 'a frame one byte over the limit is read'
        file = 'src\core\messages.cpp'
        find = 'if (size > kMaxFramePayload) {'
        replace = 'if (size > kMaxFramePayload + 1) {'
        filter = 'frame_reader_refuses_an_oversized_frame_and_stays_refusing'
    },
    @{
        suite = 'core'
        name = 'a playlist part one byte over its limit is read'
        file = 'src\core\messages.cpp'
        find = 'if (last > 1 || message.total_entries > kMaxPlaylistEntries || reader.remaining() > kMaxPartBytes) return std::nullopt;'
        replace = 'if (last > 1 || message.total_entries > kMaxPlaylistEntries || reader.remaining() > kMaxPartBytes + 1) return std::nullopt;'
        filter = 'messages_limits_on_decode'
    },
    @{
        suite = 'core'
        name = 'a playlist name one byte over its limit is read'
        file = 'src\core\messages.cpp'
        find = 'if (!reader.u16(size) || size > kMaxNameBytes) return false;'
        replace = 'if (!reader.u16(size) || size > kMaxNameBytes + 1) return false;'
        filter = 'messages_manifest_is_checked'
    },
    @{
        suite = 'core'
        name = 'a silent follower is dropped later than ninety seconds'
        file = 'src\core\session.cpp'
        find = '} else if (m_state == State::serving && elapsed(now_ms, m_last_received) >= m_timings.silence_ms) {'
        replace = '} else if (m_state == State::serving && elapsed(now_ms, m_last_received) > m_timings.silence_ms) {'
        filter = 'session_a_dead_follower_is_noticed_after_ninety_seconds'
    },
    @{
        suite = 'core'
        name = 'a silent leader is dropped later than ninety seconds'
        file = 'src\core\session.cpp'
        find = 'if (elapsed(now_ms, m_last_received) >= m_timings.silence_ms) {'
        replace = 'if (elapsed(now_ms, m_last_received) > m_timings.silence_ms) {'
        filter = 'session_a_dead_main_is_noticed_after_ninety_seconds'
    },
    @{
        suite = 'core'
        name = 'an idle follower pings less often than every thirty seconds'
        file = 'src\core\session.cpp'
        find = 'if (elapsed(now_ms, m_last_sent) >= m_timings.ping_after_ms) send(Ping{++m_ping_token});'
        replace = 'if (elapsed(now_ms, m_last_sent) > m_timings.ping_after_ms) send(Ping{++m_ping_token});'
        filter = 'session_idle_costs_one_ping_and_one_pong_per_thirty_seconds'
    },
    @{
        suite = 'core'
        name = 'the follower is not woken in time to send its ping'
        file = 'src\core\session.cpp'
        find = "`tdeadline = (std::min)(deadline, m_last_sent + m_timings.ping_after_ms);`n"
        replace = ''
        filter = 'session_deadlines_tell_the_host_when_to_wake'
    },
    @{
        suite = 'core'
        name = 'a connection that never greets is dropped later than ten seconds'
        file = 'src\core\session.cpp'
        find = 'if (m_state == State::awaiting_hello && elapsed(now_ms, m_started) >= m_timings.handshake_ms) {'
        replace = 'if (m_state == State::awaiting_hello && elapsed(now_ms, m_started) > m_timings.handshake_ms) {'
        filter = 'session_a_silent_client_is_dropped_after_ten_seconds'
    },
    @{
        suite = 'core'
        name = 'a leader that never finishes the greeting is dropped later than ten seconds'
        file = 'src\core\session.cpp'
        find = 'if (elapsed(now_ms, m_started) >= m_timings.handshake_ms) close(CloseReason::timeout, "the leader did not finish the greeting");'
        replace = 'if (elapsed(now_ms, m_started) > m_timings.handshake_ms) close(CloseReason::timeout, "the leader did not finish the greeting");'
        filter = 'session_a_silent_main_is_dropped_after_ten_seconds'
    },
    @{
        suite = 'core'
        name = 'a playlist transfer that stopped is given up later than a minute'
        file = 'src\core\session.cpp'
        find = 'if (m_request && elapsed(now_ms, m_request->last_progress) >= m_timings.stall_ms) {'
        replace = 'if (m_request && elapsed(now_ms, m_request->last_progress) > m_timings.stall_ms) {'
        filter = 'session_a_transfer_that_never_comes_is_given_up_after_a_minute'
    },
    @{
        suite = 'core'
        name = 'a clock that steps back closes the connection'
        file = 'src\core\session.cpp'
        find = 'return now > then ? now - then : 0;'
        replace = 'return now - then;'
        filter = 'session_a_clock_that_steps_back_closes_nothing'
    },
    @{
        suite = 'core'
        name = 'later changes push the autosave back'
        file = 'src\core\autosave_policy.cpp'
        find = "`tif (m_dirty) return;`n"
        replace = ''
        filter = 'autosave_later_changes_do_not_push_the_save_back'
    },
    @{
        suite = 'core'
        name = 'an autosave waits for the change delay even when the fallback is sooner'
        file = 'src\core\autosave_policy.cpp'
        find = 'if (!due || fallback < *due) due = fallback;'
        replace = 'if (!due) due = fallback;'
        filter = 'autosave_the_earlier_of_change_and_fallback_wins'
    },
    @{
        suite = 'core'
        name = 'the fallback autosave counts from the start, not from the last save'
        file = 'src\core\autosave_policy.cpp'
        find = "`t`tm_reference = now_ms;`n`t`treturn;"
        replace = "`t`treturn;"
        filter = 'autosave_fallback_saves_without_any_change'
    },
    @{
        suite = 'core'
        name = 'a fallback of zero minutes saves at once instead of never'
        file = 'src\core\autosave_policy.cpp'
        find = 'if (m_settings.fallback_minutes > 0) {'
        replace = 'if (m_settings.fallback_minutes > 0 || m_reference > 0) {'
        filter = 'autosave_fallback_zero_is_off'
    },
    @{
        suite = 'core'
        name = 'a failed autosave is tried again at once'
        file = 'src\core\autosave_policy.cpp'
        find = "`tif (m_retry) return m_retry_at;`n"
        replace = ''
        filter = 'autosave_a_failed_save_is_retried_after_thirty_seconds'
    },
    @{
        suite = 'core'
        name = 'autosave saves while it is switched off'
        file = 'src\core\autosave_policy.cpp'
        find = 'if (!m_started || !m_settings.enabled) return std::nullopt;'
        replace = 'if (!m_started) return std::nullopt;'
        filter = 'autosave_off_never_saves_and_needs_no_timer'
    },
    @{
        suite = 'core'
        name = 'an autosave comes a moment after its time'
        file = 'src\core\autosave_policy.cpp'
        find = 'return due && now_ms >= *due;'
        replace = 'return due && now_ms > *due;'
        filter = 'autosave_saves_the_set_minutes_after_the_first_change'
    },
    @{
        suite = 'core'
        name = 'an autosave delay of zero minutes is allowed'
        file = 'src\core\autosave_policy.cpp'
        find = 'settings.delay_minutes = std::clamp(settings.delay_minutes, kAutosaveMinDelayMinutes, kAutosaveMaxMinutes);'
        replace = 'settings.delay_minutes = std::min(settings.delay_minutes, kAutosaveMaxMinutes);'
        filter = 'autosave_settings_are_brought_into_range'
    },
    @{
        suite = 'core'
        name = 'a re-paired mirror takes the first of its name instead of the one with the same tracks'
        file = 'src\core\follower_engine.cpp'
        find = "`t`tif (info.tag->applied_hash == entry.hash && !info.tag->needs_content) return Found{index, std::move(info)};`n"
        replace = ''
        filter = 'follower_twins_keep_their_own_content_when_the_main_loses_its_ids'
    },
    @{
        suite = 'core'
        name = 'keep mine replaces the user''s playlist'
        file = 'src\core\follower_engine.cpp'
        find = 'if (choice == ClashChoice::keep_mine) {'
        replace = 'if (choice == ClashChoice::keep_mine && m_host.count() > 1000000000) {'
        filter = 'follower_clash_keep_mine_as_local'
    },
    @{
        suite = 'core'
        name = 'replace mine keeps the user''s playlist under another name'
        file = 'src\core\follower_engine.cpp'
        find = 'if (choice == ClashChoice::keep_mine) {'
        replace = 'if (choice == ClashChoice::keep_mine || m_host.count() < 1000000000) {'
        filter = 'follower_clash_replace_mine'
    },
    @{
        suite = 'core'
        name = 'do not mirror is forgotten at the next pass'
        file = 'src\core\follower_engine.cpp'
        find = 'm_not_wanted.push_back(NotWanted{id, clash.name, m_settings.main_id});'
        replace = ''
        filter = 'follower_clash_do_not_mirror_and_mirror_again'
    },
    @{
        suite = 'core'
        name = 'replace mine accepts a playlist that changed since the question'
        file = 'src\core\follower_engine.cpp'
        find = 'const auto candidate = find_by_content(clash.name, clash.local_hash, {});'
        replace = 'const auto candidate = [&]() -> std::optional<std::size_t> { const std::size_t count = m_host.count(); for (std::size_t i = 0; i < count; ++i) { const LocalPlaylist info = m_host.describe(i); if (info.name == clash.name && !mine(info)) return i; } return std::nullopt; }();'
        filter = 'follower_replace_mine_refuses_a_playlist_that_changed_since_the_question'
    },
    @{
        suite = 'core'
        name = 'a same-named playlist with other tracks is replaced without asking'
        file = 'src\core\follower_engine.cpp'
        find = 'if (hash == entry.hash || local.empty()) {'
        replace = 'if (hash == entry.hash || local.size() < 1000000000) {'
        filter = 'follower_a_clash_waits_for_a_decision_and_touches_nothing'
    },
    @{
        suite = 'core'
        name = 'an identical playlist of the same name waits as a clash'
        file = 'src\core\follower_engine.cpp'
        find = 'if (hash == entry.hash || local.empty()) {'
        replace = 'if (local.empty()) {'
        filter = 'follower_adopts_an_identical_playlist_of_the_same_name'
    },
    @{
        suite = 'core'
        name = 'content saved exactly ten backups ago is still trusted to be in a backup'
        file = 'src\core\follower_engine.cpp'
        find = 'return item.first + kTrustedBackups > m_backups_written && item.second == content;'
        replace = 'return item.first + kTrustedBackups >= m_backups_written && item.second == content;'
        filter = 'follower_saves_content_again_once_its_earlier_backup_may_have_been_pruned'
    },
    @{
        suite = 'core'
        name = 'a playlist taken over without a fetch gets no record of what it holds'
        file = 'src\core\follower_engine.cpp'
        find = "${tab}else m_shown[item.id] = entry_keys(m_host.entries(*index));"
        replace = ''
        filter = 'audit_a_playlist_taken_over_as_a_mirror_keeps_a_later_edit_without_a_copy'
    },
    @{
        suite = 'core'
        name = 'a track added back elsewhere is not a move'
        file = 'src\core\local_changes.cpp'
        find = "${tab}${tab}if (moved) edit.reordered = true;"
        replace = ''
        filter = 'audit_a_track_removed_and_put_back_elsewhere_keeps_its_new_place'
    },
    @{
        suite = 'core'
        name = 'a kept-out record ignores where it was removed'
        file = 'src\core\local_changes.cpp'
        find = 'if (i > from && !skip[i]) {'
        replace = 'if (!skip[i]) {'
        filter = 'audit_removing_the_later_of_two_equal_tracks_leaves_the_earlier_in_place'
    },
    @{
        suite = 'core'
        name = 'mirrors are not noted while the first backup is pending'
        file = 'src\core\follower_engine.cpp'
        find = 'if (content_hash(m_platform, entries) == tag.shown()) m_shown[id] = entry_keys(entries);'
        replace = 'if (content_hash(m_platform, entries) == tag.shown()) entries.clear();'
        filter = 'audit_an_edit_made_while_the_first_backup_is_written_is_kept'
    },
    @{
        suite = 'core'
        name = 'a waiting mirror is copied at every edit without the leader'
        file = 'src\core\follower_engine.cpp'
        find = 'if ((edited || renamed) && tag.needs_content && tag.split_hash && !m_connected) return SplitResult::deferred;'
        replace = ''
        filter = 'audit_a_waiting_mirror_edited_again_without_the_leader_is_copied_once_more_at_the_reconnect'
    },
    @{
        suite = 'core'
        name = 'a mirror marked for content without a split mark ignores edits'
        file = 'src\core\follower_engine.cpp'
        find = 'edited = shown != m_shown.end() && shown->second != entry_keys(entries);'
        replace = 'edited = shown == m_shown.end() && shown != m_shown.end();'
        filter = 'audit_an_edit_after_a_refused_final_mark_is_copied_not_overwritten'
    },
    @{
        suite = 'core'
        name = 'a takeover counts as saved under the hash the pass saw'
        file = 'src\core\follower_engine.cpp'
        find = 'if (std::find(backup.contents.begin(), backup.contents.end(), SavedContent{Id(), item.name, item.local_hash}) != backup.contents.end()) {'
        replace = 'if (!backup.contents.empty()) { remember_saved(SavedContent{Id(), item.name, item.local_hash});'
        filter = 'audit_a_takeover_counts_as_saved_only_with_the_content_the_backup_read'
    },
    @{
        suite = 'core'
        name = 'a mirror unlocked and locked again is not reported'
        file = 'src\core\follower_engine.cpp'
        find = "${tab}${tab}erase_value(m_locked_noted, id);"
        replace = ''
        filter = 'audit_a_mirror_locked_again_is_reported_again'
    },
    @{
        suite = 'core'
        name = 'a name stored otherwise is renamed at every pass'
        file = 'src\core\follower_engine.cpp'
        find = 'if (tag.applied_name != entry.name) m_asked_names[entry.id] = entry.name;'
        replace = ''
        filter = 'audit_a_name_foobar_stores_otherwise_is_not_renamed_at_every_pass'
    },
    @{
        suite = 'core'
        name = 'the lower of two playlists with one id keeps it on the leader'
        file = 'src\core\main_engine.cpp'
        find = 'else if (preference(*playlist.id, index) > preference(*playlist.id, owner->second)) owner->second = index;'
        replace = ''
        filter = 'audit_a_duplicate_put_before_the_original_on_the_leader_does_not_take_its_mirror'
    },
    @{
        suite = 'core'
        name = 'the lower of two mirrors with one tag keeps it'
        file = 'src\core\follower_engine.cpp'
        find = "${tab}${tab}if (info.name == info.tag->applied_name) return Found{index, std::move(info)};"
        replace = ''
        filter = 'audit_a_duplicated_mirror_moved_before_the_original_does_not_become_the_mirror'
    },
    @{
        suite = 'core'
        name = 'an approved deletion is forgotten when the connection drops'
        file = 'src\core\follower_engine.cpp'
        find = "${tab}clear_delete_queue();`n${tab}m_pending_deletions.clear();`n${tab}m_new_clashes.clear();"
        replace = "${tab}clear_delete_queue();`n${tab}m_pending_deletions.clear();`n${tab}m_approved_deletions.clear();`n${tab}m_new_clashes.clear();"
        filter = 'audit_approved_deletions_survive_a_dropped_connection'
    },
    @{
        suite = 'core'
        name = 'a leader rescans at once however often ids vanish'
        file = 'src\core\main_engine.cpp'
        find = 'if (++m_lost_ids < kLostIdsBeforeWaiting) {'
        replace = 'if (++m_lost_ids > 0) {'
        filter = 'audit_a_leader_whose_ids_keep_vanishing_waits_instead_of_spinning'
    },
    @{
        suite = 'core'
        name = 'control characters are shared as they are'
        file = 'src\core\model.cpp'
        find = "${tab}${tab}${tab}c = '_';"
        replace = ''
        filter = 'audit_control_characters_in_paths_travel_as_foobar_saves_them'
    },
    @{
        suite = 'core'
        name = 'all backups share one rotation'
        file = 'src\core\backup_names.cpp'
        find = 'for (const std::string& name : folders.finished) kinds[backup_folder_kind(name)].push_back(name);'
        replace = 'for (const std::string& name : folders.finished) kinds[std::string()].push_back(name);'
        filter = 'each_kind_of_backup_keeps_its_own_thirty'
    },
    @{
        suite = 'core'
        name = 'content applied after a deferred check'
        file = 'src\core\follower_engine.cpp'
        find = 'if (split == SplitResult::failed || split == SplitResult::deferred) {'
        replace = 'if (split == SplitResult::failed) {'
        filter = 'audit_content_that_arrived_before_the_connection_dropped_is_not_put_over_a_new_edit'
    },
    @{
        suite = 'core'
        name = 'stand-ins are made beyond the tracks added here'
        file = 'src\core\local_changes.cpp'
        find = 'const std::size_t unpaired = of(kept_in, key) > of(stand_ins, key) ? of(kept_in, key) - of(stand_ins, key) : 0;'
        replace = 'const std::size_t unpaired = of(kept_in, key) + 0 * of(stand_ins, key);'
        filter = 'a_track_the_leader_adds_twice_shows_both_copies_beside_one_added_here'
    },
    @{
        suite = 'core'
        name = 'an undo does not look past removed neighbours'
        file = 'src\core\local_changes.cpp'
        find = 'after = next->second;'
        replace = 'after = 0;'
        filter = 'undoing_two_removals_at_once_or_one_of_two_is_an_undo'
    },
    @{
        suite = 'core'
        name = 'a removal with no known position is never undone'
        file = 'src\core\local_changes.cpp'
        find = 'if (unknown != SIZE_MAX) return take(unknown);'
        replace = 'if (unknown != SIZE_MAX) return false;'
        filter = 'putting_back_a_track_removed_before_positions_were_kept_is_an_undo'
    },
    @{
        suite = 'core'
        name = 'an edit of the user cancels a stand-in'
        file = 'src\core\local_changes.cpp'
        find = 'if (records[i].merged) continue;'
        replace = ''
        filter = 'removing_and_putting_back_a_track_added_here_that_the_leader_also_has_keeps_it'
    },
    @{
        suite = 'core'
        name = 'an undo needs the adding option'
        file = 'src\core\local_changes.cpp'
        find = 'if (edit.added.size() > edit.cancels && !rules.keep_added) return false;'
        replace = 'if (edit.added.size() > 0 * edit.cancels && !rules.keep_added) return false;'
        filter = 'an_undo_needs_no_adding_option'
    },
    @{
        suite = 'core'
        name = 'the status counts a stand-in as no change'
        file = 'src\core\local_changes.cpp'
        find = 'const auto partner = added_by_key.find(item.key);'
        replace = 'const auto partner = added_by_key.end();'
        filter = 'status_counts_only_the_changes_a_person_made'
    },
    @{
        suite = 'core'
        name = 'the status marks only the playlist a decision is about'
        file = 'src\core\follower_engine.cpp'
        find = 'if (candidates <= clashes) return true;'
        replace = 'return true;'
        filter = 'status_marks_only_the_playlist_a_decision_is_about'
    },
    @{
        suite = 'core'
        name = 'the status shows a locked mirror as held'
        file = 'src\core\follower_engine.cpp'
        find = 'if (playlist.locked) return MirrorStatus::locked;'
        replace = ''
        filter = 'status_follows_a_mirror_through_its_states'
    },
    @{
        suite = 'core'
        name = 'the status shows mirrors offline'
        file = 'src\core\follower_engine.cpp'
        find = 'if (!m_connected) return MirrorStatus::offline;'
        replace = ''
        filter = 'status_follows_a_mirror_through_its_states'
    },
    @{
        suite = 'core'
        name = 'the status shows mirrors waiting to be deleted'
        file = 'src\core\follower_engine.cpp'
        find = 'return item.id == id; })) return MirrorStatus::deleted_on_leader;'
        replace = 'return item.id == id; })) {}'
        filter = 'status_shows_mirrors_waiting_to_be_deleted'
    },
    @{
        suite = 'core'
        name = 'the status shows a mirror left alone'
        file = 'src\core\follower_engine.cpp'
        find = 'return item.first == id; })) return MirrorStatus::left_alone;'
        replace = 'return item.first == id; })) {}'
        filter = 'status_shows_a_mirror_left_alone_after_repeated_copies'
    },
    @{
        suite = 'core'
        name = 'the status shows a mirror the leader cannot send'
        file = 'src\core\follower_engine.cpp'
        find = 'if (entry->flags & kEntryHeld) return MirrorStatus::leader_holds;'
        replace = ''
        filter = 'status_on_the_leader_says_what_is_shared_and_why_not'
    },
    @{
        suite = 'core'
        name = 'the leader status shows a playlist it cannot send'
        file = 'src\core\main_engine.cpp'
        find = 'if (cached != m_cache.end() && !cached->second.sendable) return ShareStatus::cannot_send;'
        replace = ''
        filter = 'status_on_the_leader_says_what_is_shared_and_why_not'
    },
    @{
        suite = 'core'
        name = 'the leader status shows the never-sync list'
        file = 'src\core\main_engine.cpp'
        find = 'if (m_ignore.contains(m_platform, playlist.name)) return ShareStatus::never_sync;'
        replace = ''
        filter = 'status_on_the_leader_says_what_is_shared_and_why_not'
    },
    @{
        suite = 'core'
        name = 'a received playlist may grow without bound when decoded'
        file = 'src\core\entry_codec.cpp'
        find = 'if (!expansion_allowed(m_path_bytes, m_encoded_bytes)) return false;'
        replace = ''
        filter = 'entry_codec_refuses_paths_that_grow_far_beyond_what_was_received'
    },
    @{
        suite = 'core'
        name = 'a playlist that grows without bound may be sent'
        file = 'src\core\entry_codec.cpp'
        find = 'if (!expansion_allowed(total, encoded)) return false;'
        replace = ''
        filter = 'entry_codec_refuses_paths_that_grow_far_beyond_what_was_received'
    },
    @{
        suite = 'core'
        name = 'a follower with a key greets a leader that needs none'
        file = 'src\core\session.cpp'
        find = 'if (!m_identity.key.empty() && !m_key_required) {'
        replace = 'if (!m_identity.key.empty() && !m_key_required && m_identity.key.empty()) {'
        filter = 'session_follower_with_a_key_refuses_a_main_without_it'
    },
    @{
        suite = 'core'
        name = 'a stand-in counts as no change without a track added here'
        file = 'src\core\local_changes.cpp'
        find = "$tab$tab} else {`n$tab$tab${tab}++counts.removed;`n$tab$tab}"
        replace = "$tab$tab}"
        filter = 'removing_a_track_added_here_that_also_came_from_the_leader_keeps_it_out'
    },
    @{
        suite = 'core'
        name = 'a takeover goes ahead after the leader dropped the playlist'
        file = 'src\core\follower_engine.cpp'
        find = 'if (!listed(item.id)) {'
        replace = 'if (!listed(item.id) && item.id.is_zero()) {'
        filter = 'follower_a_playlist_the_leader_deletes_during_its_takeover_backup_stays_mine'
    },
    @{
        suite = 'core'
        name = 'a pass step that throws is tried again for ever'
        file = 'src\core\follower_engine.cpp'
        find = "$tab$tab${tab}skip_failed_pass_step();`n"
        replace = ''
        filter = 'follower_a_playlist_that_cannot_be_created_does_not_stop_the_others'
    },
    @{
        suite = 'core'
        name = 'same-named playlists pair by position even when one holds the leader''s tracks'
        file = 'src\core\follower_engine.cpp'
        find = 'if (exact != hashes.end()) {'
        replace = 'if (exact != hashes.end() && entry.id.is_zero()) {'
        filter = 'follower_the_same_named_playlist_with_the_leaders_tracks_becomes_the_mirror'
    },
    @{
        suite = 'core'
        name = 'same-named playlists pair in order whatever they hold'
        file = 'src\core\follower_engine.cpp'
        find = 'if (free.size() > 1) {'
        replace = 'if (free.size() > 1 && entry.id.is_zero()) {'
        filter = 'follower_same_named_playlists_pair_by_content_before_position'
    },
    @{
        suite = 'core'
        name = 'a playlist without a partner takes the partner of another'
        file = 'src\core\follower_engine.cpp'
        find = 'if (spare != hashes.end()) chosen = free[static_cast<std::size_t>(spare - hashes.begin())];'
        replace = 'if (spare == hashes.end()) chosen = free.front();'
        filter = 'follower_a_same_named_playlist_without_a_partner_leaves_another_ones_partner'
    },
    @{
        suite = 'core'
        name = 'the status marks every same-named playlist after the one a decision is about'
        file = 'src\core\follower_engine.cpp'
        find = 'return named(clash) && clash.local_index == index;'
        replace = 'return named(clash) && clash.local_index <= index;'
        filter = 'status_marks_only_the_playlist_a_decision_is_about'
    },
    @{
        suite = 'net'
        name = 'a follower that comes back leaves its old session open'
        file = 'src\net\server.cpp'
        find = 'for (const std::uint32_t old : older) drop(old, "the same follower connected again");'
        replace = ''
        filter = 'net_a_follower_that_comes_back_replaces_its_silent_session'
    },
    @{
        suite = 'net'
        name = 'a silent follower session counts against the limit'
        file = 'src\net\server.cpp'
        find = 'const std::uint64_t lately = m_config.timings.ping_after_ms + m_config.timings.ping_after_ms / 6;'
        replace = 'const std::uint64_t lately = ~std::uint64_t{0};'
        filter = 'net_a_follower_that_comes_back_replaces_its_silent_session'
    },
    @{
        suite = 'net'
        name = 'silent connections keep a follower out'
        file = 'src\net\server.cpp'
        find = '(m_peers.size() >= m_config.most_followers + kSpareConnections && !make_room())'
        replace = '(m_peers.size() >= m_config.most_followers + kSpareConnections)'
        filter = 'net_silent_connections_make_room_for_a_follower'
    },
    @{
        suite = 'net'
        name = 'sockets are inherited by child processes'
        file = 'src\net\reactor.cpp'
        find = 'WSASocketW(AF_INET, type, protocol, nullptr, 0, WSA_FLAG_OVERLAPPED | kNoInherit);'
        replace = 'WSASocketW(AF_INET, type, protocol, nullptr, 0, WSA_FLAG_OVERLAPPED);'
        filter = 'reactor_sockets_are_not_inherited_by_child_processes'
    }
)

$selected = @($cases | Where-Object {
    $mutation = $_
    (-not $Only -or $mutation.suite -eq $Only) -and (-not $Case -or @($Case -split '\+' | Where-Object { $_ -and $mutation.filter -like "*$_*" }).Count -gt 0)
})

$baselineOnly = (@($selected | ForEach-Object { $suites[$_.suite].only } | Sort-Object -Unique) -join '+')
$baselineProblems = @{}
$results = @()
if ($selected.Count -gt 0) {
    Write-Host '==== baseline: every case''s filter on the unchanged sources'
    $built = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $build -Platforms $Platform -Only $baselineOnly -SkipTests)
    if ($LASTEXITCODE -ne 0) {
        Write-Host 'BASELINE FAILED: the unchanged sources did not build'
        $built | Select-Object -Last 15 | ForEach-Object { Write-Host "    $_" }
        exit 3
    }
    $filters = [ordered]@{}
    foreach ($mutation in $selected) { $filters["$($mutation.suite)|$($mutation.filter)"] = $mutation }
    foreach ($key in @($filters.Keys)) {
        $mutation = $filters[$key]
        $exe = Join-Path $root "build\bin\$Platform\$($suites[$mutation.suite].program).exe"
        $output = @(& $exe $mutation.filter)
        $code = $LASTEXITCODE
        $summary = Get-TestSummary $output
        $problem = ''
        if (-not $summary) {
            $problem = "ended without its summary line (exit $code)"
        } elseif ($summary.ran -eq 0) {
            $problem = 'matches no test'
        } elseif ($code -ne 0 -or $summary.failed -ne 0) {
            $problem = "fails on the unchanged sources ($($summary.failed) of $($summary.ran) failed, exit $code)"
        }
        if ($problem) {
            $baselineProblems[$key] = $problem
            Write-Host "BASELINE FAIL  [$($mutation.filter)] $problem"
            $output | Where-Object { $_ -match 'FAILED|FAIL ' } | Select-Object -First 3 | ForEach-Object { Write-Host "    $_" }
        } else {
            Write-Host "baseline ok    [$($mutation.filter)] $($summary.ran) test(s)"
        }
    }
}

foreach ($mutation in $selected) {
    $key = "$($mutation.suite)|$($mutation.filter)"
    if ($baselineProblems.ContainsKey($key)) {
        $line = "BASELINE FAIL  $($mutation.name)  [$($mutation.filter)] $($baselineProblems[$key])"
        Write-Host $line
        $results += $line
        continue
    }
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
        $runLog = Join-Path $root 'build\logs\mutation-run.txt'
        New-Item -ItemType Directory -Force (Split-Path -Parent $runLog) | Out-Null
        $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$build`"", '-Platforms', $Platform, '-Only', $suite.only, '-TestFilter', $mutation.filter)
        $process = Start-Process powershell -ArgumentList $arguments -RedirectStandardOutput $runLog -NoNewWindow -PassThru
        $null = $process.Handle
        $finished = $process.WaitForExit($CaseTimeoutSeconds * 1000)
        if (-not $finished) {
            & taskkill.exe /T /F /PID $process.Id 2>&1 | Out-Null
            [void]$process.WaitForExit(30000)
        }
        $code = $process.ExitCode
        $output = @(Get-Content $runLog -ErrorAction SilentlyContinue)
        if (-not $finished) {
            $outcome = 'TIMED OUT    '
            $output | Select-Object -Last 5 | ForEach-Object { Write-Host "    $_" }
        } elseif (-not (Test-Path $log)) {
            $outcome = 'DID NOT BUILD'
            $output | Select-Object -Last 15 | ForEach-Object { Write-Host "    $_" }
        } elseif ($code -ne 0) {
            $logged = @(Get-Content $log)
            $summary = Get-TestSummary $logged
            $failedTests = @($logged | ForEach-Object { if ("$_" -match '^\s*FAIL\s+(\S+)') { $Matches[1] } })
            if ($summary -and $summary.ran -eq 0) {
                $outcome = 'MISSING      '
            } elseif (@($failedTests | Where-Object { $_ -like "*$($mutation.filter)*" }).Count -gt 0) {
                $outcome = 'CAUGHT       '
                $logged | Where-Object { $_ -match 'FAILED|FAIL ' } | Select-Object -First 3 | ForEach-Object { Write-Host "    $_" }
            } else {
                $outcome = 'NOT BY ITS TEST'
                Write-Host "    the run failed (exit $code) but no test named like [$($mutation.filter)] failed: $($failedTests -join ', ')"
                $logged | Select-Object -Last 5 | ForEach-Object { Write-Host "    $_" }
            }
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
if ($baselineProblems.Count -gt 0) { Write-Host "BASELINE FAILED: $($baselineProblems.Count) filter(s) match no test or fail on the unchanged sources"; exit 3 }
if ($missed -gt 0) { exit 1 }
exit 0
