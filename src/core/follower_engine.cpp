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
		m_host.discard_prepared();
		m_delete_queue.clear();
		m_pending_deletions.clear();
		m_approved_deletions.clear();
		m_clashes.clear();
		m_hold = false;
	}
	if (m_connected) request_pass();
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
	const std::size_t count = m_host.count();
	for (std::size_t index = 0; index < count; ++index) {
		LocalPlaylist info = m_host.describe(index);
		if (mine(info) && info.tag->playlist_id == id) return Found{index, std::move(info)};
	}
	return std::nullopt;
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

std::optional<FollowerEngine::Found> FollowerEngine::find_candidate(const std::string& name, std::size_t ordinal) {
	const std::size_t count = m_host.count();
	std::size_t seen = 0;
	for (std::size_t index = 0; index < count; ++index) {
		LocalPlaylist info = m_host.describe(index);
		if (info.name != name || mine(info) || info.locked || info.autoplaylist) continue;
		if (seen++ == ordinal) return Found{index, std::move(info)};
	}
	return std::nullopt;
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
	m_manifest.reset();
	m_phase = Phase::idle;
	m_fetch_outstanding.reset();
	m_fetch_queue.clear();
	verify_all();
}

void FollowerEngine::disconnected() {
	m_connected = false;
	m_manifest.reset();
	m_phase = Phase::idle;
	m_pass_requested = false;
	m_fetch_outstanding.reset();
	m_fetch_queue.clear();
	m_delete_queue.clear();
	m_pending_deletions.clear();
	m_approved_deletions.clear();
	m_new_clashes.clear();
}

void FollowerEngine::manifest_received(Manifest manifest) {
	m_manifest = std::move(manifest);
	m_phase = Phase::idle;
	m_delete_queue.clear();
	request_pass();
}

