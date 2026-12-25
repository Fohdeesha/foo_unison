#include "core/follower_engine.h"

#include <algorithm>
#include <iterator>
#include <utility>

namespace unison {

namespace {

constexpr std::size_t kNamesInANote = 5;

template <typename T>
bool contains(const std::vector<T>& list, const T& value) {
	return std::find(list.begin(), list.end(), value) != list.end();
}

template <typename T>
void add_once(std::vector<T>& list, const T& value) {
	if (!contains(list, value)) list.push_back(value);
}

template <typename Value>
void give_new_id(std::map<Id, Value>& items, const Id& old_id, const Id& new_id) {
	auto item = items.extract(old_id);
	if (item.empty()) return;
	item.key() = new_id;
	items.insert(std::move(item));
}

std::string quoted(const std::vector<std::string>& names) {
	std::string text;
	for (std::size_t i = 0; i < names.size() && i < kNamesInANote; ++i) text += (i == 0 ? "\"" : ", \"") + names[i] + "\"";
	if (names.size() > kNamesInANote) text += " and " + std::to_string(names.size() - kNamesInANote) + " more";
	return text;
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
	forget_rows();
	if (other_main) {
		forget_list();
		m_unverified.clear();
		m_touched.clear();
		m_edited.clear();
		m_split_later.clear();
		m_fetch_queue.clear();
		m_fetch_outstanding.reset();
		m_arrived.reset();
		m_shown.clear();
		m_past.clear();
		m_undone_or_redone.clear();
		m_failed_updates.clear();
		m_asked_names.clear();
		m_kept_before_deleting.clear();
		m_copied.clear();
		m_host.discard_prepared();
		clear_delete_queue();
		m_pending_deletions.clear();
		m_approved_deletions.clear();
		m_clashes.clear();
		m_compared.clear();
		m_takeovers.clear();
		m_resets.clear();
		m_saved_resets.clear();
		m_wanted_again.clear();
		m_hold = false;
	}
	if (m_connected) request_pass();
}

void FollowerEngine::require_first_backup() {
	if (!m_backup || m_backup->purpose != BackupFor::everything) m_first_backup = FirstBackup::needed;
	m_recorded = 0;
}

bool FollowerEngine::is_mirror(const LocalPlaylist& playlist) const {
	return playlist.tag && playlist.tag->main_id == m_settings.main_id && !m_settings.main_id.is_zero();
}

bool FollowerEngine::ignored(std::string_view name) const {
	return m_ignore.contains(m_platform, name);
}

bool FollowerEngine::free_for(const LocalPlaylist& playlist, std::string_view name) const {
	return playlist.name == name && !is_mirror(playlist) && !playlist.locked && !playlist.autoplaylist;
}

bool FollowerEngine::changeable(const LocalPlaylist& playlist) const {
	return is_mirror(playlist) && !playlist.locked && !ignored(playlist.name);
}

bool FollowerEngine::revertible(const LocalPlaylist& playlist) const {
	return changeable(playlist) && !playlist.tag->local.empty();
}

bool FollowerEngine::not_wanted_contains(const Id& id) const {
	return std::any_of(m_not_wanted.begin(), m_not_wanted.end(), [&id](const NotWanted& item) { return item.id == id; });
}

bool FollowerEngine::waiting_for_an_answer(const Id& id) const {
	return contains(m_approved_deletions, id) || std::any_of(m_pending_deletions.begin(), m_pending_deletions.end(), [&id](const PendingDeletion& item) { return item.id == id; });
}

const ManifestEntry* FollowerEngine::listed(const Id& id) const {
	const auto found = m_listed.find(id);
	return found == m_listed.end() ? nullptr : &m_manifest->entries[found->second];
}

bool FollowerEngine::behind(const MirrorTag& tag, const ManifestEntry& entry) const {
	return tag.applied_hash != entry.hash || tag.needs_content || tag.refresh;
}

void FollowerEngine::forget_list() {
	m_manifest.reset();
	m_listed.clear();
	m_pairs.clear();
	m_phase = Phase::idle;
}

void FollowerEngine::forget_rows() {
	m_rows_known = false;
	m_own_content.clear();
}

void FollowerEngine::read_rows() {
	m_rows.clear();
	const std::size_t count = m_host.count();
	for (std::size_t index = 0; index < count; ++index) {
		const LocalPlaylist info = m_host.describe(index);
		if (!is_mirror(info)) continue;
		const bool right_name = info.name == info.tag->applied_name;
		const auto [row, added] = m_rows.try_emplace(info.tag->playlist_id, Row{index, right_name});
		if (!added && right_name && !row->second.right_name) row->second = Row{index, true};
	}
	m_rows_known = true;
}

std::optional<FollowerEngine::Found> FollowerEngine::find_mirror(const Id& id) {
	for (const bool again : {true, false}) {
		if (!m_rows_known) read_rows();
		const auto row = m_rows.find(id);
		if (row == m_rows.end()) return std::nullopt;
		if (row->second.index < m_host.count()) {
			LocalPlaylist info = m_host.describe(row->second.index);
			if (is_mirror(info) && info.tag->playlist_id == id) return Found{row->second.index, std::move(info)};
		}
		forget_rows();
		if (!again) break;
	}
	return std::nullopt;
}

FollowerEngine::OwnContent FollowerEngine::own_content(std::size_t index) {
	const auto known = m_own_content.find(index);
	if (known != m_own_content.end()) return known->second;
	const std::vector<Entry> entries = m_host.entries(index);
	const OwnContent content{content_hash(m_platform, entries), entries.size()};
	m_own_content.emplace(index, content);
	return content;
}

bool FollowerEngine::read_tracks(const Found& found, std::vector<Entry>& entries) {
	try {
		entries = m_host.entries(found.index);
	} catch (...) {
		if (!contains(m_unreadable, found.info.name)) {
			m_unreadable.push_back(found.info.name);
			note("\"" + found.info.name + "\" could not be read, so it is left as it is for now");
		}
		m_retry_wanted = true;
		return false;
	}
	std::erase(m_unreadable, found.info.name);
	return true;
}

bool FollowerEngine::partner_of_another(const ManifestEntry& entry, const ContentHash& hash) const {
	return std::any_of(m_manifest->entries.begin(), m_manifest->entries.end(), [&](const ManifestEntry& other) { return other.id != entry.id && other.name == entry.name && other.hash == hash; });
}

std::vector<FollowerEngine::Orphan> FollowerEngine::orphans() {
	if (!m_rows_known) read_rows();
	std::vector<std::pair<std::size_t, Id>> unlisted;
	for (const auto& [id, row] : m_rows) {
		if (!listed(id)) unlisted.emplace_back(row.index, id);
	}
	std::sort(unlisted.begin(), unlisted.end());
	std::vector<Orphan> result;
	for (const auto& item : unlisted) {
		const auto found = find_mirror(item.second);
		if (!found) continue;
		const MirrorTag& tag = *found->info.tag;
		result.push_back(Orphan{tag.playlist_id, tag.applied_name, tag.applied_hash, !tag.needs_content, waiting_for_an_answer(tag.playlist_id)});
	}
	return result;
}

std::vector<FollowerEngine::Orphan>::iterator FollowerEngine::find_orphan(std::vector<Orphan>& orphans, const ManifestEntry& entry) const {
	const auto exact = std::find_if(orphans.begin(), orphans.end(), [&entry](const Orphan& item) { return item.name == entry.name && item.complete && item.hash == entry.hash; });
	if (exact != orphans.end()) return exact;
	return std::find_if(orphans.begin(), orphans.end(), [this, &entry](const Orphan& item) { return item.name == entry.name && !item.waiting && !partner_of_another(entry, item.hash); });
}

std::optional<FollowerEngine::Candidate> FollowerEngine::find_candidate(const ManifestEntry& entry) {
	std::vector<ContentHash> claimed;
	for (const Claim& claim : m_claimed) {
		if (claim.name == entry.name) claimed.push_back(claim.hash);
	}
	std::vector<Candidate> free;
	const std::size_t count = m_host.count();
	for (std::size_t index = 0; index < count; ++index) {
		if (!free_for(m_host.describe(index), entry.name)) continue;
		const OwnContent content = own_content(index);
		const auto claim = std::find(claimed.begin(), claimed.end(), content.hash);
		if (claim != claimed.end()) claimed.erase(claim);
		else free.push_back(Candidate{index, content});
	}
	if (free.empty()) return std::nullopt;
	const auto holding = [&free](const ContentHash& hash) { return std::find_if(free.begin(), free.end(), [&hash](const Candidate& item) { return item.content.hash == hash; }); };
	const auto exact = holding(entry.hash);
	if (exact != free.end()) return *exact;
	const auto asked = std::find_if(m_clashes.begin(), m_clashes.end(), [&entry](const Clash& clash) { return clash.id == entry.id; });
	const auto same = asked == m_clashes.end() ? free.end() : holding(asked->local_hash);
	if (same != free.end()) return *same;
	const auto spare = std::find_if(free.begin(), free.end(), [this, &entry](const Candidate& item) { return !partner_of_another(entry, item.content.hash); });
	return spare != free.end() ? *spare : free.front();
}

std::optional<std::size_t> FollowerEngine::find_by_content(const std::string& name, const ContentHash& hash) {
	const std::size_t count = m_host.count();
	for (std::size_t index = 0; index < count; ++index) {
		if (free_for(m_host.describe(index), name) && content_hash(m_platform, m_host.entries(index)) == hash) return index;
	}
	return std::nullopt;
}

std::optional<std::size_t> FollowerEngine::row_of(const Clash& clash) {
	if (const auto same = find_by_content(clash.name, clash.local_hash)) return same;
	std::optional<std::size_t> only;
	const std::size_t count = m_host.count();
	for (std::size_t index = 0; index < count; ++index) {
		if (!free_for(m_host.describe(index), clash.name)) continue;
		if (only) return std::nullopt;
		only = index;
	}
	return only;
}

std::optional<std::size_t> FollowerEngine::row_of_waiting(const Id& id) {
	const auto clash = std::find_if(m_clashes.begin(), m_clashes.end(), [&id](const Clash& item) { return item.id == id; });
	return clash == m_clashes.end() ? std::nullopt : row_of(*clash);
}

bool FollowerEngine::takeover_pending(const Id& id) const {
	return std::any_of(m_takeovers.begin(), m_takeovers.end(), [&id](const Takeover& item) { return item.id == id; });
}

std::size_t FollowerEngine::answers_waiting() const {
	if (m_manifest) return 0;
	return static_cast<std::size_t>(std::count_if(m_takeovers.begin(), m_takeovers.end(), [](const Takeover& item) { return !item.counted; }));
}

std::vector<Answer> FollowerEngine::answers() const {
	std::vector<Answer> given;
	for (const Takeover& item : m_takeovers) {
		if (!item.counted) given.push_back(Answer{item.id, item.name, item.local_hash});
	}
	for (const Id& id : m_approved_deletions) given.push_back(Answer{id, {}, std::nullopt});
	return given;
}

void FollowerEngine::open_answers(const std::vector<Answer>& given) {
	for (const Answer& answer : given) {
		if (answer.replaces) await_takeover(answer.id, answer.name, *answer.replaces);
		else add_once(m_approved_deletions, answer.id);
	}
}

void FollowerEngine::await_takeover(const Id& id, const std::string& name, const ContentHash& local_hash) {
	Takeover item;
	item.id = id;
	item.name = name;
	item.local_hash = local_hash;
	item.fetch = true;
	m_takeovers.push_back(std::move(item));
}

std::vector<std::string> FollowerEngine::all_names() {
	std::vector<std::string> names;
	const std::size_t count = m_host.count();
	names.reserve(count);
	for (std::size_t index = 0; index < count; ++index) names.push_back(m_host.describe(index).name);
	return names;
}

std::size_t FollowerEngine::mirror_count() {
	if (!m_rows_known) read_rows();
	return m_rows.size();
}

bool FollowerEngine::waiting_as_clash(std::size_t index, const LocalPlaylist& playlist) {
	if (playlist.locked || playlist.autoplaylist) return false;
	const auto named = [&playlist](const Clash& clash) { return clash.name == playlist.name; };
	const std::size_t clashes = static_cast<std::size_t>(std::count_if(m_clashes.begin(), m_clashes.end(), named));
	if (clashes == 0) return false;
	std::size_t candidates = 0;
	const std::size_t count = m_host.count();
	for (std::size_t other = 0; other < count; ++other) {
		if (free_for(m_host.describe(other), playlist.name)) ++candidates;
	}
	if (candidates <= clashes) return true;
	const ContentHash hash = own_content(index).hash;
	return std::any_of(m_clashes.begin(), m_clashes.end(), [&](const Clash& clash) { return named(clash) && clash.local_hash == hash; });
}

MirrorStatus FollowerEngine::status_of(std::size_t index, const LocalPlaylist& playlist) {
	if (!is_mirror(playlist)) return waiting_as_clash(index, playlist) ? MirrorStatus::clash : MirrorStatus::own;
	const MirrorTag& tag = *playlist.tag;
	const Id& id = tag.playlist_id;
	if (std::any_of(m_pending_deletions.begin(), m_pending_deletions.end(), [&id](const PendingDeletion& item) { return item.id == id; })) return MirrorStatus::deleted_on_leader;
	if (playlist.locked) return MirrorStatus::locked;
	if (std::any_of(m_left_alone.begin(), m_left_alone.end(), [&id](const auto& item) { return item.first == id; })) return MirrorStatus::left_alone;
	if (ignored(playlist.name)) return MirrorStatus::never_sync;
	if (!m_connected) return MirrorStatus::offline;
	if (const ManifestEntry* const entry = listed(id)) {
		if (entry->flags & kEntryHeld) return MirrorStatus::leader_holds;
		if (ignored(entry->name)) return MirrorStatus::never_sync;
		if (behind(tag, *entry) || tag.reset) return failed_before(*entry) ? MirrorStatus::update_failed : MirrorStatus::updating;
	}
	return !tag.local.empty() && tag.shown() != tag.applied_hash ? MirrorStatus::edited : MirrorStatus::synced;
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

bool FollowerEngine::failed_before(const ManifestEntry& entry) const {
	const auto failed = m_failed_updates.find(entry.id);
	return failed != m_failed_updates.end() && failed->second == entry.hash;
}

void FollowerEngine::want_fetch(const Id& id) {
	if (m_fetch_outstanding && *m_fetch_outstanding == id && !m_comparing) return;
	if (m_arrived && m_arrived->id == id) return;
	if (std::find(m_fetch_queue.begin(), m_fetch_queue.end(), id) == m_fetch_queue.end()) m_fetch_queue.push_back(id);
}

void FollowerEngine::connected() {
	m_connected = true;
	m_left_alone.clear();
	m_split_times.clear();
	m_failed_updates.clear();
	m_unreadable.clear();
	m_compare_tried.clear();
	forget_list();
	m_fetch_outstanding.reset();
	m_comparing = false;
	m_fetch_queue.clear();
	m_say_skipped = true;
	verify_all();
}

void FollowerEngine::disconnected() {
	m_connected = false;
	m_fresh.clear();
	forget_list();
	m_pass_requested = false;
	m_fetch_outstanding.reset();
	m_comparing = false;
	m_fetch_queue.clear();
	clear_delete_queue();
	m_new_clashes.clear();
}

void FollowerEngine::manifest_received(Manifest manifest) {
	forget_list();
	m_manifest = std::move(manifest);
	for (std::size_t i = 0; i < m_manifest->entries.size(); ++i) m_listed.emplace(m_manifest->entries[i].id, i);
	m_compare_tried.clear();
	clear_delete_queue();
	request_pass();
}

void FollowerEngine::playlist_received(const Id& id, const ContentHash& hash, std::vector<Entry> entries) {
	if (!m_fetch_outstanding || *m_fetch_outstanding != id) return;
	m_fetch_outstanding.reset();
	const bool stored_otherwise = store_as_saved(entries);
	const bool for_comparison = m_comparing;
	m_comparing = false;
	if (for_comparison) {
		compare(id, hash, entries);
		return;
	}
	Arrived arrived;
	arrived.id = id;
	arrived.hash = hash;
	arrived.entries = std::move(entries);
	arrived.stored_otherwise = stored_otherwise;
	m_host.discard_prepared();
	m_arrived = std::move(arrived);
}

void FollowerEngine::playlist_gone(const Id& id) {
	if (!m_fetch_outstanding || *m_fetch_outstanding != id) return;
	m_fetch_outstanding.reset();
	m_comparing = false;
}

void FollowerEngine::compare(const Id& id, const ContentHash& hash, const std::vector<Entry>& leaders) {
	const auto clash = std::find_if(m_clashes.begin(), m_clashes.end(), [&id](const Clash& item) { return item.id == id; });
	if (clash == m_clashes.end()) return;
	const auto row = row_of(*clash);
	if (!row) return;
	const std::vector<Entry> own = m_host.entries(*row);
	std::vector<std::uint64_t> here = entry_keys(own);
	std::vector<std::uint64_t> there = entry_keys(leaders);
	std::sort(here.begin(), here.end());
	std::sort(there.begin(), there.end());
	std::vector<std::uint64_t> both;
	std::set_intersection(here.begin(), here.end(), there.begin(), there.end(), std::back_inserter(both));
	m_compared[id] = Compared{hash, content_hash(m_platform, own), here.size() - both.size(), there.size() - both.size()};
	fill_in(*clash);
}

void FollowerEngine::fill_in(Clash& clash) const {
	const auto known = m_compared.find(clash.id);
	if (known == m_compared.end() || known->second.main_hash != clash.main_hash || known->second.local_hash != clash.local_hash) return;
	clash.compared = true;
	clash.only_here = known->second.only_here;
	clash.only_on_leader = known->second.only_on_leader;
}

void FollowerEngine::playlists_changed() {
	forget_rows();
	request_pass();
}

void FollowerEngine::mirror_touched(const Id& playlist_id) {
	add_once(m_edited, playlist_id);
	m_edit_due = false;
	m_edit_timer_wanted = true;
	m_quiet = false;
}

void FollowerEngine::playlist_edited(std::size_t index, EditBy by) {
	if (index >= m_host.count()) return;
	const LocalPlaylist info = m_host.describe(index);
	if (is_mirror(info)) {
		const Id& id = info.tag->playlist_id;
		if (by == EditBy::undo_or_redo) add_once(m_undone_or_redone, id);
		else std::erase(m_undone_or_redone, id);
		add_once(m_touched, id);
		mirror_touched(id);
		return;
	}
	m_own_content.erase(index);
	if (!waits_under(info.name)) return;
	m_own_edited = true;
	m_edit_timer_wanted = true;
}

bool FollowerEngine::waits_under(const std::string& name) const {
	const auto named = [&name](const auto& item) { return item.name == name; };
	return std::any_of(m_clashes.begin(), m_clashes.end(), named) || std::any_of(m_new_clashes.begin(), m_new_clashes.end(), named) || std::any_of(m_takeovers.begin(), m_takeovers.end(), named);
}

void FollowerEngine::playlist_renamed(std::size_t index) {
	if (index >= m_host.count()) return;
	forget_rows();
	const LocalPlaylist info = m_host.describe(index);
	if (is_mirror(info)) mirror_touched(info.tag->playlist_id);
	else request_pass();
}

void FollowerEngine::playlists_removing(const std::vector<std::size_t>& indices) {
	std::vector<std::string> names;
	for (const std::size_t index : indices) {
		if (index >= m_host.count()) continue;
		const LocalPlaylist info = m_host.describe(index);
		if (!is_mirror(info)) continue;
		const Id id = info.tag->playlist_id;
		const bool remember = !m_settings.deleted_mirrors_return && !waiting_for_an_answer(id) && !not_wanted_contains(id);
		forget_mirror(id);
		if (!remember) continue;
		m_not_wanted.push_back(NotWanted{id, info.tag->applied_name, m_settings.main_id});
		m_not_wanted_changed = true;
		names.push_back(info.tag->applied_name);
	}
	if (!names.empty()) note(quoted(names) + (names.size() == 1 ? " was deleted here, so it is" : " were deleted here, so they are") + " not mirrored any more; Decisions > Mirror again brings " + (names.size() == 1 ? "it" : "them") + " back");
}

void FollowerEngine::forget_mirror(const Id& id) {
	std::erase(m_touched, id);
	std::erase(m_edited, id);
	std::erase(m_unverified, id);
	std::erase(m_split_later, id);
	std::erase(m_undone_or_redone, id);
	std::erase(m_resets, id);
	std::erase(m_fresh, id);
	std::erase(m_locked_noted, id);
	std::erase(m_kept_before_deleting, id);
	std::erase(m_wanted_again, id);
	std::erase(m_fetch_queue, id);
	std::erase_if(m_left_alone, [&id](const auto& item) { return item.first == id; });
	m_shown.erase(id);
	m_past.erase(id);
	m_copied.erase(id);
	m_split_times.erase(id);
	m_asked_names.erase(id);
	m_failed_updates.erase(id);
}

void FollowerEngine::edit_timer_fired() {
	m_quiet = true;
	if (!m_edited.empty()) m_edit_due = true;
	if (m_own_edited) request_pass();
	m_own_edited = false;
}

void FollowerEngine::retry_timer_fired() {
	if (m_first_backup == FirstBackup::failed) m_first_backup = FirstBackup::needed;
	for (const Id& id : m_split_later) add_once(m_edited, id);
	m_split_later.clear();
	m_edit_due = !m_edited.empty();
	m_waiting_to_retry = false;
	request_pass();
}

void FollowerEngine::verify_all() {
	forget_rows();
	const std::size_t count = m_host.count();
	for (std::size_t index = 0; index < count; ++index) {
		const LocalPlaylist info = m_host.describe(index);
		if (!is_mirror(info)) continue;
		add_once(m_unverified, info.tag->playlist_id);
		if (info.tag->reset) add_once(m_resets, info.tag->playlist_id);
	}
	request_pass();
}

void FollowerEngine::keep_waiting_edits() {
	const std::vector<Id> waiting = std::move(m_edited);
	m_edited.clear();
	m_touched.clear();
	if (m_first_backup != FirstBackup::not_needed) return;
	for (const Id& id : waiting) look_at_edit(id);
}

void FollowerEngine::look_at_edit(const Id& id) {
	const auto found = find_mirror(id);
	if (!found || !changeable(found->info) || leave_alone(*found)) return;
	MirrorTag tag = *found->info.tag;
	if (tag.needs_content || found->info.name != tag.applied_name) return;
	const std::vector<Entry> entries = m_host.entries(found->index);
	const ContentHash hash = content_hash(m_platform, entries);
	if (hash == tag.shown()) nothing_edited(*found, tag);
	else if (!keep_local_edit(*found, tag, entries, hash)) return;
	std::erase(m_edited, id);
}

void FollowerEngine::mirror_again(Id id) {
	const auto asked = std::find_if(m_not_wanted.begin(), m_not_wanted.end(), [&id](const NotWanted& item) { return item.id == id; });
	if (asked != m_not_wanted.end()) {
		const NotWanted wanted = *asked;
		std::erase_if(m_not_wanted, [&](const NotWanted& item) { return item.id == id || (m_manifest && item.name == wanted.name && item.main_id == wanted.main_id && !listed(item.id)); });
		m_not_wanted_changed = true;
	}
	add_once(m_wanted_again, id);
	request_pass();
}

std::vector<NotWanted> FollowerEngine::not_wanted_now() const {
	std::vector<NotWanted> shown;
	for (const NotWanted& item : m_not_wanted) {
		if (!item.main_id.is_zero() && item.main_id != m_settings.main_id) continue;
		if (!m_manifest || listed(item.id)) shown.push_back(item);
	}
	return shown;
}

bool FollowerEngine::resolve_clash(Id id, ClashChoice choice) {
	const auto asked = std::find_if(m_clashes.begin(), m_clashes.end(), [&id](const Clash& clash) { return clash.id == id; });
	if (asked == m_clashes.end()) return false;
	const Clash clash = *asked;
	m_clashes.erase(asked);
	std::erase_if(m_new_clashes, [&id](const Clash& item) { return item.id == id; });
	std::erase_if(m_takeovers, [&id](const Takeover& item) { return item.id == id; });
	request_pass();
	if (find_mirror(id)) return false;
	if (choice == ClashChoice::do_not_mirror) {
		if (!not_wanted_contains(id)) m_not_wanted.push_back(NotWanted{id, clash.name, m_settings.main_id});
		m_not_wanted_changed = true;
		return true;
	}
	const auto row = row_of(clash);
	if (!row) return false;
	if (choice == ClashChoice::keep_mine) {
		if (m_host.rename(*row, local_copy_name(clash.name, all_names()))) {
			forget_rows();
			return true;
		}
		refused("renaming", clash.name);
		return false;
	}
	await_takeover(id, clash.name, content_hash(m_platform, m_host.entries(*row)));
	return true;
}

void FollowerEngine::open_question(std::vector<PendingDeletion> waiting) {
	m_pending_deletions = std::move(waiting);
	m_hold = !m_pending_deletions.empty();
}

void FollowerEngine::set_question(std::vector<PendingDeletion> waiting) {
	if (m_pending_deletions != waiting) m_question_changed = true;
	open_question(std::move(waiting));
}

void FollowerEngine::resolve_deletions(bool delete_them, const std::vector<Id>& shown) {
	std::vector<PendingDeletion> still;
	for (const Id& id : shown) {
		if (listed(id)) continue;
		if (delete_them) {
			add_once(m_approved_deletions, id);
			continue;
		}
		const auto found = find_mirror(id);
		if (found && !release(*found)) still.push_back(PendingDeletion{id, found->info.tag->applied_name});
	}
	set_question(std::move(still));
	request_pass();
}

std::size_t FollowerEngine::detach(const std::vector<Id>& ids) {
	std::vector<std::string> names;
	bool can_come_back = false;
	for (const Id& id : ids) {
		const auto found = find_mirror(id);
		if (!found) continue;
		const bool gone_there = waiting_for_an_answer(id);
		if (!release(*found)) continue;
		names.push_back(found->info.name);
		if (gone_there) {
			std::vector<PendingDeletion> still = m_pending_deletions;
			std::erase_if(still, [&id](const PendingDeletion& item) { return item.id == id; });
			set_question(std::move(still));
			std::erase(m_approved_deletions, id);
			continue;
		}
		can_come_back = true;
		if (not_wanted_contains(id)) continue;
		m_not_wanted.push_back(NotWanted{id, found->info.tag->applied_name, m_settings.main_id});
		m_not_wanted_changed = true;
	}
	if (!names.empty()) {
		note(quoted(names) + (names.size() == 1 ? " is detached from the leader: it stays here as your own playlist" : " are detached from the leader: they stay here as your own playlists") + (can_come_back ? "; Decisions > Mirror again undoes that" : ""));
		request_pass();
	}
	return names.size();
}

bool FollowerEngine::release(const Found& found) {
	const Id id = found.info.tag->playlist_id;
	if (!m_host.set_tag(found.index, nullptr)) {
		refused("releasing", found.info.name);
		return false;
	}
	forget_rows();
	forget_mirror(id);
	return true;
}

FollowerEngine::State FollowerEngine::state_of(const MirrorTag& tag) {
	return State{tag.shown(), tag.refresh ? ContentHash() : tag.applied_hash, tag.local};
}

FollowerEngine::Past& FollowerEngine::past_up_to(const MirrorTag& tag) {
	Past& past = m_past[tag.playlist_id];
	if (past.states.empty()) past.states.emplace_back();
	past.states[past.now] = state_of(tag);
	return past;
}

FollowerEngine::Way FollowerEngine::way_of_edit(const Found& found) {
	if (!contains(m_undone_or_redone, found.info.tag->playlist_id)) return Way::by_hand;
	return m_host.redo_available(found.index) ? Way::back : Way::forward;
}

void FollowerEngine::remember_edit(const MirrorTag& before, const MirrorTag& after, Way way) {
	Past& past = past_up_to(before);
	++past.now;
	if (way == Way::by_hand) past.states.resize(past.now);
	past.states.insert(past.states.begin() + static_cast<std::ptrdiff_t>(past.now), state_of(after));
	if (past.states.size() <= kStatesRemembered) return;
	past.states.pop_front();
	--past.now;
}

void FollowerEngine::nothing_edited(const Found& found, const MirrorTag& tag) {
	const Way way = way_of_edit(found);
	std::erase(m_undone_or_redone, tag.playlist_id);
	Past& past = past_up_to(tag);
	const auto known = state_showing(past, tag.shown(), way);
	if (known) past.now = *known;
	else remember_edit(tag, tag, way);
}

std::optional<std::size_t> FollowerEngine::state_showing(const Past& past, const ContentHash& hash, Way way) {
	if (way == Way::by_hand) return std::nullopt;
	for (std::size_t away = 1; away < past.states.size(); ++away) {
		if (way == Way::back && past.now >= away && past.states[past.now - away].shown == hash) return past.now - away;
		if (past.now + away < past.states.size() && past.states[past.now + away].shown == hash) return past.now + away;
	}
	return std::nullopt;
}

bool FollowerEngine::keep_local_edit(const Found& found, MirrorTag& tag, const std::vector<Entry>& entries, const ContentHash& hash) {
	const Id id = tag.playlist_id;
	const auto shown = m_shown.find(id);
	if (shown == m_shown.end()) return false;
	std::vector<std::uint64_t> now = entry_keys(entries);
	MirrorTag kept = tag;
	const Way way = way_of_edit(found);
	const std::optional<std::size_t> known = state_showing(past_up_to(tag), hash, way);
	if (known) {
		const State& earlier = m_past[id].states[*known];
		kept.local = earlier.local;
		kept.refresh = kept.refresh || earlier.applied != tag.applied_hash;
	} else {
		const LocalEdit edit = compare_with_shown(shown->second, now, tag.local);
		if (!edit.any() || !allowed(edit, m_settings.rules)) return false;
		absorb(kept.local, edit, shown->second, now);
		if (kept.local.empty() && edit.cancels == 0 && !kept.refresh && hash != kept.applied_hash) {
			if (!m_settings.rules.keep_order) return false;
			kept.local.own_order = true;
			kept.refresh = true;
		}
		kept.refresh = kept.refresh || edit.cancels > 0;
	}
	if (hash == kept.applied_hash) kept.local.own_order = false;
	kept.shown_hash = hash;
	if (kept.local.empty() && hash == kept.applied_hash) kept.shown_hash.reset();
	if (!m_host.set_tag(found.index, &kept)) {
		refused("marking", found.info.name);
		return false;
	}
	if (known) m_past[id].now = *known;
	else remember_edit(tag, kept, way);
	tag = kept;
	shown->second = std::move(now);
	std::erase(m_undone_or_redone, id);
	if (kept.refresh) want_fetch(id);
	++m_counts.kept;
	return true;
}

bool FollowerEngine::leave_alone(const Found& found) {
	const Id& id = found.info.tag->playlist_id;
	if (std::any_of(m_left_alone.begin(), m_left_alone.end(), [&id](const auto& item) { return item.first == id; })) return true;
	if (!found.info.locked) {
		std::erase(m_locked_noted, id);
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
	const bool touched = std::erase(m_touched, tag.playlist_id) > 0;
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
			tag.reset = false;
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
		if (touched && !tag.needs_content) nothing_edited(found, tag);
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
		forget_rows();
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
	forget_rows();
	if (mark || forget) {
		if (!tag.needs_content) remember_edit(tag, tag, Way::by_hand);
		if (mark) {
			tag.needs_content = true;
			tag.split_hash = hash;
		}
		tag.local = LocalChanges();
		tag.shown_hash.reset();
		tag.refresh = false;
		tag.reset = false;
		if (!m_host.set_tag(found.index, &tag)) {
			refused("marking", found.info.name);
			return SplitResult::failed;
		}
		m_shown.erase(tag.playlist_id);
		std::erase(m_undone_or_redone, tag.playlist_id);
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

void FollowerEngine::prepare_more(Arrived& arrived) {
	m_last_step = "making tracks for a mirror";
	const std::size_t count = (std::min)(kPrepareChunk, arrived.planned.inserted.size() - arrived.prepared_count);
	std::vector<Entry> chunk;
	chunk.reserve(count);
	for (std::size_t i = 0; i < count; ++i) chunk.push_back(arrived.wanted()[arrived.planned.inserted[arrived.prepared_count + i]]);
	m_host.prepare(chunk);
	arrived.prepared_count += count;
}

void FollowerEngine::drop_arrival() {
	m_host.discard_prepared();
	m_arrived.reset();
}

void FollowerEngine::apply_step() {
	Arrived& arrived = *m_arrived;
	if (arrived.prepared && arrived.prepared_count < arrived.planned.inserted.size()) {
		prepare_more(arrived);
		return;
	}
	const auto found = find_mirror(arrived.id);
	if (!found || ignored(found->info.name) || leave_alone(*found)) {
		drop_arrival();
		return;
	}
	std::vector<Entry> current;
	ContentHash current_hash;
	std::vector<std::uint64_t> current_keys;
	const SplitResult split = ensure_split(*found, &current, &current_hash, &current_keys);
	if (split == SplitResult::failed || split == SplitResult::deferred) {
		drop_arrival();
		return;
	}
	if (split == SplitResult::split) {
		m_host.discard_prepared();
		arrived.prepared = false;
		arrived.prepared_count = 0;
		return;
	}
	MirrorTag tag = *m_host.describe(found->index).tag;
	if (arrived.leader_keys.size() != arrived.entries.size()) arrived.leader_keys = entry_keys(arrived.entries);
	LocalChanges local = tag.local;
	if (local.own_order && tag.refresh && follows_leader(current_keys, arrived.leader_keys, local)) local.own_order = false;
	const bool exact = local.empty();
	std::vector<Entry> target;
	std::vector<std::uint64_t> target_keys;
	if (!exact) target = merge_with_leader(current, current_keys, arrived.entries, arrived.leader_keys, local, &target_keys);
	TrackChange change = plan_change(current, current_keys, exact ? arrived.entries : target, exact ? arrived.leader_keys : target_keys);
	if (change.none()) {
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
		m_failed_updates.erase(tag.playlist_id);
		drop_arrival();
		return;
	}
	const bool same_plan = arrived.prepared && arrived.planned == change && arrived.exact == exact && (exact || arrived.target == target);
	if (!same_plan) {
		m_host.discard_prepared();
		arrived.prepared = true;
		arrived.planned = std::move(change);
		arrived.prepared_count = 0;
		arrived.exact = exact;
		arrived.target = std::move(target);
		arrived.target_keys = std::move(target_keys);
		arrived.local = local;
	}
	if (arrived.prepared_count < arrived.planned.inserted.size()) {
		prepare_more(arrived);
		if (arrived.prepared_count < arrived.planned.inserted.size() || arrived.planned.inserted.size() > kPrepareChunk) return;
	}
	m_last_step = "replacing tracks in a mirror";
	const MirrorTag before = tag;
	tag.needs_content = true;
	tag.split_hash.reset();
	if (!m_host.set_tag(found->index, &tag)) {
		refused("marking", found->info.name);
		drop_arrival();
		return;
	}
	m_shown[tag.playlist_id] = arrived.exact ? arrived.leader_keys : arrived.target_keys;
	const ReplaceResult replaced = m_host.change_tracks(found->index, arrived.planned);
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
		drop_arrival();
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
	if (contains(m_fresh, arrived.id)) std::erase(m_fresh, arrived.id);
	else ++m_counts.updated;
	m_failed_updates.erase(tag.playlist_id);
	drop_arrival();
}

void FollowerEngine::normalize() {
	m_unsaved_pairings.clear();
	const std::size_t count = m_host.count();
	std::map<Id, std::vector<std::size_t>> holders;
	for (std::size_t index = 0; index < count; ++index) {
		const LocalPlaylist info = m_host.describe(index);
		if (!is_mirror(info)) continue;
		holders[info.tag->playlist_id].push_back(index);
	}
	for (const auto& holder : holders) {
		const Id& id = holder.first;
		const std::vector<std::size_t>& indices = holder.second;
		if (not_wanted_contains(id)) {
			std::erase_if(m_not_wanted, [&id](const NotWanted& item) { return item.id == id; });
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
		forget_rows();
	}
}

bool FollowerEngine::pairings_saved() {
	m_pairs.clear();
	std::vector<Orphan> left = orphans();
	std::vector<std::size_t> rows;
	std::vector<Id> ids;
	std::vector<ContentHash> hashes;
	for (const ManifestEntry& entry : m_manifest->entries) {
		if (left.empty()) break;
		if ((entry.flags & kEntryHeld) || ignored(entry.name) || not_wanted_contains(entry.id) || find_mirror(entry.id)) continue;
		const auto orphan = find_orphan(left, entry);
		if (orphan == left.end()) continue;
		const Orphan chosen = *orphan;
		left.erase(orphan);
		m_pairs.emplace(entry.id, chosen.id);
		if ((chosen.complete && chosen.hash == entry.hash) || contains(m_unsaved_pairings, chosen.id)) continue;
		const auto found = find_mirror(chosen.id);
		std::vector<Entry> entries;
		if (!found || !read_tracks(*found, entries)) {
			m_unsaved_pairings.push_back(chosen.id);
			continue;
		}
		const ContentHash hash = content_hash(m_platform, entries);
		if (already_saved(SavedContent{chosen.id, std::string(), hash})) continue;
		rows.push_back(found->index);
		ids.push_back(chosen.id);
		hashes.push_back(hash);
	}
	if (rows.empty()) return true;
	m_last_step = "saving a backup of mirrors before they take over other playlists of their name";
	start_backup(rows, BackupReason::deleting_mirrors, BackupFor::pairings, std::move(ids), std::move(hashes));
	return false;
}

bool FollowerEngine::entry_step(const ManifestEntry& entry) {
	if (entry.flags & kEntryNotShared) {
		const auto mirror = find_mirror(entry.id);
		if (mirror && release(*mirror)) note("\"" + mirror->info.name + "\" is not shared by the leader any more; it stays here as your own playlist");
		return true;
	}
	if (not_wanted_contains(entry.id)) {
		for (NotWanted& item : m_not_wanted) {
			if (item.id != entry.id) continue;
			const NotWanted before = item;
			if (item.main_id.is_zero()) item.main_id = m_settings.main_id;
			if (!(entry.flags & kEntryHeld)) item.name = entry.name;
			if (item != before) m_not_wanted_changed = true;
		}
		return true;
	}
	if (ignored(entry.name) || (entry.flags & kEntryHeld)) return true;
	if (const auto mirror = find_mirror(entry.id)) {
		if (ignored(mirror->info.name)) return true;
		if (leave_alone(*mirror)) return true;
		MirrorTag tag = *mirror->info.tag;
		if (mirror->info.name != tag.applied_name) return ensure_split(*mirror) == SplitResult::failed;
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
		if (!behind(tag, entry)) {
			if (m_shown.count(entry.id) == 0) add_once(m_unverified, entry.id);
		} else if (!failed_before(entry)) {
			want_fetch(entry.id);
		}
		return true;
	}
	if (const auto pair = m_pairs.extract(entry.id)) {
		const Id old_id = pair.mapped();
		if (contains(m_unsaved_pairings, old_id)) return true;
		const auto found = find_mirror(old_id);
		if (!found) return false;
		MirrorTag tag = *found->info.tag;
		tag.playlist_id = entry.id;
		if (!m_host.set_tag(found->index, &tag)) {
			refused("marking", found->info.name);
			return true;
		}
		forget_rows();
		for (std::vector<Id>* list : {&m_touched, &m_edited, &m_undone_or_redone, &m_split_later, &m_unverified, &m_resets}) std::replace(list->begin(), list->end(), old_id, entry.id);
		give_new_id(m_shown, old_id, entry.id);
		give_new_id(m_past, old_id, entry.id);
		++m_counts.repaired;
		return false;
	}
	for (NotWanted& item : m_not_wanted) {
		if (item.name != entry.name || listed(item.id) || contains(m_wanted_again, entry.id)) continue;
		if (!item.main_id.is_zero() && item.main_id != m_settings.main_id) continue;
		item.id = entry.id;
		item.main_id = m_settings.main_id;
		m_not_wanted_changed = true;
		note("\"" + entry.name + "\" of the leader is not mirrored here, because a playlist of that name was deleted here before; Decisions > Mirror again brings it back");
		return true;
	}
	if (takeover_pending(entry.id)) {
		const auto pending = std::find_if(m_takeovers.begin(), m_takeovers.end(), [&entry](const Takeover& item) { return item.id == entry.id; });
		m_claimed.push_back(Claim{entry.name, pending->local_hash});
		return true;
	}
	const auto candidate = find_candidate(entry);
	if (!candidate) {
		const auto created = m_host.create(entry.name, m_host.count());
		forget_rows();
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
			forget_rows();
			return true;
		}
		++m_counts.created;
		m_shown[entry.id].clear();
		if (tag.applied_hash != entry.hash) {
			add_once(m_fresh, entry.id);
			want_fetch(entry.id);
		}
		return true;
	}
	const OwnContent& own = candidate->content;
	m_claimed.push_back(Claim{entry.name, own.hash});
	if (own.hash == entry.hash || own.entries == 0) {
		Takeover item;
		item.id = entry.id;
		item.name = entry.name;
		item.local_hash = own.hash;
		item.fetch = own.hash != entry.hash;
		item.counted = true;
		m_takeovers.push_back(std::move(item));
		return true;
	}
	Clash clash;
	clash.id = entry.id;
	clash.name = entry.name;
	clash.main_entries = entry.entry_count;
	clash.main_hash = entry.hash;
	clash.local_entries = own.entries;
	clash.local_hash = own.hash;
	fill_in(clash);
	m_new_clashes.push_back(std::move(clash));
	return true;
}

void FollowerEngine::plan_deletions() {
	std::vector<PendingDeletion> missing;
	std::size_t mirrors = m_takeovers.size();
	const std::size_t count = m_host.count();
	for (std::size_t index = 0; index < count; ++index) {
		const LocalPlaylist info = m_host.describe(index);
		if (!is_mirror(info)) continue;
		++mirrors;
		const Id& id = info.tag->playlist_id;
		if (!ignored(info.name) && !listed(id) && !contains(m_unsaved_pairings, id)) missing.push_back(PendingDeletion{id, info.tag->applied_name});
	}
	m_clashes = std::move(m_new_clashes);
	m_new_clashes.clear();
	clear_delete_queue();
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
	const bool ask = !unanswered.empty() && (m_hold || deletions_need_a_question(unanswered.size(), mirrors));
	if (!ask) {
		for (const PendingDeletion& item : unanswered) m_delete_queue.push_back(item.id);
		unanswered.clear();
	}
	set_question(std::move(unanswered));
	if (m_delete_queue.empty() && m_takeovers.empty() && m_unsaved_pairings.empty()) m_backup_failing = false;
	note_skipped();
}

void FollowerEngine::note_skipped() {
	if (!m_say_skipped) return;
	m_say_skipped = false;
	std::vector<std::string> by_name;
	std::vector<std::string> by_leader;
	for (const ManifestEntry& entry : m_manifest->entries) {
		if (entry.flags & kEntryNotShared) continue;
		if (ignored(entry.name)) by_name.push_back(entry.name);
		else if (entry.flags & kEntryHeld) by_leader.push_back(entry.name);
	}
	if (!by_name.empty()) note("not mirrored, because this PC's never-sync list names " + std::string(by_name.size() == 1 ? "it: " : "them: ") + quoted(by_name));
	if (!by_leader.empty()) note("not mirrored for now, because the leader cannot send " + std::string(by_leader.size() == 1 ? "it: " : "them: ") + quoted(by_leader));
}

void FollowerEngine::clear_delete_queue() {
	m_delete_queue.clear();
	m_saved_deletions.clear();
}

void FollowerEngine::save_deletions() {
	std::vector<std::size_t> indices;
	std::vector<Id> ids;
	std::vector<ContentHash> hashes;
	std::deque<Id> kept;
	for (const Id& id : m_delete_queue) {
		if (contains(m_saved_deletions, id)) {
			kept.push_back(id);
			continue;
		}
		const auto found = find_mirror(id);
		std::vector<Entry> entries;
		if (!found || ignored(found->info.name) || !read_tracks(*found, entries)) continue;
		const ContentHash hash = content_hash(m_platform, entries);
		kept.push_back(id);
		if (already_saved(SavedContent{id, std::string(), hash})) {
			m_saved_deletions.push_back(id);
			continue;
		}
		indices.push_back(found->index);
		ids.push_back(id);
		hashes.push_back(hash);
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
	std::erase(m_saved_deletions, id);
	const auto found = find_mirror(id);
	if (!found || ignored(found->info.name)) return;
	if (leave_alone(*found)) return;
	const SplitResult split = ensure_split(*found);
	if (split == SplitResult::failed || split == SplitResult::deferred) return;
	std::erase(m_edited, id);
	const auto current = m_host.describe(found->index).tag;
	if (current && !current->local.empty() && !contains(m_kept_before_deleting, id)) {
		const std::string copy_name = local_copy_name(current->applied_name, all_names());
		const bool was_active = m_host.active() == std::optional<std::size_t>(found->index);
		const auto copy = m_host.create_copy(found->index, copy_name, found->index + 1);
		forget_rows();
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
	const bool removed = m_host.remove(found->index);
	if (!removed && current) m_host.set_tag(found->index, &*current);
	forget_rows();
	if (!removed) {
		refused("removing", found->info.name);
		return;
	}
	std::erase(m_approved_deletions, id);
	forget_mirror(id);
	++m_counts.deleted;
}

void FollowerEngine::pass_step() {
	if (m_phase == Phase::normalize) {
		normalize();
		m_cursor = 0;
		m_claimed.clear();
		m_new_clashes.clear();
		m_phase = Phase::pairings;
	} else if (m_phase == Phase::pairings) {
		if (pairings_saved()) m_phase = Phase::entries;
	} else if (m_phase == Phase::entries) {
		if (m_cursor == m_manifest->entries.size()) {
			m_phase = Phase::deletions;
			return;
		}
		const ManifestEntry entry = m_manifest->entries[m_cursor];
		if (entry_step(entry)) ++m_cursor;
	} else {
		plan_deletions();
		m_phase = Phase::idle;
	}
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
		if (!free_for(info, info.name) || !contains(names, info.name)) continue;
		std::vector<Entry> entries;
		if (!read_tracks(Found{index, info}, entries)) continue;
		indices.push_back(index);
		contents.push_back(SavedContent{Id(), info.name, content_hash(m_platform, entries)});
	}
	const std::size_t before = m_takeovers.size();
	std::erase_if(m_takeovers, [&contents](const Takeover& item) { return !item.saved && !contains(contents, SavedContent{Id(), item.name, item.local_hash}); });
	if (m_takeovers.size() != before) playlists_changed();
	std::erase_if(ids, [this](const Id& id) { return !takeover_pending(id); });
	if (ids.empty()) return;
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
	const ManifestEntry* const entry = listed(item.id);
	const auto index = entry && !(entry->flags & kEntryHeld) ? find_by_content(item.name, item.local_hash) : std::nullopt;
	if (!index) {
		playlists_changed();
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
	forget_rows();
	if (item.counted) ++m_counts.adopted;
	if (item.fetch) want_fetch(item.id);
	else m_shown[item.id] = entry_keys(m_host.entries(*index));
}

std::size_t FollowerEngine::own_orders() {
	std::size_t found = 0;
	const std::size_t count = m_host.count();
	for (std::size_t index = 0; index < count; ++index) {
		const LocalPlaylist info = m_host.describe(index);
		if (changeable(info) && info.tag->local.own_order) ++found;
	}
	return found;
}

std::size_t FollowerEngine::use_leader_order() {
	std::size_t changed = 0;
	const std::size_t count = m_host.count();
	for (std::size_t index = 0; index < count; ++index) {
		const LocalPlaylist info = m_host.describe(index);
		if (!changeable(info) || !info.tag->local.own_order) continue;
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

std::size_t FollowerEngine::make_exact_copies() {
	if (!m_rows_known) read_rows();
	std::vector<Id> ids;
	for (const auto& row : m_rows) ids.push_back(row.first);
	return revert_to_leader(ids);
}

std::size_t FollowerEngine::revert_to_leader(const std::vector<Id>& ids) {
	std::size_t queued = 0;
	for (const Id& id : ids) {
		const auto found = find_mirror(id);
		if (!found || !revertible(found->info)) continue;
		mark_reset(*found, true);
		add_once(m_resets, id);
		++queued;
	}
	return queued;
}

void FollowerEngine::mark_reset(const Found& found, bool wanted) {
	if (m_first_backup != FirstBackup::not_needed || found.info.tag->reset == wanted) return;
	MirrorTag tag = *found.info.tag;
	tag.reset = wanted;
	if (!m_host.set_tag(found.index, &tag)) refused("marking", found.info.name);
}

void FollowerEngine::give_up_resets() {
	const std::vector<Id> dropped = std::move(m_resets);
	m_resets.clear();
	m_saved_resets.clear();
	for (const Id& id : dropped) {
		if (const auto found = find_mirror(id)) mark_reset(*found, false);
	}
}

void FollowerEngine::reset_step() {
	struct Target {
		Found found;
		ContentHash hash;
		std::vector<std::uint64_t> keys;
	};
	std::vector<Target> targets;
	std::vector<std::size_t> unsaved;
	std::vector<Id> unsaved_ids;
	std::vector<ContentHash> unsaved_hashes;
	const std::vector<Id> asked = std::move(m_resets);
	m_resets.clear();
	for (const Id& id : asked) {
		const auto found = find_mirror(id);
		if (!found) continue;
		std::vector<Entry> entries;
		if (!revertible(found->info) || !read_tracks(*found, entries)) {
			mark_reset(*found, false);
			continue;
		}
		const ContentHash hash = content_hash(m_platform, entries);
		m_resets.push_back(id);
		if (!contains(m_saved_resets, SavedContent{id, std::string(), hash})) {
			unsaved.push_back(found->index);
			unsaved_ids.push_back(id);
			unsaved_hashes.push_back(hash);
		}
		targets.push_back(Target{*found, hash, entry_keys(entries)});
	}
	if (!unsaved.empty()) {
		m_last_step = "saving a backup of mirrors before making them exact copies";
		start_backup(unsaved, BackupReason::making_exact_copies, BackupFor::resets, std::move(unsaved_ids), std::move(unsaved_hashes));
		return;
	}
	for (Target& target : targets) {
		MirrorTag tag = *target.found.info.tag;
		tag.shown_hash = target.hash;
		tag.local = LocalChanges();
		tag.refresh = true;
		tag.reset = false;
		if (!m_host.set_tag(target.found.index, &tag)) {
			refused("marking", target.found.info.name);
			continue;
		}
		m_shown[tag.playlist_id] = std::move(target.keys);
	}
	m_resets.clear();
	m_saved_resets.clear();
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
	PendingBackup backup{ticket.value_or(0), purpose, std::move(ids), std::move(hashes), {}};
	if (ticket) m_backup = std::move(backup);
	else backup_failed(backup);
}

bool FollowerEngine::already_saved(const SavedContent& content) const {
	return std::any_of(m_saved_content.begin(), m_saved_content.end(), [this, &content](const auto& item) { return item.first + kTrustedBackups > m_backups_written && item.second == content; });
}

void FollowerEngine::remember_saved(SavedContent content) {
	if (already_saved(content)) return;
	if (m_saved_content.size() >= kSavedRemembered && m_saved_content.front().first < m_backups_written) m_saved_content.pop_front();
	m_saved_content.emplace_back(m_backups_written, std::move(content));
}

bool FollowerEngine::backup_finished() {
	const BackupProgress progress = m_host.backup_progress(m_backup->ticket);
	if (progress == BackupProgress::writing) return false;
	const PendingBackup backup = std::move(*m_backup);
	m_backup.reset();
	if (progress == BackupProgress::written) backup_written(backup);
	else backup_failed(backup);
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
		for (Takeover& item : m_takeovers) item.saved = item.saved || contains(backup.contents, SavedContent{Id(), item.name, item.local_hash});
		return;
	}
	for (std::size_t i = 0; i < backup.ids.size(); ++i) {
		SavedContent content{backup.ids[i], std::string(), backup.hashes[i]};
		if (backup.purpose == BackupFor::resets) m_saved_resets.push_back(content);
		remember_saved(std::move(content));
		if (std::find(m_delete_queue.begin(), m_delete_queue.end(), backup.ids[i]) != m_delete_queue.end()) add_once(m_saved_deletions, backup.ids[i]);
	}
}

void FollowerEngine::backup_failed(const PendingBackup& backup) {
	const std::size_t count = backup.purpose == BackupFor::everything ? m_host.count() : backup.ids.size();
	const auto say = [this, count](const char* one, const char* many, const char* consequence) { note("the backup of " + std::to_string(count) + " " + (count == 1 ? one : many) + " could not be saved, so " + (count == 1 ? "it is " : "they are ") + consequence); };
	if (backup.purpose == BackupFor::resets) {
		say("mirror", "mirrors", "not changed; press the button again once the disk problem is solved");
		give_up_resets();
		return;
	}
	const bool first_failure = !m_backup_failing;
	m_backup_failing = true;
	m_retry_wanted = true;
	if (backup.purpose == BackupFor::everything) {
		m_first_backup = FirstBackup::failed;
		if (first_failure) note("the backup of this PC's playlists could not be saved, so nothing is changed here yet; it is tried again every few minutes");
	} else if (backup.purpose == BackupFor::takeovers) {
		m_waiting_to_retry = true;
		if (first_failure) say("playlist", "playlists", "not taken over yet; it is tried again every few minutes");
	} else if (backup.purpose == BackupFor::pairings) {
		for (const Id& id : backup.ids) add_once(m_unsaved_pairings, id);
		if (first_failure) say("mirror", "mirrors", "left as before for now; it is tried again every few minutes");
	} else {
		std::deque<Id> kept;
		for (const Id& id : m_delete_queue) {
			if (contains(m_saved_deletions, id)) kept.push_back(id);
			else add_once(m_approved_deletions, id);
		}
		m_delete_queue = std::move(kept);
		if (first_failure) say("mirror the leader deleted", "mirrors the leader deleted", "kept for now; it is tried again every few minutes");
	}
}

bool FollowerEngine::takeovers_ready() const {
	return !m_takeovers.empty() && m_manifest && !m_waiting_to_retry;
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
	} else if (!m_touched.empty()) {
		m_last_step = "looking at a local edit";
		const Id id = m_touched.front();
		m_touched.erase(m_touched.begin());
		look_at_edit(id);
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
	} else if (takeovers_ready()) {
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
		try {
			reset_step();
		} catch (...) {
			give_up_resets();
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
				std::erase(m_saved_deletions, m_delete_queue.front());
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
		m_phase = Phase::pairings;
	} else if (m_phase == Phase::pairings) {
		m_retry_wanted = true;
		m_phase = Phase::idle;
	} else if (m_phase == Phase::entries && m_manifest && m_cursor < m_manifest->entries.size()) {
		note("the playlist \"" + m_manifest->entries[m_cursor].name + "\" could not be checked; it is tried again at the next pass");
		++m_cursor;
	} else {
		m_phase = Phase::idle;
	}
}

void FollowerEngine::drop_failed_arrival() {
	if (!m_arrived) return;
	const Id id = m_arrived->id;
	m_failed_updates[id] = m_arrived->hash;
	drop_arrival();
	const ManifestEntry* const entry = listed(id);
	note("the playlist \"" + (entry ? entry->name : std::string()) + "\" could not be updated here; it is tried again when it changes on the leader, or with Sync now");
}

bool FollowerEngine::has_work() const {
	if (m_backup) return m_host.backup_progress(m_backup->ticket) != BackupProgress::writing;
	if (m_first_backup == FirstBackup::needed) return true;
	if (m_first_backup == FirstBackup::failed) return false;
	return m_arrived.has_value() || !m_touched.empty() || (m_edit_due && !m_edited.empty()) || !m_unverified.empty() || m_phase != Phase::idle || takeovers_ready() || !m_resets.empty() || (m_pass_requested && m_connected && m_manifest.has_value()) || !m_delete_queue.empty();
}

bool FollowerEngine::settled() const {
	return !m_backup && m_first_backup == FirstBackup::not_needed && !has_work() && !m_fetch_outstanding && m_fetch_queue.empty();
}

bool FollowerEngine::take_first_backup_written() {
	return std::exchange(m_first_backup_written, false);
}

std::optional<Id> FollowerEngine::take_fetch() {
	if (!m_connected || m_fetch_outstanding || m_arrived) return std::nullopt;
	if (!m_fetch_queue.empty()) {
		m_fetch_outstanding = m_fetch_queue.front();
		m_fetch_queue.pop_front();
		return m_fetch_outstanding;
	}
	if (!m_compare_wanted || !m_manifest) return std::nullopt;
	const auto next = std::find_if(m_clashes.begin(), m_clashes.end(), [this](const Clash& clash) {
		const auto tried = m_compare_tried.find(clash.id);
		return !clash.compared && (tried == m_compare_tried.end() || tried->second != clash.local_hash);
	});
	if (next == m_clashes.end()) return std::nullopt;
	m_compare_tried[next->id] = next->local_hash;
	m_comparing = true;
	m_fetch_outstanding = next->id;
	return m_fetch_outstanding;
}

bool FollowerEngine::take_edit_timer_wanted() {
	return std::exchange(m_edit_timer_wanted, false);
}

bool FollowerEngine::take_retry_wanted() {
	return std::exchange(m_retry_wanted, false);
}

bool FollowerEngine::take_not_wanted_changed() {
	return std::exchange(m_not_wanted_changed, false);
}

bool FollowerEngine::take_question_changed() {
	return std::exchange(m_question_changed, false);
}

SyncCounts FollowerEngine::take_counts() {
	return std::exchange(m_counts, SyncCounts());
}

std::vector<std::string> FollowerEngine::take_log() {
	return std::exchange(m_log, {});
}

}
