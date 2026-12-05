#include "fakes.h"

#include "host/platform_win.h"
#include "support.h"

#include <algorithm>
#include <stdexcept>

using namespace unison;

namespace fakes {

MainPlaylist MainSide::describe(std::size_t index) {
	const MainList& list = playlists.at(index);
	MainPlaylist result;
	result.name = list.name;
	result.autoplaylist = list.autoplaylist;
	result.id = list.id;
	return result;
}

std::vector<Entry> MainSide::entries(std::size_t index) {
	++entry_reads;
	return playlists.at(index).entries;
}

bool MainSide::set_id(std::size_t index, const Id& id) {
	if (refuse_ids) return false;
	if (!lose_ids) playlists.at(index).id = id;
	++id_writes;
	return true;
}

MainList* MainSide::find(const std::string& name) {
	for (MainList& list : playlists) {
		if (list.name == name) return &list;
	}
	return nullptr;
}

LocalPlaylist FollowerSide::describe(std::size_t index) {
	const LocalList& list = playlists.at(index);
	LocalPlaylist result;
	result.name = list.name;
	result.locked = list.locked;
	result.autoplaylist = list.autoplaylist;
	result.tag = list.tag;
	return result;
}

std::vector<Entry> FollowerSide::entries(std::size_t index) {
	++entry_reads;
	std::vector<Entry> result = playlists.at(index).entries;
	if (after_entries) after_entries(index);
	return result;
}

void FollowerSide::check_owned(std::size_t index, const char* what) {
	const LocalList& list = playlists.at(index);
	if (list.made_by_user && !list.ever_tagged && !allow_user_playlist_changes) violations.push_back(std::string(what) + " on the user's own playlist \"" + list.name + "\"");
}

void FollowerSide::check_first_backup(const char* what) {
	if (first_backup_expected && backups_of(BackupReason::started_following) == 0) violations.push_back(std::string(what) + " before the backup of every playlist was saved");
}

std::optional<std::uint64_t> FollowerSide::back_up(std::span<const std::size_t> indices, BackupReason reason) {
	if (refuse_backups) return std::nullopt;
	Backup backup;
	backup.reason = reason;
	for (const std::size_t index : indices) backup.playlists.push_back(playlists.at(index));
	backup.progress = hold_backups ? BackupProgress::writing : (fail_backups ? BackupProgress::failed : BackupProgress::written);
	backups.push_back(std::move(backup));
	return backups.size();
}

BackupProgress FollowerSide::backup_progress(std::uint64_t ticket) {
	if (ticket == 0 || ticket > backups.size()) {
		violations.push_back("a backup ticket that was never handed out");
		return BackupProgress::failed;
	}
	return backups[static_cast<std::size_t>(ticket - 1)].progress;
}

void FollowerSide::finish_backups(bool written) {
	for (Backup& backup : backups) {
		if (backup.progress == BackupProgress::writing) backup.progress = written ? BackupProgress::written : BackupProgress::failed;
	}
}

std::size_t FollowerSide::backups_of(BackupReason reason) const {
	return static_cast<std::size_t>(std::count_if(backups.begin(), backups.end(), [reason](const Backup& backup) { return backup.reason == reason && backup.progress == BackupProgress::written; }));
}

bool FollowerSide::saved(const LocalList& list) const {
	for (const Backup& backup : backups) {
		if (backup.progress != BackupProgress::written) continue;
		for (const LocalList& copy : backup.playlists) {
			if (list.last_tag && copy.tag && copy.tag->playlist_id == list.last_tag->playlist_id) return true;
			if (!list.last_tag && copy.name == list.name && copy.entries == list.entries) return true;
		}
	}
	return false;
}

std::optional<std::size_t> FollowerSide::create(std::string_view name, std::size_t position) {
	check_first_backup("create");
	if (refuse_create) return std::nullopt;
	if (!throw_on_create.empty() && name == throw_on_create) throw std::runtime_error("create failed");
	const std::size_t index = (std::min)(position, playlists.size());
	LocalList list;
	list.name = store_name ? store_name(name) : std::string(name);
	list.made_by_user = false;
	playlists.insert(playlists.begin() + static_cast<std::ptrdiff_t>(index), std::move(list));
	if (active_index && *active_index >= index) ++*active_index;
	++creates;
	return index;
}

std::optional<std::size_t> FollowerSide::create_copy(std::size_t source, std::string_view name, std::size_t position) {
	check_first_backup("copy");
	if (refuse_copy) return std::nullopt;
	const std::size_t index = (std::min)(position, playlists.size());
	LocalList list;
	list.name = store_name ? store_name(name) : std::string(name);
	list.entries = playlists.at(source).entries;
	list.made_by_user = true;
	playlists.insert(playlists.begin() + static_cast<std::ptrdiff_t>(index), std::move(list));
	if (active_index && *active_index >= index) ++*active_index;
	++copies;
	return index;
}

bool FollowerSide::rename(std::size_t index, std::string_view name) {
	check_first_backup("rename");
	check_owned(index, "rename");
	if (refuse_rename || playlists.at(index).locked) return false;
	playlists.at(index).name = store_name ? store_name(name) : std::string(name);
	++renames;
	return true;
}

bool FollowerSide::remove(std::size_t index) {
	check_first_backup("remove");
	check_owned(index, "remove");
	if (refuse_remove || playlists.at(index).locked) return false;
	if (playlists.at(index).ever_tagged && !saved(playlists.at(index))) violations.push_back("removed the mirror \"" + playlists.at(index).name + "\" without a saved backup");
	recycler.push_back(Removed{playlists.at(index), index});
	playlists.erase(playlists.begin() + static_cast<std::ptrdiff_t>(index));
	if (active_index) {
		if (*active_index == index) active_index.reset();
		else if (*active_index > index) --*active_index;
	}
	++removes;
	return true;
}

bool FollowerSide::prepare(std::span<const Entry> entries) {
	if (refuse_prepare) return false;
	if (!throw_on_path.empty() && std::any_of(entries.begin(), entries.end(), [this](const Entry& entry) { return entry.path == throw_on_path; })) throw std::runtime_error("prepare failed");
	largest_prepare = (std::max)(largest_prepare, entries.size());
	prepared.insert(prepared.end(), entries.begin(), entries.end());
	++prepares;
	return true;
}

ReplaceResult FollowerSide::replace_range(std::size_t index, std::size_t first, std::size_t removed) {
	check_first_backup("replace");
	check_owned(index, "replace");
	LocalList& list = playlists.at(index);
	if (refuse_replace || list.locked) {
		prepared.clear();
		return ReplaceResult::refused_unchanged;
	}
	if (first + removed > list.entries.size()) {
		violations.push_back("replace outside the playlist \"" + list.name + "\"");
		prepared.clear();
		return ReplaceResult::refused_unchanged;
	}
	const std::size_t inserted = prepared.size();
	list.entries.insert(list.entries.begin() + static_cast<std::ptrdiff_t>(first + removed), prepared.begin(), prepared.end());
	prepared.clear();
	if (break_replace && removed > 0) return inserted > 0 ? ReplaceResult::failed_changed : ReplaceResult::refused_unchanged;
	list.entries.erase(list.entries.begin() + static_cast<std::ptrdiff_t>(first), list.entries.begin() + static_cast<std::ptrdiff_t>(first + removed));
	last_first = first;
	last_removed = removed;
	last_inserted = inserted;
	++replaces;
	return ReplaceResult::done;
}

bool FollowerSide::set_tag(std::size_t index, const MirrorTag* tag) {
	LocalList& list = playlists.at(index);
	check_first_backup("tag");
	if (refuse_tag || tag_writes >= refuse_tags_from) return false;
	++tag_writes;
	if (tag) {
		const auto round_trip = decode_tag(encode_tag(*tag));
		if (!round_trip || !(*round_trip == *tag)) violations.push_back("a tag that does not survive storage on \"" + list.name + "\"");
		if (list.made_by_user && !list.ever_tagged && !saved(list)) violations.push_back("took over the playlist \"" + list.name + "\" without a saved backup");
		list.tag = *tag;
		list.last_tag = *tag;
		list.ever_tagged = true;
	} else {
		list.tag.reset();
	}
	return true;
}

LocalList* FollowerSide::find(const std::string& name) {
	for (LocalList& list : playlists) {
		if (list.name == name) return &list;
	}
	return nullptr;
}

std::optional<std::size_t> FollowerSide::index_of(const std::string& name) const {
	for (std::size_t index = 0; index < playlists.size(); ++index) {
		if (playlists[index].name == name) return index;
	}
	return std::nullopt;
}

int FollowerSide::count_named(const std::string& name) const {
	return static_cast<int>(std::count_if(playlists.begin(), playlists.end(), [&name](const LocalList& list) { return list.name == name; }));
}

std::vector<std::string> FollowerSide::names() const {
	std::vector<std::string> result;
	for (const LocalList& list : playlists) result.push_back(list.name);
	return result;
}

World::World()
	: platform(windows_platform()), main_id(support::id_of(0xA1)), main_engine(platform, main_side), follower_engine(platform, follower_side) {
	settings.main_id = main_id;
	settings.ignore_names = {"Selection", "Library Viewer Selection"};
	settings.rules = LocalRules{};
	main_engine.configure(settings.ignore_names);
	follower_engine.configure(settings, {});
}

void World::reconfigure() {
	follower_engine.configure(settings, follower_engine.not_wanted());
}

void World::connect() {
	main_session = std::make_unique<MainSession>(platform, Identity{main_id, "Main", ""}, MainSession::Admission::welcome, now);
	follower_session = std::make_unique<FollowerSession>(platform, Identity{support::id_of(0xF1), "Follower", ""}, settings.main_id, now);
}

void World::disconnect() {
	main_session.reset();
	follower_session.reset();
	follower_engine.disconnected();
}

bool World::turn() {
	bool moved = false;
	if (main_engine.has_work()) {
		main_engine.step();
		moved = true;
	}
	if (main_engine.take_manifest_changed()) {
		++manifests;
		if (main_session && main_session->accepted()) main_session->offer_manifest(main_engine.manifest());
		moved = true;
	}
	if (main_session && follower_session) {
		const ByteView to_follower = main_session->output();
		if (!to_follower.empty()) {
			const Bytes copy(to_follower.begin(), to_follower.end());
			main_session->consumed(copy.size());
			follower_session->receive(copy, now);
			moved = true;
		}
		const ByteView to_main = follower_session->output();
		if (!to_main.empty()) {
			const Bytes copy(to_main.begin(), to_main.end());
			follower_session->consumed(copy.size());
			main_session->receive(copy, now);
			moved = true;
		}
		for (auto& event : main_session->take_events()) {
			moved = true;
			if (const auto* wanted = std::get_if<PlaylistWanted>(&event)) {
				auto entries = main_engine.read(wanted->id);
				if (entries) main_session->provide_playlist(wanted->id, std::move(*entries));
				else main_session->playlist_missing(wanted->id);
			} else if (std::holds_alternative<FollowerAccepted>(event)) {
				if (main_engine.manifest()) main_session->offer_manifest(main_engine.manifest());
			}
		}
		for (auto& event : follower_session->take_events()) {
			moved = true;
			if (std::holds_alternative<Established>(event)) {
				follower_engine.connected();
			} else if (auto* manifest = std::get_if<ManifestReceived>(&event)) {
				follower_engine.manifest_received(std::move(manifest->manifest));
			} else if (auto* playlist = std::get_if<PlaylistReceived>(&event)) {
				follower_engine.playlist_received(playlist->id, playlist->hash, std::move(playlist->entries));
			} else if (const auto* gone = std::get_if<PlaylistGone>(&event)) {
				follower_engine.playlist_gone(gone->id);
			} else if (std::holds_alternative<SessionClosed>(event)) {
				follower_engine.disconnected();
			}
		}
		if (follower_session->established()) {
			if (const auto id = follower_engine.take_fetch()) {
				follower_session->request(*id, now);
				++fetches;
				moved = true;
			}
		}
	}
	if (follower_engine.has_work()) {
		const int before = follower_side.prepares;
		engine_clock += engine_clock_step;
		follower_engine.clock(engine_clock);
		try {
			follower_engine.step();
		} catch (...) {
			if (!catch_step_errors) throw;
			++step_errors;
		}
		most_prepares_in_a_step = (std::max)(most_prepares_in_a_step, follower_side.prepares - before);
		moved = true;
	}
	if (approve_deletions && !follower_engine.pending_deletions().empty()) {
		answer_deletions(true);
		moved = true;
	}
	const SyncCounts step_counts = follower_engine.take_counts();
	counts.created += step_counts.created;
	counts.updated += step_counts.updated;
	counts.renamed += step_counts.renamed;
	counts.deleted += step_counts.deleted;
	counts.adopted += step_counts.adopted;
	counts.split += step_counts.split;
	counts.repaired += step_counts.repaired;
	counts.kept += step_counts.kept;
	for (auto& line : follower_engine.take_log()) log.push_back(std::move(line));
	for (auto& line : main_engine.take_log()) log.push_back(std::move(line));
	return moved;
}

void World::run() {
	for (int guard = 0; turn(); ++guard) {
		if (guard < 2000000) continue;
		follower_side.violations.push_back("the engines were still busy after 2,000,000 turns");
		return;
	}
}

void World::settle() {
	run();
	follower_engine.edit_timer_fired();
	run();
}

void World::main_add(const std::string& name, std::vector<Entry> entries) {
	MainList list;
	list.name = name;
	list.entries = std::move(entries);
	main_side.playlists.push_back(std::move(list));
	main_engine.rescan();
}

void World::main_changed(const std::string& name) {
	const MainList* list = main_side.find(name);
	if (list && list->id) main_engine.content_changed(*list->id);
	else main_engine.rescan();
}

void World::main_structure_changed() {
	main_engine.rescan();
}

void World::user_edit(const std::string& name, std::vector<Entry> entries) {
	LocalList* list = follower_side.find(name);
	if (!list) return;
	list->entries = std::move(entries);
	if (list->tag && list->tag->main_id == settings.main_id) follower_engine.mirror_touched(list->tag->playlist_id);
}

void World::user_rename(const std::string& name, const std::string& new_name) {
	LocalList* list = follower_side.find(name);
	if (!list) return;
	list->name = new_name;
	if (list->tag && list->tag->main_id == settings.main_id) follower_engine.mirror_touched(list->tag->playlist_id);
}

void World::user_remove(const std::string& name) {
	const auto index = follower_side.index_of(name);
	if (!index) return;
	const LocalList list = follower_side.playlists[*index];
	if (list.tag) follower_engine.mirror_removed_by_user(*list.tag);
	follower_side.recycler.push_back(Removed{list, *index});
	follower_side.playlists.erase(follower_side.playlists.begin() + static_cast<std::ptrdiff_t>(*index));
	if (follower_side.active_index) {
		if (*follower_side.active_index == *index) follower_side.active_index.reset();
		else if (*follower_side.active_index > *index) --*follower_side.active_index;
	}
	follower_engine.playlists_changed();
}

void World::user_restore() {
	if (follower_side.recycler.empty()) return;
	const Removed removed = follower_side.recycler.back();
	follower_side.recycler.pop_back();
	const std::size_t index = (std::min)(removed.index, follower_side.playlists.size());
	follower_side.playlists.insert(follower_side.playlists.begin() + static_cast<std::ptrdiff_t>(index), removed.playlist);
	follower_engine.playlists_changed();
}

void World::answer_deletions(bool delete_them) {
	std::vector<Id> shown;
	for (const PendingDeletion& item : follower_engine.pending_deletions()) shown.push_back(item.id);
	follower_engine.resolve_deletions(delete_them, shown);
}

std::string World::mirrors_differ() {
	const IgnoreList ignore(platform, settings.ignore_names);
	std::vector<Id> on_main;
	for (const MainList& list : main_side.playlists) {
		if (list.autoplaylist || ignore.contains(platform, list.name)) continue;
		if (!list.id) return "\"" + list.name + "\" has no id on the main side";
		on_main.push_back(*list.id);
		if (!can_send(list.entries)) continue;
		const LocalList* mirror = nullptr;
		int found = 0;
		for (const LocalList& local : follower_side.playlists) {
			if (local.tag && local.tag->main_id == settings.main_id && local.tag->playlist_id == *list.id) {
				mirror = &local;
				++found;
			}
		}
		if (found == 0) return "\"" + list.name + "\" has no mirror";
		if (found > 1) return "\"" + list.name + "\" has " + std::to_string(found) + " mirrors";
		if (mirror->name != list.name) return "\"" + list.name + "\" is mirrored as \"" + mirror->name + "\"";
		if (mirror->entries != list.entries) return "\"" + list.name + "\" differs in content";
		if (mirror->tag->needs_content || mirror->tag->split_hash) return "\"" + list.name + "\" is still marked as waiting for content";
		if (mirror->tag->applied_hash != content_hash(platform, list.entries)) return "\"" + list.name + "\" carries another hash in its tag";
		if (mirror->tag->applied_name != mirror->name) return "\"" + list.name + "\" carries another name in its tag";
		if (!mirror->tag->local.empty() || mirror->tag->shown_hash || mirror->tag->refresh) return "\"" + list.name + "\" still carries local changes or marks in its tag";
		const auto same_name_on_main = std::count_if(main_side.playlists.begin(), main_side.playlists.end(), [&list](const MainList& other) { return other.name == list.name; });
		const auto same_name_here = std::count_if(follower_side.playlists.begin(), follower_side.playlists.end(), [&list](const LocalList& other) { return other.name == list.name && !other.made_by_user; });
		if (same_name_here > same_name_on_main) return "\"" + list.name + "\" exists " + std::to_string(same_name_here) + " times among the playlists the follower made";
	}
	for (const LocalList& local : follower_side.playlists) {
		if (!local.made_by_user && !local.ever_tagged) return "\"" + local.name + "\" was made by the follower and never became a mirror";
	}
	for (const LocalList& local : follower_side.playlists) {
		if (local.tag && local.tag->main_id == settings.main_id && std::find(on_main.begin(), on_main.end(), local.tag->playlist_id) == on_main.end()) {
			return "\"" + local.name + "\" is a mirror of something the main side no longer has";
		}
	}
	return {};
}

}
