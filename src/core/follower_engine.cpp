#include "core/follower_engine.h"

#include <algorithm>

namespace unison {

namespace {

template <typename T>
bool contains(const std::vector<T>& list, const T& value) {
	return std::find(list.begin(), list.end(), value) != list.end();
}

template <typename T>
void add_once(std::vector<T>& list, const T& value) {
	if (!contains(list, value)) list.push_back(value);
}

template <typename Container, typename T>
void erase_value(Container& list, const T& value) {
	list.erase(std::remove(list.begin(), list.end(), value), list.end());
}

}

MirrorsAtStop mirrors_at_stop(PlaylistHost& host, const Id& main_id) {
	MirrorsAtStop record;
	record.main_id = main_id;
	if (main_id.is_zero()) return record;
	const std::size_t count = host.count();
	for (std::size_t index = 0; index < count; ++index) {
		const LocalPlaylist info = host.describe(index);
		if (!info.tag || info.tag->main_id != main_id) continue;
		const Id id = info.tag->playlist_id;
		if (std::any_of(record.mirrors.begin(), record.mirrors.end(), [&id](const NotWanted& item) { return item.id == id; })) continue;
		record.mirrors.push_back(NotWanted{id, info.tag->applied_name, main_id});
	}
	return record;
}

std::vector<NotWanted> gone_while_away(const MirrorsAtStop& record, PlaylistHost& host, const Id& main_id, const std::vector<NotWanted>& not_wanted) {
	std::vector<NotWanted> gone;
	if (main_id.is_zero() || record.main_id != main_id) return gone;
	const MirrorsAtStop now = mirrors_at_stop(host, main_id);
	for (const NotWanted& item : record.mirrors) {
		const auto same = [&item](const NotWanted& other) { return other.id == item.id; };
		if (std::any_of(now.mirrors.begin(), now.mirrors.end(), same) || std::any_of(not_wanted.begin(), not_wanted.end(), same)) continue;
		gone.push_back(item);
	}
	return gone;
}

void FollowerEngine::configure(const FollowerSettings& settings, std::vector<NotWanted> not_wanted) {
	const bool other_main = settings.main_id != m_settings.main_id;
	m_settings = settings;
	m_ignore = IgnoreList(m_platform, settings.ignore_names);
	m_not_wanted = std::move(not_wanted);
	if (other_main) {
		m_manifest.reset();
		m_phase = Phase::idle;
		m_unverified.clear();
		m_edited.clear();
		m_split_later.clear();
		m_fetch_queue.clear();
		m_fetch_outstanding.reset();
		m_arrived.reset();
		m_shown.clear();
		m_asked_names.clear();
		m_kept_before_deleting.clear();
		m_copied.clear();
		m_host.discard_prepared();
		clear_delete_queue();
		m_pending_deletions.clear();
		m_approved_deletions.clear();
		m_clashes.clear();
		m_takeovers.clear();
		m_hold = false;
	}
	if (m_connected) request_pass();
}

void FollowerEngine::require_first_backup() {
	if (!m_backup || m_backup->purpose != BackupFor::everything) m_first_backup = FirstBackup::needed;
	m_recorded = 0;
}

bool FollowerEngine::mine(const LocalPlaylist& playlist) const {
	return playlist.tag && playlist.tag->main_id == m_settings.main_id && !m_settings.main_id.is_zero();
}

bool FollowerEngine::ignored(std::string_view name) const {
	return m_ignore.contains(m_platform, name);
}

bool FollowerEngine::not_wanted_contains(const Id& id) const {
	return std::any_of(m_not_wanted.begin(), m_not_wanted.end(), [&id](const NotWanted& item) { return item.id == id; });
}

std::optional<FollowerEngine::Found> FollowerEngine::find_mirror(const Id& id) {
	std::optional<Found> first;
	const std::size_t count = m_host.count();
	for (std::size_t index = 0; index < count; ++index) {
		LocalPlaylist info = m_host.describe(index);
		if (!mine(info) || info.tag->playlist_id != id) continue;
		if (info.name == info.tag->applied_name) return Found{index, std::move(info)};
		if (!first) first = Found{index, std::move(info)};
	}
	return first;
}

bool FollowerEngine::listed(const Id& id) const {
	return m_manifest && std::any_of(m_manifest->entries.begin(), m_manifest->entries.end(), [&id](const ManifestEntry& entry) { return entry.id == id; });
}

std::optional<FollowerEngine::Found> FollowerEngine::find_orphan(const ManifestEntry& entry) {
	std::optional<Found> first;
	const std::size_t count = m_host.count();
	for (std::size_t index = 0; index < count; ++index) {
		LocalPlaylist info = m_host.describe(index);
		if (!mine(info) || info.tag->applied_name != entry.name || listed(info.tag->playlist_id)) continue;
		if (info.tag->applied_hash == entry.hash && !info.tag->needs_content) return Found{index, std::move(info)};
		if (!first) first = Found{index, std::move(info)};
	}
	return first;
}

std::optional<FollowerEngine::Found> FollowerEngine::find_candidate(const ManifestEntry& entry) {
	std::vector<std::size_t> free;
	const std::size_t count = m_host.count();
	for (std::size_t index = 0; index < count; ++index) {
		if (contains(m_claimed, index)) continue;
		const LocalPlaylist info = m_host.describe(index);
		if (info.name != entry.name || mine(info) || info.locked || info.autoplaylist) continue;
		free.push_back(index);
	}
	if (free.empty()) return std::nullopt;
	std::size_t chosen = free.front();
	if (free.size() > 1) {
		std::vector<ContentHash> hashes;
		hashes.reserve(free.size());
		for (const std::size_t index : free) hashes.push_back(content_hash(m_platform, m_host.entries(index)));
		const auto partner_of_another = [&](const ContentHash& hash) {
			return std::any_of(m_manifest->entries.begin(), m_manifest->entries.end(), [&](const ManifestEntry& other) { return other.id != entry.id && other.name == entry.name && other.hash == hash; });
		};
		const auto exact = std::find(hashes.begin(), hashes.end(), entry.hash);
		if (exact != hashes.end()) {
			chosen = free[static_cast<std::size_t>(exact - hashes.begin())];
		} else {
			const auto spare = std::find_if(hashes.begin(), hashes.end(), [&](const ContentHash& hash) { return !partner_of_another(hash); });
			if (spare != hashes.end()) chosen = free[static_cast<std::size_t>(spare - hashes.begin())];
		}
	}
	return Found{chosen, m_host.describe(chosen)};
}

std::optional<std::size_t> FollowerEngine::find_by_content(const std::string& name, const ContentHash& hash, const std::vector<std::size_t>& taken) {
	const std::size_t count = m_host.count();
	for (std::size_t index = 0; index < count; ++index) {
		if (contains(taken, index)) continue;
		const LocalPlaylist info = m_host.describe(index);
		if (info.name != name || mine(info) || info.locked || info.autoplaylist) continue;
		if (content_hash(m_platform, m_host.entries(index)) == hash) return index;
	}
	return std::nullopt;
}

bool FollowerEngine::takeover_pending(const Id& id) const {
	return std::any_of(m_takeovers.begin(), m_takeovers.end(), [&id](const Takeover& item) { return item.id == id; });
}

std::vector<std::string> FollowerEngine::all_names() {
	std::vector<std::string> names;
	const std::size_t count = m_host.count();
	names.reserve(count);
	for (std::size_t index = 0; index < count; ++index) names.push_back(m_host.describe(index).name);
	return names;
}

std::size_t FollowerEngine::mirror_count() {
	std::size_t mirrors = 0;
	const std::size_t count = m_host.count();
	for (std::size_t index = 0; index < count; ++index) {
		if (mine(m_host.describe(index))) ++mirrors;
	}
	return mirrors;
}

bool FollowerEngine::waiting_as_clash(std::size_t index, const LocalPlaylist& playlist) {
	if (playlist.locked || playlist.autoplaylist) return false;
	const auto named = [&playlist](const Clash& clash) { return clash.name == playlist.name; };
	const std::size_t clashes = static_cast<std::size_t>(std::count_if(m_clashes.begin(), m_clashes.end(), named));
	if (clashes == 0) return false;
	std::size_t candidates = 0;
	const std::size_t count = m_host.count();
	for (std::size_t other = 0; other < count; ++other) {
		const LocalPlaylist info = m_host.describe(other);
		if (info.name == playlist.name && !mine(info) && !info.locked && !info.autoplaylist) ++candidates;
	}
	if (candidates <= clashes) return true;
	return std::any_of(m_clashes.begin(), m_clashes.end(), [&](const Clash& clash) { return named(clash) && clash.local_index == index; });
}

MirrorStatus FollowerEngine::status_of(std::size_t index, const LocalPlaylist& playlist) {
	if (!mine(playlist)) return waiting_as_clash(index, playlist) ? MirrorStatus::clash : MirrorStatus::own;
	const Id& id = playlist.tag->playlist_id;
	if (std::any_of(m_pending_deletions.begin(), m_pending_deletions.end(), [&id](const PendingDeletion& item) { return item.id == id; })) return MirrorStatus::deleted_on_leader;
	if (playlist.locked) return MirrorStatus::locked;
	if (std::any_of(m_left_alone.begin(), m_left_alone.end(), [&id](const auto& item) { return item.first == id; })) return MirrorStatus::left_alone;
	if (ignored(playlist.name)) return MirrorStatus::never_sync;
	if (!m_connected) return MirrorStatus::offline;
	if (m_manifest) {
		const auto entry = std::find_if(m_manifest->entries.begin(), m_manifest->entries.end(), [&id](const ManifestEntry& item) { return item.id == id; });
		if (entry != m_manifest->entries.end()) {
			if (entry->flags & kEntryHeld) return MirrorStatus::leader_holds;
			if (ignored(entry->name)) return MirrorStatus::never_sync;
		}
	}
	return count_changes(playlist.tag->local).any() ? MirrorStatus::edited : MirrorStatus::synced;
}

void FollowerEngine::note(std::string text) {
	if (m_log.size() < 200) m_log.push_back(std::move(text));
}

void FollowerEngine::refused(const char* what, const std::string& name) {
	note(std::string("foobar2000 did not allow ") + what + " \"" + name + "\"; it is tried again later");
	m_retry_wanted = true;
}

void FollowerEngine::request_pass() {
	m_pass_requested = true;
}

void FollowerEngine::want_fetch(const Id& id) {
	if (m_fetch_outstanding && *m_fetch_outstanding == id) return;
	if (m_arrived && m_arrived->id == id) return;
	if (std::find(m_fetch_queue.begin(), m_fetch_queue.end(), id) == m_fetch_queue.end()) m_fetch_queue.push_back(id);
}

void FollowerEngine::connected() {
	m_connected = true;
	m_left_alone.clear();
	m_split_times.clear();
	m_manifest.reset();
	m_phase = Phase::idle;
	m_fetch_outstanding.reset();
	m_fetch_queue.clear();
	verify_all();
}

void FollowerEngine::disconnected() {
	m_connected = false;
	m_fresh.clear();
	m_manifest.reset();
	m_phase = Phase::idle;
	m_pass_requested = false;
	m_fetch_outstanding.reset();
	m_fetch_queue.clear();
	clear_delete_queue();
	m_pending_deletions.clear();
	m_new_clashes.clear();
}

void FollowerEngine::manifest_received(Manifest manifest) {
	m_manifest = std::move(manifest);
	m_phase = Phase::idle;
	clear_delete_queue();
	request_pass();
}

void FollowerEngine::playlist_received(const Id& id, const ContentHash& hash, std::vector<Entry> entries) {
	if (!m_fetch_outstanding || *m_fetch_outstanding != id) return;
	m_fetch_outstanding.reset();
	Arrived arrived;
	arrived.id = id;
	arrived.hash = hash;
	arrived.entries = std::move(entries);
	arrived.stored_otherwise = store_as_saved(arrived.entries);
	m_host.discard_prepared();
	m_arrived = std::move(arrived);
}

void FollowerEngine::playlist_gone(const Id& id) {
	if (m_fetch_outstanding && *m_fetch_outstanding == id) m_fetch_outstanding.reset();
}

void FollowerEngine::mirror_touched(const Id& playlist_id) {
	add_once(m_edited, playlist_id);
	m_edit_due = false;
	m_edit_timer_wanted = true;
}

void FollowerEngine::mirror_removed_by_user(const MirrorTag& tag) {
	if (tag.main_id != m_settings.main_id) return;
	erase_value(m_edited, tag.playlist_id);
	erase_value(m_unverified, tag.playlist_id);
	m_shown.erase(tag.playlist_id);
	if (m_settings.deleted_mirrors_return) {
		request_pass();
		return;
	}
	if (!not_wanted_contains(tag.playlist_id)) {
		m_not_wanted.push_back(NotWanted{tag.playlist_id, tag.applied_name, m_settings.main_id});
		m_not_wanted_changed = true;
	}
}

void FollowerEngine::playlists_changed() {
	request_pass();
}

void FollowerEngine::edit_timer_fired() {
	if (!m_edited.empty()) m_edit_due = true;
}

void FollowerEngine::retry_timer_fired() {
	if (m_first_backup == FirstBackup::failed) m_first_backup = FirstBackup::needed;
	for (const Id& id : m_split_later) add_once(m_edited, id);
	m_split_later.clear();
	m_edit_due = !m_edited.empty();
	request_pass();
}

void FollowerEngine::verify_all() {
	const std::size_t count = m_host.count();
	for (std::size_t index = 0; index < count; ++index) {
		const LocalPlaylist info = m_host.describe(index);
		if (mine(info)) add_once(m_unverified, info.tag->playlist_id);
	}
	request_pass();
}

void FollowerEngine::mirror_again(const Id& id) {
	const auto before = m_not_wanted.size();
	m_not_wanted.erase(std::remove_if(m_not_wanted.begin(), m_not_wanted.end(), [&id](const NotWanted& item) { return item.id == id; }), m_not_wanted.end());
	if (m_not_wanted.size() != before) m_not_wanted_changed = true;
	request_pass();
}

bool FollowerEngine::resolve_clash(const Id& id, ClashChoice choice) {
	const auto found_clash = std::find_if(m_clashes.begin(), m_clashes.end(), [&id](const Clash& clash) { return clash.id == id; });
	if (found_clash == m_clashes.end()) return false;
	const Clash clash = *found_clash;
	m_clashes.erase(found_clash);
	request_pass();
	if (choice == ClashChoice::do_not_mirror) {
		if (!not_wanted_contains(id)) {
			m_not_wanted.push_back(NotWanted{id, clash.name, m_settings.main_id});
			m_not_wanted_changed = true;
		}
		return true;
	}
	const auto candidate = find_by_content(clash.name, clash.local_hash, {});
	if (!candidate) return false;
	if (choice == ClashChoice::keep_mine) {
		const std::string name = local_copy_name(clash.name, all_names());
		if (!m_host.rename(*candidate, name)) {
			refused("renaming", clash.name);
			return false;
		}
		return true;
	}
	if (!takeover_pending(id)) {
		Takeover item;
		item.id = id;
		item.name = clash.name;
		item.local_hash = clash.local_hash;
		item.fetch = true;
		m_takeovers.push_back(std::move(item));
	}
	return true;
}

void FollowerEngine::resolve_deletions(bool delete_them, const std::vector<Id>& shown) {
	const std::vector<PendingDeletion> pending = std::move(m_pending_deletions);
	m_pending_deletions.clear();
	m_hold = false;
	request_pass();
	for (const PendingDeletion& item : pending) {
		if (!contains(shown, item.id)) continue;
		if (delete_them) {
			add_once(m_approved_deletions, item.id);
			continue;
		}
		const auto found = find_mirror(item.id);
		if (found && !m_host.set_tag(found->index, nullptr)) refused("releasing", found->info.name);
		else m_shown.erase(item.id);
	}
}

bool FollowerEngine::keep_local_edit(const Found& found, MirrorTag& tag, const std::vector<Entry>& entries, const ContentHash& hash) {
	const auto shown = m_shown.find(tag.playlist_id);
	if (shown == m_shown.end()) return false;
	std::vector<std::uint64_t> now = entry_keys(entries);
	const LocalEdit edit = compare_with_shown(shown->second, now, tag.local);
	if (!edit.any() || !allowed(edit, m_settings.rules)) return false;
	MirrorTag kept = tag;
	absorb(kept.local, edit, shown->second, now);
	if (hash == kept.applied_hash) kept.local.own_order = false;
	kept.shown_hash = hash;
	if (kept.local.empty() && hash == kept.applied_hash) kept.shown_hash.reset();
	if (!m_host.set_tag(found.index, &kept)) {
		refused("marking", found.info.name);
		return false;
	}
	tag = kept;
	shown->second = std::move(now);
	++m_counts.kept;
	return true;
}

bool FollowerEngine::leave_alone(const Found& found) {
	const Id& id = found.info.tag->playlist_id;
	if (std::any_of(m_left_alone.begin(), m_left_alone.end(), [&id](const auto& item) { return item.first == id; })) return true;
	if (!found.info.locked) {
		erase_value(m_locked_noted, id);
		return false;
	}
	note_locked(found);
	return true;
}

void FollowerEngine::count_split(const MirrorTag& tag) {
	std::deque<std::uint64_t>& times = m_split_times[tag.playlist_id];
	while (!times.empty() && m_now - times.front() >= kSplitWindowMs) times.pop_front();
	times.push_back(m_now);
	if (times.size() < kSplitsBeforeLeftAlone) return;
	m_split_times.erase(tag.playlist_id);
	m_left_alone.emplace_back(tag.playlist_id, tag.applied_name);
	note("\"" + tag.applied_name + "\" was changed again and again after it was put back (" + std::to_string(kSplitsBeforeLeftAlone) + " copies within 10 minutes), so it is left alone until Sync now or a restart");
}

std::vector<std::string> FollowerEngine::left_alone() const {
	std::vector<std::string> names;
	for (const auto& item : m_left_alone) names.push_back(item.second);
	return names;
}

void FollowerEngine::note_locked(const Found& found) {
	if (contains(m_locked_noted, found.info.tag->playlist_id)) return;
	m_locked_noted.push_back(found.info.tag->playlist_id);
	note("\"" + found.info.name + "\" is locked by another component, so it is left as it is until it is unlocked");
}

void FollowerEngine::keep_name_as_stored(std::size_t index, MirrorTag& tag) {
	const std::string stored = m_host.describe(index).name;
	if (stored == tag.applied_name) return;
	tag.applied_name = stored;
	if (!m_host.set_tag(index, &tag)) refused("marking", stored);
}

FollowerEngine::SplitResult FollowerEngine::ensure_split(const Found& found, std::vector<Entry>* current, ContentHash* current_hash, std::vector<std::uint64_t>* current_keys) {
	if (leave_alone(found)) return SplitResult::clean;
	MirrorTag tag = *found.info.tag;
	std::vector<Entry> entries = m_host.entries(found.index);
	const ContentHash hash = content_hash(m_platform, entries);
	const bool renamed = found.info.name != tag.applied_name;
	const ContentHash expected = tag.shown();
	bool edited = hash != expected;
	if (edited && tag.needs_content) {
		if (tag.split_hash) {
			edited = *tag.split_hash != hash;
		} else {
			const auto shown = m_shown.find(tag.playlist_id);
			edited = shown != m_shown.end() && shown->second != entry_keys(entries);
		}
	}
	if ((edited || renamed) && tag.needs_content && tag.split_hash && !m_connected) return SplitResult::deferred;
	if (!renamed && edited && !tag.needs_content) {
		if (keep_local_edit(found, tag, entries, hash)) {
			if (current_hash) *current_hash = hash;
			if (current_keys) *current_keys = m_shown[tag.playlist_id];
			if (current) *current = std::move(entries);
			return SplitResult::clean;
		}
		if (hash == tag.applied_hash) {
			tag.local = LocalChanges();
			tag.shown_hash.reset();
			tag.split_hash.reset();
			tag.refresh = false;
			if (!m_host.set_tag(found.index, &tag)) {
				refused("marking", found.info.name);
				return SplitResult::failed;
			}
			edited = false;
		}
	}
	if (!renamed && !edited) {
		if (hash == expected && (tag.needs_content || tag.split_hash)) {
			tag.needs_content = false;
			tag.split_hash.reset();
			m_host.set_tag(found.index, &tag);
		}
		std::vector<std::uint64_t> keys = entry_keys(entries);
		if (current_keys) *current_keys = keys;
		if (!tag.needs_content) m_shown[tag.playlist_id] = std::move(keys);
		if (current_hash) *current_hash = hash;
		if (current) *current = std::move(entries);
		return SplitResult::clean;
	}
	const std::string copy_name = renamed ? found.info.name : local_copy_name(tag.applied_name, all_names());
	const bool was_active = m_host.active() == std::optional<std::size_t>(found.index);
	const bool mark = hash != tag.applied_hash;
	const bool forget = !mark && hash != expected;
	const auto copied = m_copied.find(tag.playlist_id);
	if (copied == m_copied.end() || copied->second != hash) {
		const auto copy = m_host.create_copy(found.index, copy_name, found.index + 1);
		if (!copy) {
			refused("copying", found.info.name);
			return SplitResult::failed;
		}
		m_copied[tag.playlist_id] = hash;
		if (was_active) m_host.activate(*copy);
		++m_counts.split;
		note("kept your changes to \"" + tag.applied_name + "\" as \"" + copy_name + "\"");
		count_split(tag);
	}
	if (renamed && !m_host.rename(found.index, tag.applied_name)) {
		refused("renaming", found.info.name);
		return SplitResult::failed;
	}
	if (mark || forget) {
		if (mark) {
			tag.needs_content = true;
			tag.split_hash = hash;
		}
		tag.local = LocalChanges();
		tag.shown_hash.reset();
		tag.refresh = false;
		if (!m_host.set_tag(found.index, &tag)) {
			refused("marking", found.info.name);
			return SplitResult::failed;
		}
		m_shown.erase(tag.playlist_id);
	}
	m_copied.erase(tag.playlist_id);
	if (renamed) keep_name_as_stored(found.index, tag);
	if (forget) m_shown[tag.playlist_id] = entry_keys(entries);
	if (tag.needs_content) want_fetch(tag.playlist_id);
	return SplitResult::split;
}

void FollowerEngine::split_failed(const Id& id) {
	add_once(m_split_later, id);
	m_retry_wanted = true;
}

void FollowerEngine::split_step() {
	const Id id = m_edited.front();
	m_edited.erase(m_edited.begin());
	if (m_edited.empty()) m_edit_due = false;
	const auto found = find_mirror(id);
	if (!found || ignored(found->info.name)) return;
	if (ensure_split(*found) == SplitResult::failed) split_failed(id);
}

void FollowerEngine::verify_step() {
	const Id id = m_unverified.back();
	m_unverified.pop_back();
	const auto found = find_mirror(id);
	if (!found || ignored(found->info.name)) return;
	if (ensure_split(*found) == SplitResult::failed) split_failed(id);
}

void FollowerEngine::apply_step() {
	Arrived& arrived = *m_arrived;
	if (arrived.prepared && arrived.prepared_count < arrived.planned.inserted) {
		m_last_step = "making tracks for a mirror";
		const std::size_t count = (std::min)(kPrepareChunk, arrived.planned.inserted - arrived.prepared_count);
		const std::span<const Entry> chunk(arrived.wanted().data() + arrived.planned.first + arrived.prepared_count, count);
		if (m_host.prepare(chunk)) {
			arrived.prepared_count += count;
			return;
		}
		m_host.discard_prepared();
		arrived.prepared = false;
		arrived.prepared_count = 0;
	}
	const auto found = find_mirror(arrived.id);
	if (!found || ignored(found->info.name) || leave_alone(*found)) {
		m_host.discard_prepared();
		m_arrived.reset();
		return;
	}
	std::vector<Entry> current;
	ContentHash current_hash;
	std::vector<std::uint64_t> current_keys;
	const SplitResult split = ensure_split(*found, &current, &current_hash, &current_keys);
	if (split == SplitResult::failed || split == SplitResult::deferred) {
		m_host.discard_prepared();
		m_arrived.reset();
		return;
	}
	if (split == SplitResult::split) {
		m_host.discard_prepared();
		arrived.prepared = false;
		arrived.prepared_count = 0;
		return;
	}
	MirrorTag tag = *m_host.describe(found->index).tag;
	LocalChanges local = tag.local;
	const bool exact = local.empty();
	std::vector<Entry> target;
	std::vector<std::uint64_t> target_keys;
	if (!exact) {
		if (arrived.leader_keys.size() != arrived.entries.size()) arrived.leader_keys = entry_keys(arrived.entries);
		target = merge_with_leader(current, current_keys, arrived.entries, arrived.leader_keys, local, &target_keys);
	}
	const std::vector<Entry>& wanted_entries = exact ? arrived.entries : target;
	const ContentDifference wanted = difference(current, wanted_entries);
	if (wanted.removed == 0 && wanted.inserted == 0) {
		m_host.discard_prepared();
		const std::optional<ContentHash> shown = local.empty() && current_hash == arrived.hash ? std::optional<ContentHash>() : std::optional<ContentHash>(current_hash);
		if (tag.applied_hash != arrived.hash || tag.needs_content || tag.split_hash || tag.refresh || !(tag.local == local) || tag.shown_hash != shown) {
			tag.applied_hash = arrived.hash;
			tag.needs_content = false;
			tag.split_hash.reset();
			tag.refresh = false;
			tag.local = local;
			tag.shown_hash = shown;
			if (tag.shown_hash && *tag.shown_hash == tag.applied_hash && tag.local.empty()) tag.shown_hash.reset();
			if (!m_host.set_tag(found->index, &tag)) refused("marking", found->info.name);
		}
		m_shown[tag.playlist_id] = std::move(current_keys);
		m_arrived.reset();
		return;
	}
	const bool same_plan = arrived.prepared && arrived.planned.first == wanted.first && arrived.planned.removed == wanted.removed && arrived.planned.inserted == wanted.inserted && arrived.exact == exact && (exact || arrived.target == target);
	if (!same_plan) {
		m_host.discard_prepared();
		arrived.prepared = true;
		arrived.planned = wanted;
		arrived.prepared_count = 0;
		arrived.exact = exact;
		arrived.target = std::move(target);
		arrived.target_keys = std::move(target_keys);
		arrived.local = local;
	}
	if (arrived.prepared_count < wanted.inserted) {
		m_last_step = "making tracks for a mirror";
		const std::size_t count = (std::min)(kPrepareChunk, wanted.inserted - arrived.prepared_count);
		const std::span<const Entry> chunk(arrived.wanted().data() + wanted.first + arrived.prepared_count, count);
		if (!m_host.prepare(chunk)) {
			refused("adding tracks to", found->info.name);
			m_host.discard_prepared();
			m_arrived.reset();
			return;
		}
		arrived.prepared_count += count;
		if (arrived.prepared_count < wanted.inserted) return;
		if (wanted.inserted > kPrepareChunk) return;
	}
	m_last_step = "replacing tracks in a mirror";
	const MirrorTag before = tag;
	tag.needs_content = true;
	tag.split_hash.reset();
	if (!m_host.set_tag(found->index, &tag)) {
		refused("marking", found->info.name);
		m_host.discard_prepared();
		m_arrived.reset();
		return;
	}
	m_shown[tag.playlist_id] = arrived.exact ? entry_keys(arrived.entries) : arrived.target_keys;
	const ReplaceResult replaced = m_host.replace_range(found->index, wanted.first, wanted.removed);
	if (replaced != ReplaceResult::done) {
		if (replaced == ReplaceResult::refused_unchanged) {
			m_host.set_tag(found->index, &before);
			m_shown[tag.playlist_id] = std::move(current_keys);
		} else {
			tag.split_hash = content_hash(m_platform, m_host.entries(found->index));
			m_host.set_tag(found->index, &tag);
			m_shown.erase(tag.playlist_id);
		}
		refused("changing", found->info.name);
		m_host.discard_prepared();
		m_arrived.reset();
		return;
	}
	tag.applied_hash = arrived.hash;
	tag.needs_content = false;
	tag.refresh = false;
	tag.local = arrived.exact ? LocalChanges() : arrived.local;
	tag.shown_hash.reset();
	if (!tag.local.empty() || arrived.stored_otherwise) tag.shown_hash = content_hash(m_platform, arrived.wanted());
	if (tag.shown_hash && *tag.shown_hash == tag.applied_hash && tag.local.empty()) tag.shown_hash.reset();
	if (!m_host.set_tag(found->index, &tag)) refused("marking", found->info.name);
	if (contains(m_fresh, arrived.id)) erase_value(m_fresh, arrived.id);
	else ++m_counts.updated;
	m_arrived.reset();
}

void FollowerEngine::normalize() {
	const std::size_t count = m_host.count();
	std::map<Id, std::vector<std::size_t>> holders;
	for (std::size_t index = 0; index < count; ++index) {
		const LocalPlaylist info = m_host.describe(index);
		if (mine(info)) holders[info.tag->playlist_id].push_back(index);
	}
	for (const auto& [id, indices] : holders) {
		if (not_wanted_contains(id)) {
			const Id gone = id;
			m_not_wanted.erase(std::remove_if(m_not_wanted.begin(), m_not_wanted.end(), [&gone](const NotWanted& item) { return item.id == gone; }), m_not_wanted.end());
			m_not_wanted_changed = true;
		}
		if (indices.size() < 2) continue;
		std::size_t keep = indices.front();
		int best = -1;
		for (const std::size_t index : indices) {
			const LocalPlaylist info = m_host.describe(index);
			int score = info.name == info.tag->applied_name ? 2 : 0;
			if (content_hash(m_platform, m_host.entries(index)) == info.tag->shown()) ++score;
			if (score > best) {
				best = score;
				keep = index;
			}
		}
		for (const std::size_t index : indices) {
			if (index == keep) continue;
			if (!m_host.set_tag(index, nullptr)) refused("releasing", m_host.describe(index).name);
		}
		m_shown.erase(id);
		add_once(m_unverified, id);
	}
}

bool FollowerEngine::entry_step(const ManifestEntry& entry) {
	if (not_wanted_contains(entry.id)) {
		for (NotWanted& item : m_not_wanted) {
			if (item.id != entry.id || !item.main_id.is_zero() || m_settings.main_id.is_zero()) continue;
			item.main_id = m_settings.main_id;
			m_not_wanted_changed = true;
		}
		return true;
	}
	if (ignored(entry.name) || (entry.flags & kEntryHeld)) return true;
	if (const auto mirror = find_mirror(entry.id)) {
		if (ignored(mirror->info.name)) return true;
		if (leave_alone(*mirror)) return true;
		MirrorTag tag = *mirror->info.tag;
		if (mirror->info.name != tag.applied_name) {
			const SplitResult split = ensure_split(*mirror);
			if (split == SplitResult::failed) return true;
			return false;
		}
		const auto asked = m_asked_names.find(entry.id);
		const bool stored_otherwise = asked != m_asked_names.end() && asked->second == entry.name;
		if (asked != m_asked_names.end() && !stored_otherwise) m_asked_names.erase(asked);
		if (tag.applied_name != entry.name && !stored_otherwise) {
			const MirrorTag before = tag;
			tag.applied_name = entry.name;
			if (!m_host.set_tag(mirror->index, &tag)) {
				refused("marking", mirror->info.name);
				return true;
			}
			if (!m_host.rename(mirror->index, entry.name)) {
				m_host.set_tag(mirror->index, &before);
				refused("renaming", mirror->info.name);
				return true;
			}
			keep_name_as_stored(mirror->index, tag);
			if (tag.applied_name != entry.name) m_asked_names[entry.id] = entry.name;
			++m_counts.renamed;
		}
		if (tag.applied_hash != entry.hash || tag.needs_content || tag.refresh) want_fetch(entry.id);
		return true;
	}
	for (NotWanted& item : m_not_wanted) {
		if (item.name != entry.name || listed(item.id)) continue;
		if (!item.main_id.is_zero() && item.main_id != m_settings.main_id) continue;
		item.id = entry.id;
		item.main_id = m_settings.main_id;
		m_not_wanted_changed = true;
		note("\"" + entry.name + "\" of the leader is not mirrored here, because a playlist of that name was deleted here before; Decisions > Mirror again brings it back");
		return true;
	}
	if (const auto orphan = find_orphan(entry)) {
		MirrorTag tag = *orphan->info.tag;
		const Id old_id = tag.playlist_id;
		tag.playlist_id = entry.id;
		if (!m_host.set_tag(orphan->index, &tag)) {
			refused("marking", orphan->info.name);
			return true;
		}
		for (std::vector<Id>* list : {&m_edited, &m_split_later, &m_unverified}) std::replace(list->begin(), list->end(), old_id, entry.id);
		if (const auto shown = m_shown.find(old_id); shown != m_shown.end()) {
			m_shown[entry.id] = std::move(shown->second);
			m_shown.erase(old_id);
		}
		++m_counts.repaired;
		return false;
	}
	if (takeover_pending(entry.id)) {
		const auto pending = std::find_if(m_takeovers.begin(), m_takeovers.end(), [&entry](const Takeover& item) { return item.id == entry.id; });
		if (const auto held = find_by_content(entry.name, pending->local_hash, m_claimed)) m_claimed.push_back(*held);
		return true;
	}
	const auto candidate = find_candidate(entry);
	if (!candidate) {
		const auto created = m_host.create(entry.name, m_host.count());
		if (!created) {
			refused("creating", entry.name);
			return true;
		}
		MirrorTag tag;
		tag.main_id = m_settings.main_id;
		tag.playlist_id = entry.id;
		tag.applied_hash = content_hash(m_platform, std::span<const Entry>());
		tag.applied_name = m_host.describe(*created).name;
		if (!m_host.set_tag(*created, &tag)) {
			refused("marking", entry.name);
			m_host.remove(*created);
			return true;
		}
		++m_counts.created;
		if (tag.applied_hash != entry.hash) {
			add_once(m_fresh, entry.id);
			want_fetch(entry.id);
		}
		return true;
	}
	const std::vector<Entry> local = m_host.entries(candidate->index);
	const ContentHash hash = content_hash(m_platform, local);
	m_claimed.push_back(candidate->index);
	if (hash == entry.hash || local.empty()) {
		Takeover item;
		item.id = entry.id;
		item.name = entry.name;
		item.local_hash = hash;
		item.fetch = hash != entry.hash;
		item.counted = true;
		m_takeovers.push_back(std::move(item));
		return true;
	}
	m_new_clashes.push_back(Clash{entry.id, entry.name, entry.entry_count, local.size(), hash, candidate->index});
	return true;
}

void FollowerEngine::plan_deletions() {
	std::vector<Id> listed;
	listed.reserve(m_manifest->entries.size());
	for (const ManifestEntry& entry : m_manifest->entries) listed.push_back(entry.id);
	std::sort(listed.begin(), listed.end());
	std::vector<PendingDeletion> missing;
	std::size_t mirrors = 0;
	const std::size_t count = m_host.count();
	for (std::size_t index = 0; index < count; ++index) {
		const LocalPlaylist info = m_host.describe(index);
		if (!mine(info)) continue;
		++mirrors;
		if (ignored(info.name)) continue;
		if (!std::binary_search(listed.begin(), listed.end(), info.tag->playlist_id)) missing.push_back(PendingDeletion{info.tag->playlist_id, info.tag->applied_name});
	}
	mirrors += m_takeovers.size();
	m_clashes = std::move(m_new_clashes);
	m_new_clashes.clear();
	clear_delete_queue();
	if (missing.empty()) {
		m_hold = false;
		m_pending_deletions.clear();
		m_approved_deletions.clear();
		return;
	}
	std::vector<PendingDeletion> unanswered;
	std::vector<Id> still_approved;
	for (PendingDeletion& item : missing) {
		if (contains(m_approved_deletions, item.id)) {
			m_delete_queue.push_back(item.id);
			still_approved.push_back(item.id);
		} else {
			unanswered.push_back(std::move(item));
		}
	}
	m_approved_deletions = std::move(still_approved);
	if (!unanswered.empty() && (m_hold || deletions_need_a_question(unanswered.size(), mirrors))) {
		m_hold = true;
		m_pending_deletions = std::move(unanswered);
		return;
	}
	m_hold = false;
	m_pending_deletions.clear();
	for (const PendingDeletion& item : unanswered) m_delete_queue.push_back(item.id);
}

void FollowerEngine::clear_delete_queue() {
	m_delete_queue.clear();
	m_saved_deletions.clear();
}

void FollowerEngine::save_deletions() {
	std::vector<std::size_t> indices;
	std::vector<Id> ids;
	std::vector<ContentHash> hashes;
	std::vector<Id> covered;
	const std::size_t count = m_host.count();
	for (std::size_t index = 0; index < count; ++index) {
		const LocalPlaylist info = m_host.describe(index);
		if (!mine(info) || ignored(info.name)) continue;
		const Id id = info.tag->playlist_id;
		if (contains(m_saved_deletions, id)) continue;
		if (std::find(m_delete_queue.begin(), m_delete_queue.end(), id) == m_delete_queue.end()) continue;
		const ContentHash hash = content_hash(m_platform, m_host.entries(index));
		if (already_saved(SavedContent{id, std::string(), hash})) {
			add_once(covered, id);
			continue;
		}
		indices.push_back(index);
		ids.push_back(id);
		hashes.push_back(hash);
	}
	for (const Id& id : covered) {
		if (!contains(ids, id)) m_saved_deletions.push_back(id);
	}
	std::deque<Id> kept;
	for (const Id& id : m_delete_queue) {
		if (contains(m_saved_deletions, id) || contains(ids, id)) kept.push_back(id);
	}
	m_delete_queue = std::move(kept);
	if (!indices.empty()) start_backup(indices, BackupReason::deleting_mirrors, BackupFor::deletions, std::move(ids), std::move(hashes));
}

void FollowerEngine::delete_step() {
	if (!contains(m_saved_deletions, m_delete_queue.front())) {
		m_last_step = "saving a backup of mirrors before deleting them";
		save_deletions();
		return;
	}
	const Id id = m_delete_queue.front();
	m_delete_queue.pop_front();
	erase_value(m_saved_deletions, id);
	const auto found = find_mirror(id);
	if (!found || ignored(found->info.name)) return;
	if (leave_alone(*found)) return;
	const SplitResult split = ensure_split(*found);
	if (split == SplitResult::failed || split == SplitResult::deferred) return;
	erase_value(m_edited, id);
	const auto current = m_host.describe(found->index).tag;
	if (current && !current->local.empty() && !contains(m_kept_before_deleting, id)) {
		const std::string copy_name = local_copy_name(current->applied_name, all_names());
		const bool was_active = m_host.active() == std::optional<std::size_t>(found->index);
		const auto copy = m_host.create_copy(found->index, copy_name, found->index + 1);
		if (!copy) {
			refused("copying", found->info.name);
			return;
		}
		if (was_active) m_host.activate(*copy);
		m_kept_before_deleting.push_back(id);
		++m_counts.split;
		note("kept your changes to \"" + current->applied_name + "\" as \"" + copy_name + "\" before deleting it");
	}
	if (!m_host.set_tag(found->index, nullptr)) {
		refused("releasing", found->info.name);
		return;
	}
	if (!m_host.remove(found->index)) {
		if (current) m_host.set_tag(found->index, &*current);
		refused("removing", found->info.name);
		return;
	}
	erase_value(m_kept_before_deleting, id);
	erase_value(m_approved_deletions, id);
	m_shown.erase(id);
	++m_counts.deleted;
}

void FollowerEngine::pass_step() {
	if (m_phase == Phase::normalize) {
		normalize();
		m_cursor = 0;
		m_claimed.clear();
		m_new_clashes.clear();
		m_phase = Phase::entries;
		return;
	}
	if (m_phase == Phase::entries) {
		if (m_cursor < m_manifest->entries.size()) {
			if (entry_step(m_manifest->entries[m_cursor])) ++m_cursor;
			return;
		}
		m_phase = Phase::deletions;
		return;
	}
	plan_deletions();
	m_phase = Phase::idle;
}

void FollowerEngine::save_takeovers() {
	std::vector<std::string> names;
	std::vector<Id> ids;
	for (Takeover& item : m_takeovers) {
		if (item.saved) continue;
		if (already_saved(SavedContent{Id(), item.name, item.local_hash})) {
			item.saved = true;
			continue;
		}
		add_once(names, item.name);
		ids.push_back(item.id);
	}
	if (names.empty()) return;
	std::vector<std::size_t> indices;
	std::vector<SavedContent> contents;
	const std::size_t count = m_host.count();
	for (std::size_t index = 0; index < count; ++index) {
		const LocalPlaylist info = m_host.describe(index);
		if (mine(info) || info.locked || info.autoplaylist || !contains(names, info.name)) continue;
		indices.push_back(index);
		contents.push_back(SavedContent{Id(), info.name, content_hash(m_platform, m_host.entries(index))});
	}
	if (indices.empty()) {
		m_takeovers.erase(std::remove_if(m_takeovers.begin(), m_takeovers.end(), [](const Takeover& item) { return !item.saved; }), m_takeovers.end());
		request_pass();
		return;
	}
	start_backup(indices, BackupReason::taking_over, BackupFor::takeovers, std::move(ids), {});
	if (m_backup) m_backup->contents = std::move(contents);
}

void FollowerEngine::takeover_step() {
	if (!m_takeovers.front().saved) {
		m_last_step = "saving a backup of playlists before taking them over";
		save_takeovers();
		return;
	}
	const Takeover item = m_takeovers.front();
	m_takeovers.erase(m_takeovers.begin());
	if (find_mirror(item.id)) return;
	if (!listed(item.id)) {
		request_pass();
		return;
	}
	const auto index = find_by_content(item.name, item.local_hash, {});
	if (!index) {
		request_pass();
		return;
	}
	MirrorTag tag;
	tag.main_id = m_settings.main_id;
	tag.playlist_id = item.id;
	tag.applied_hash = item.local_hash;
	tag.applied_name = item.name;
	if (!m_host.set_tag(*index, &tag)) {
		refused("marking", item.name);
		return;
	}
	if (item.counted) ++m_counts.adopted;
	if (item.fetch) want_fetch(item.id);
	else m_shown[item.id] = entry_keys(m_host.entries(*index));
}

std::size_t FollowerEngine::use_leader_order() {
	std::size_t changed = 0;
	const std::size_t count = m_host.count();
	for (std::size_t index = 0; index < count; ++index) {
		const LocalPlaylist info = m_host.describe(index);
		if (!mine(info) || !info.tag->local.own_order) continue;
		MirrorTag tag = *info.tag;
		if (!tag.shown_hash) tag.shown_hash = content_hash(m_platform, m_host.entries(index));
		tag.local.own_order = false;
		tag.refresh = true;
		if (!m_host.set_tag(index, &tag)) {
			refused("marking", info.name);
			continue;
		}
		++changed;
	}
	request_pass();
	return changed;
}

bool FollowerEngine::revertible(const LocalPlaylist& playlist) const {
	return mine(playlist) && !playlist.tag->local.empty() && !ignored(playlist.name);
}

std::size_t FollowerEngine::make_exact_copies() {
	const std::size_t count = m_host.count();
	for (std::size_t index = 0; index < count; ++index) {
		const LocalPlaylist info = m_host.describe(index);
		if (revertible(info)) add_once(m_resets, info.tag->playlist_id);
	}
	return m_resets.size();
}

std::size_t FollowerEngine::revert_to_leader(const std::vector<Id>& ids) {
	std::vector<Id> queued;
	const std::size_t count = m_host.count();
	for (std::size_t index = 0; index < count; ++index) {
		const LocalPlaylist info = m_host.describe(index);
		if (!revertible(info) || !contains(ids, info.tag->playlist_id)) continue;
		add_once(queued, info.tag->playlist_id);
		add_once(m_resets, info.tag->playlist_id);
	}
	return queued.size();
}

void FollowerEngine::reset_step() {
	std::vector<Id> present;
	std::vector<ContentHash> present_hashes;
	std::vector<std::size_t> unsaved;
	std::vector<Id> unsaved_ids;
	std::vector<ContentHash> unsaved_hashes;
	for (const Id& id : m_resets) {
		const auto found = find_mirror(id);
		if (!found) continue;
		const ContentHash hash = content_hash(m_platform, m_host.entries(found->index));
		present.push_back(id);
		present_hashes.push_back(hash);
		if (already_saved(SavedContent{id, std::string(), hash})) continue;
		unsaved.push_back(found->index);
		unsaved_ids.push_back(id);
		unsaved_hashes.push_back(hash);
	}
	m_resets = std::move(present);
	if (!unsaved.empty()) {
		m_last_step = "saving a backup of mirrors before making them exact copies";
		start_backup(unsaved, BackupReason::making_exact_copies, BackupFor::resets, std::move(unsaved_ids), std::move(unsaved_hashes));
		return;
	}
	for (std::size_t i = 0; i < m_resets.size(); ++i) {
		const auto found = find_mirror(m_resets[i]);
		if (!found) continue;
		MirrorTag tag = *found->info.tag;
		tag.shown_hash = present_hashes[i];
		tag.local = LocalChanges();
		tag.refresh = true;
		if (!m_host.set_tag(found->index, &tag)) {
			refused("marking", found->info.name);
			continue;
		}
		m_shown.erase(m_resets[i]);
	}
	m_resets.clear();
	request_pass();
}

bool FollowerEngine::record_step() {
	while (m_recorded < m_unverified.size()) {
		const Id id = m_unverified[m_recorded++];
		if (m_shown.count(id) > 0) continue;
		const auto found = find_mirror(id);
		if (!found) continue;
		const MirrorTag& tag = *found->info.tag;
		if (found->info.name != tag.applied_name || tag.needs_content || tag.split_hash) return true;
		std::vector<Entry> entries = m_host.entries(found->index);
		if (content_hash(m_platform, entries) == tag.shown()) m_shown[id] = entry_keys(entries);
		return true;
	}
	return false;
}

void FollowerEngine::first_backup_step() {
	std::vector<std::size_t> indices(m_host.count());
	for (std::size_t index = 0; index < indices.size(); ++index) indices[index] = index;
	if (indices.empty()) {
		m_first_backup = FirstBackup::not_needed;
		m_first_backup_written = true;
		return;
	}
	start_backup(indices, BackupReason::started_following, BackupFor::everything, {}, {});
}

void FollowerEngine::start_backup(const std::vector<std::size_t>& indices, BackupReason reason, BackupFor purpose, std::vector<Id> ids, std::vector<ContentHash> hashes) {
	const auto ticket = m_host.back_up(indices, reason);
	if (!ticket) {
		backup_failed(purpose, purpose == BackupFor::everything ? indices.size() : ids.size());
		return;
	}
	m_backup = PendingBackup{*ticket, purpose, std::move(ids), std::move(hashes)};
}

bool FollowerEngine::already_saved(const SavedContent& content) const {
	return std::any_of(m_saved_content.begin(), m_saved_content.end(), [this, &content](const auto& item) { return item.first + kTrustedBackups > m_backups_written && item.second == content; });
}

void FollowerEngine::remember_saved(SavedContent content) {
	if (already_saved(content)) return;
	if (m_saved_content.size() >= 2000) m_saved_content.pop_front();
	m_saved_content.emplace_back(m_backups_written, std::move(content));
}

bool FollowerEngine::backup_finished() {
	const BackupProgress progress = m_host.backup_progress(m_backup->ticket);
	if (progress == BackupProgress::writing) return false;
	const PendingBackup backup = std::move(*m_backup);
	m_backup.reset();
	if (progress == BackupProgress::written) backup_written(backup);
	else backup_failed(backup.purpose, backup.purpose == BackupFor::everything ? m_host.count() : backup.ids.size());
	return true;
}

void FollowerEngine::backup_written(const PendingBackup& backup) {
	m_backup_failing = false;
	++m_backups_written;
	if (backup.purpose == BackupFor::everything) {
		m_first_backup = FirstBackup::not_needed;
		m_first_backup_written = true;
		return;
	}
	if (backup.purpose == BackupFor::takeovers) {
		for (const SavedContent& content : backup.contents) remember_saved(content);
		bool changed_meanwhile = false;
		for (Takeover& item : m_takeovers) {
			if (!contains(backup.ids, item.id)) continue;
			if (std::find(backup.contents.begin(), backup.contents.end(), SavedContent{Id(), item.name, item.local_hash}) != backup.contents.end()) {
				item.saved = true;
				continue;
			}
			item.dropped = true;
			changed_meanwhile = true;
		}
		if (!changed_meanwhile) return;
		m_takeovers.erase(std::remove_if(m_takeovers.begin(), m_takeovers.end(), [](const Takeover& item) { return item.dropped; }), m_takeovers.end());
		request_pass();
		return;
	}
	for (std::size_t i = 0; i < backup.ids.size(); ++i) {
		if (i < backup.hashes.size()) remember_saved(SavedContent{backup.ids[i], std::string(), backup.hashes[i]});
		if (std::find(m_delete_queue.begin(), m_delete_queue.end(), backup.ids[i]) != m_delete_queue.end()) add_once(m_saved_deletions, backup.ids[i]);
	}
}

void FollowerEngine::backup_failed(BackupFor purpose, std::size_t count) {
	m_retry_wanted = true;
	const bool first_failure = !m_backup_failing;
	m_backup_failing = true;
	const std::string number = std::to_string(count);
	if (purpose == BackupFor::everything) {
		m_first_backup = FirstBackup::failed;
		if (first_failure) note("the backup of this PC's playlists could not be saved, so nothing is changed here yet; trying again in 30 seconds");
		return;
	}
	if (purpose == BackupFor::resets) {
		m_resets.clear();
		if (first_failure) note("the backup of " + number + (count == 1 ? " mirror" : " mirrors") + " could not be saved, so " + (count == 1 ? "it was" : "they were") + " not made " + (count == 1 ? "an exact copy" : "exact copies") + " of the leader's playlists");
		return;
	}
	if (purpose == BackupFor::takeovers) {
		m_takeovers.erase(std::remove_if(m_takeovers.begin(), m_takeovers.end(), [](const Takeover& item) { return !item.saved; }), m_takeovers.end());
		if (first_failure) note("the backup of " + number + (count == 1 ? " playlist" : " playlists") + " could not be saved, so " + (count == 1 ? "it is" : "they are") + " not taken over as " + (count == 1 ? "a mirror" : "mirrors") + " yet; trying again in 30 seconds");
		return;
	}
	std::deque<Id> kept;
	for (const Id& id : m_delete_queue) {
		if (contains(m_saved_deletions, id)) kept.push_back(id);
		else add_once(m_approved_deletions, id);
	}
	m_delete_queue = std::move(kept);
	if (first_failure) note("the backup of " + number + (count == 1 ? " mirror" : " mirrors") + " the leader deleted could not be saved, so " + (count == 1 ? "it is" : "they are") + " kept for now; trying again in 30 seconds");
}

bool FollowerEngine::step() {
	m_last_step = "nothing";
	if (m_backup && !backup_finished()) return false;
	if (m_first_backup == FirstBackup::needed) {
		if (record_step()) {
			m_last_step = "noting what a mirror holds";
		} else {
			m_last_step = "saving a backup of every playlist";
			first_backup_step();
		}
	} else if (m_first_backup == FirstBackup::failed) {
	} else if (m_arrived) {
		m_last_step = "comparing a mirror with what arrived";
		try {
			apply_step();
		} catch (...) {
			drop_failed_arrival();
			throw;
		}
	} else if (m_edit_due && !m_edited.empty()) {
		m_last_step = "keeping a local edit";
		split_step();
	} else if (!m_unverified.empty()) {
		m_last_step = "checking a mirror";
		verify_step();
	} else if (m_phase != Phase::idle) {
		m_last_step = "going through the playlist list";
		try {
			pass_step();
		} catch (...) {
			skip_failed_pass_step();
			throw;
		}
	} else if (!m_takeovers.empty()) {
		m_last_step = "taking over a playlist as a mirror";
		const std::size_t before = m_takeovers.size();
		try {
			takeover_step();
		} catch (...) {
			if (m_takeovers.size() == before && !m_takeovers.empty()) {
				note("taking over \"" + m_takeovers.front().name + "\" failed; it is tried again at the next pass");
				m_takeovers.erase(m_takeovers.begin());
			}
			throw;
		}
	} else if (!m_resets.empty()) {
		m_last_step = "making mirrors exact copies again";
		const std::size_t before = m_resets.size();
		try {
			reset_step();
		} catch (...) {
			if (m_resets.size() == before && !m_resets.empty()) m_resets.erase(m_resets.begin());
			throw;
		}
	} else if (m_pass_requested && m_connected && m_manifest) {
		m_pass_requested = false;
		clear_delete_queue();
		m_phase = Phase::normalize;
	} else if (!m_delete_queue.empty()) {
		m_last_step = "deleting a mirror";
		const std::size_t before = m_delete_queue.size();
		try {
			delete_step();
		} catch (...) {
			if (m_delete_queue.size() == before && !m_delete_queue.empty()) {
				erase_value(m_saved_deletions, m_delete_queue.front());
				m_delete_queue.pop_front();
			}
			throw;
		}
	}
	return has_work();
}

void FollowerEngine::skip_failed_pass_step() {
	if (m_phase == Phase::normalize) {
		m_cursor = 0;
		m_claimed.clear();
		m_new_clashes.clear();
		m_phase = Phase::entries;
		return;
	}
	if (m_phase == Phase::entries && m_manifest && m_cursor < m_manifest->entries.size()) {
		note("the playlist \"" + m_manifest->entries[m_cursor].name + "\" could not be checked; it is tried again at the next pass");
		++m_cursor;
		return;
	}
	m_phase = Phase::idle;
}

void FollowerEngine::drop_failed_arrival() {
	if (!m_arrived) return;
	const Id id = m_arrived->id;
	const bool prepared = m_arrived->prepared;
	m_arrived.reset();
	if (prepared) m_host.discard_prepared();
	std::string name;
	if (m_manifest) {
		const auto entry = std::find_if(m_manifest->entries.begin(), m_manifest->entries.end(), [&id](const ManifestEntry& item) { return item.id == id; });
		if (entry != m_manifest->entries.end()) name = entry->name;
	}
	note("the playlist \"" + name + "\" could not be updated here; it is tried again when the leader's playlists change");
}

bool FollowerEngine::has_work() const {
	if (m_backup) return m_host.backup_progress(m_backup->ticket) != BackupProgress::writing;
	if (m_first_backup == FirstBackup::needed) return true;
	if (m_first_backup == FirstBackup::failed) return false;
	return m_arrived.has_value() || (m_edit_due && !m_edited.empty()) || !m_unverified.empty() || m_phase != Phase::idle || !m_takeovers.empty() || !m_resets.empty() || (m_pass_requested && m_connected && m_manifest.has_value()) || !m_delete_queue.empty();
}

bool FollowerEngine::settled() const {
	return !m_backup && m_first_backup == FirstBackup::not_needed && !has_work() && !m_fetch_outstanding && m_fetch_queue.empty();
}

bool FollowerEngine::take_first_backup_written() {
	const bool written = m_first_backup_written;
	m_first_backup_written = false;
	return written;
}

std::optional<Id> FollowerEngine::take_fetch() {
	if (!m_connected || m_fetch_outstanding || m_arrived || m_fetch_queue.empty()) return std::nullopt;
	const Id id = m_fetch_queue.front();
	m_fetch_queue.pop_front();
	m_fetch_outstanding = id;
	return id;
}

bool FollowerEngine::take_edit_timer_wanted() {
	const bool wanted = m_edit_timer_wanted;
	m_edit_timer_wanted = false;
	return wanted;
}

bool FollowerEngine::take_retry_wanted() {
	const bool wanted = m_retry_wanted;
	m_retry_wanted = false;
	return wanted;
}

bool FollowerEngine::take_not_wanted_changed() {
	const bool changed = m_not_wanted_changed;
	m_not_wanted_changed = false;
	return changed;
}

SyncCounts FollowerEngine::take_counts() {
	const SyncCounts counts = m_counts;
	m_counts = SyncCounts();
	return counts;
}

std::vector<std::string> FollowerEngine::take_log() {
	std::vector<std::string> log;
	log.swap(m_log);
	return log;
}

}