void FollowerEngine::playlist_received(const Id& id, const ContentHash& hash, std::vector<Entry> entries) {
	if (!m_fetch_outstanding || *m_fetch_outstanding != id) return;
	m_fetch_outstanding.reset();
	Arrived arrived;
	arrived.id = id;
	arrived.hash = hash;
	arrived.entries = std::move(entries);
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
	if (m_settings.deleted_mirrors_return) {
		request_pass();
		return;
	}
	if (!not_wanted_contains(tag.playlist_id)) {
		m_not_wanted.push_back(NotWanted{tag.playlist_id, tag.applied_name});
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
	if (choice != ClashChoice::do_not_mirror) {
		for (Clash& other : m_clashes) {
			if (other.name == clash.name && other.ordinal > clash.ordinal) --other.ordinal;
		}
	}
	if (choice == ClashChoice::do_not_mirror) {
		if (!not_wanted_contains(id)) {
			m_not_wanted.push_back(NotWanted{id, clash.name});
			m_not_wanted_changed = true;
		}
		return true;
	}
	const auto candidate = find_candidate(clash.name, clash.ordinal);
	if (!candidate) return false;
	const ContentHash current = content_hash(m_platform, m_host.entries(candidate->index));
	if (current != clash.local_hash) return false;
	if (choice == ClashChoice::keep_mine) {
		const std::string name = local_copy_name(clash.name, all_names());
		if (!m_host.rename(candidate->index, name)) {
			refused("renaming", clash.name);
			return false;
		}
		return true;
	}
	MirrorTag tag;
	tag.main_id = m_settings.main_id;
	tag.playlist_id = id;
	tag.applied_hash = current;
	tag.applied_name = clash.name;
	if (!m_host.set_tag(candidate->index, &tag)) {
		refused("marking", clash.name);
		return false;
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
	}
}

FollowerEngine::SplitResult FollowerEngine::ensure_split(const Found& found, std::vector<Entry>* current) {
	MirrorTag tag = *found.info.tag;
	std::vector<Entry> entries = m_host.entries(found.index);
	const ContentHash hash = content_hash(m_platform, entries);
	const bool renamed = found.info.name != tag.applied_name;
	bool edited = hash != tag.applied_hash;
	if (edited && tag.needs_content) edited = tag.split_hash.has_value() && *tag.split_hash != hash;
	if (!renamed && !edited) {
		if (hash == tag.applied_hash && (tag.needs_content || tag.split_hash)) {
			tag.needs_content = false;
			tag.split_hash.reset();
			m_host.set_tag(found.index, &tag);
		}
		if (current) *current = std::move(entries);
		return SplitResult::clean;
	}
	const MirrorTag before = tag;
	const std::string copy_name = renamed ? found.info.name : local_copy_name(tag.applied_name, all_names());
	const bool was_active = m_host.active() == std::optional<std::size_t>(found.index);
	const bool mark = hash != tag.applied_hash;
	if (mark) {
		tag.needs_content = true;
		tag.split_hash = hash;
		if (!m_host.set_tag(found.index, &tag)) {
			refused("marking", found.info.name);
			return SplitResult::failed;
		}
	}
	if (renamed && !m_host.rename(found.index, tag.applied_name)) {
		if (mark) m_host.set_tag(found.index, &before);
		refused("renaming", found.info.name);
		return SplitResult::failed;
	}
	const auto copy = m_host.create_copy(found.index, copy_name, found.index + 1);
	if (!copy) {
		if (renamed) m_host.rename(found.index, found.info.name);
		if (mark) m_host.set_tag(found.index, &before);
		refused("copying", found.info.name);
		return SplitResult::failed;
	}
	if (was_active) m_host.activate(*copy);
	++m_counts.split;
	note("kept your changes to \"" + tag.applied_name + "\" as \"" + copy_name + "\"");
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
		const std::span<const Entry> chunk(arrived.entries.data() + arrived.planned.first + arrived.prepared_count, count);
		if (m_host.prepare(chunk)) {
			arrived.prepared_count += count;
			return;
		}
		m_host.discard_prepared();
		arrived.prepared = false;
		arrived.prepared_count = 0;
	}
	const auto found = find_mirror(arrived.id);
	if (!found || ignored(found->info.name)) {
		m_host.discard_prepared();
		m_arrived.reset();
		return;
	}
	std::vector<Entry> current;
	const SplitResult split = ensure_split(*found, &current);
	if (split == SplitResult::failed) {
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
	const ContentDifference wanted = difference(current, arrived.entries);
	if (wanted.removed == 0 && wanted.inserted == 0) {
		m_host.discard_prepared();
		if (tag.applied_hash != arrived.hash || tag.needs_content || tag.split_hash) {
			tag.applied_hash = arrived.hash;
			tag.needs_content = false;
			tag.split_hash.reset();
			if (!m_host.set_tag(found->index, &tag)) refused("marking", found->info.name);
		}
		m_arrived.reset();
		return;
	}
	const bool same_plan = arrived.prepared && arrived.planned.first == wanted.first && arrived.planned.removed == wanted.removed && arrived.planned.inserted == wanted.inserted;
	if (!same_plan) {
		m_host.discard_prepared();
		arrived.prepared = true;
		arrived.planned = wanted;
		arrived.prepared_count = 0;
	}
	if (arrived.prepared_count < wanted.inserted) {
		m_last_step = "making tracks for a mirror";
		const std::size_t count = (std::min)(kPrepareChunk, wanted.inserted - arrived.prepared_count);
		const std::span<const Entry> chunk(arrived.entries.data() + wanted.first + arrived.prepared_count, count);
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
	const ReplaceResult replaced = m_host.replace_range(found->index, wanted.first, wanted.removed);
	if (replaced != ReplaceResult::done) {
		if (replaced == ReplaceResult::refused_unchanged) m_host.set_tag(found->index, &before);
		refused("changing", found->info.name);
		m_host.discard_prepared();
		m_arrived.reset();
		return;
	}
	tag.applied_hash = arrived.hash;
	tag.needs_content = false;
	if (!m_host.set_tag(found->index, &tag)) refused("marking", found->info.name);
	++m_counts.updated;
	m_arrived.reset();
}

void FollowerEngine::normalize() {
	const std::size_t count = m_host.count();
	std::vector<Id> seen;
	for (std::size_t index = 0; index < count; ++index) {
		const LocalPlaylist info = m_host.describe(index);
		if (!mine(info)) continue;
		const Id id = info.tag->playlist_id;
		if (contains(seen, id)) {
			if (!m_host.set_tag(index, nullptr)) refused("releasing", info.name);
			continue;
		}
		seen.push_back(id);
		if (not_wanted_contains(id)) {
			m_not_wanted.erase(std::remove_if(m_not_wanted.begin(), m_not_wanted.end(), [&id](const NotWanted& item) { return item.id == id; }), m_not_wanted.end());
			m_not_wanted_changed = true;
		}
	}
}

bool FollowerEngine::entry_step(const ManifestEntry& entry) {
	if (ignored(entry.name) || not_wanted_contains(entry.id)) return true;
	if (const auto mirror = find_mirror(entry.id)) {
		if (ignored(mirror->info.name)) return true;
		MirrorTag tag = *mirror->info.tag;
		if (mirror->info.name != tag.applied_name) {
			const SplitResult split = ensure_split(*mirror);
			if (split == SplitResult::failed) return true;
			return false;
		}
		if (tag.applied_name != entry.name) {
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
			++m_counts.renamed;
		}
		if (tag.applied_hash != entry.hash || tag.needs_content) want_fetch(entry.id);
		return true;
	}
	for (NotWanted& item : m_not_wanted) {
		if (item.name != entry.name || listed(item.id)) continue;
		item.id = entry.id;
		m_not_wanted_changed = true;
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
		++m_counts.repaired;
		return false;
	}
	const std::size_t ordinal = m_clash_ordinals[entry.name];
	const auto candidate = find_candidate(entry.name, ordinal);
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
		tag.applied_name = entry.name;
		if (!m_host.set_tag(*created, &tag)) {
			refused("marking", entry.name);
			m_host.remove(*created);
			return true;
		}
		++m_counts.created;
		if (tag.applied_hash != entry.hash) want_fetch(entry.id);
		return true;
	}
	const std::vector<Entry> local = m_host.entries(candidate->index);
	const ContentHash hash = content_hash(m_platform, local);
	if (hash == entry.hash) {
		MirrorTag tag;
		tag.main_id = m_settings.main_id;
		tag.playlist_id = entry.id;
		tag.applied_hash = hash;
		tag.applied_name = entry.name;
		if (!m_host.set_tag(candidate->index, &tag)) {
			refused("marking", entry.name);
			return true;
		}
		++m_counts.adopted;
		return true;
	}
	++m_clash_ordinals[entry.name];
	m_new_clashes.push_back(Clash{entry.id, entry.name, entry.entry_count, local.size(), ordinal, hash});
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
	m_clashes = std::move(m_new_clashes);
	m_new_clashes.clear();
	m_delete_queue.clear();
	if (missing.empty()) {
		m_hold = false;
		m_pending_deletions.clear();
		m_approved_deletions.clear();
		return;
	}
	std::vector<PendingDeletion> unanswered;
	for (PendingDeletion& item : missing) {
		if (contains(m_approved_deletions, item.id)) m_delete_queue.push_back(item.id);
		else unanswered.push_back(std::move(item));
	}
	m_approved_deletions.clear();
	if (!unanswered.empty() && (m_hold || deletions_need_a_question(unanswered.size(), mirrors))) {
		m_hold = true;
		m_pending_deletions = std::move(unanswered);
		return;
	}
	m_hold = false;
	m_pending_deletions.clear();
	for (const PendingDeletion& item : unanswered) m_delete_queue.push_back(item.id);
}

void FollowerEngine::delete_step() {
	const Id id = m_delete_queue.front();
	m_delete_queue.pop_front();
	const auto found = find_mirror(id);
	if (!found || ignored(found->info.name)) return;
	if (ensure_split(*found) == SplitResult::failed) return;
	erase_value(m_edited, id);
	const auto current = m_host.describe(found->index).tag;
	if (!m_host.set_tag(found->index, nullptr)) {
		refused("releasing", found->info.name);
		return;
	}
	if (!m_host.remove(found->index)) {
		if (current) m_host.set_tag(found->index, &*current);
		refused("removing", found->info.name);
		return;
	}
	++m_counts.deleted;
}

void FollowerEngine::pass_step() {
	if (m_phase == Phase::normalize) {
		normalize();
		m_cursor = 0;
		m_clash_ordinals.clear();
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

bool FollowerEngine::step() {
	m_last_step = "nothing";
	if (m_arrived) {
		m_last_step = "comparing a mirror with what arrived";
		apply_step();
	} else if (m_edit_due && !m_edited.empty()) {
		m_last_step = "keeping a local edit";
		split_step();
	} else if (!m_unverified.empty()) {
		m_last_step = "checking a mirror";
		verify_step();
	} else if (m_phase != Phase::idle) {
		m_last_step = "going through the playlist list";
		pass_step();
	} else if (m_pass_requested && m_connected && m_manifest) {
		m_pass_requested = false;
		m_delete_queue.clear();
		m_phase = Phase::normalize;
	} else if (!m_delete_queue.empty()) {
		m_last_step = "deleting a mirror";
		delete_step();
	}
	return has_work();
}

bool FollowerEngine::has_work() const {
	return m_arrived.has_value() || (m_edit_due && !m_edited.empty()) || !m_unverified.empty() || m_phase != Phase::idle || (m_pass_requested && m_connected && m_manifest.has_value()) || !m_delete_queue.empty();
}

bool FollowerEngine::settled() const {
	return !has_work() && !m_fetch_outstanding && m_fetch_queue.empty();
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
