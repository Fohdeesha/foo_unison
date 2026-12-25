#include "host/pch.h"

#include <SDK/autoplaylist.h>

#include "host/autosave.h"
#include "host/backups.h"
#include "host/playlists.h"

namespace unison::playlists {

namespace {

constexpr GUID guid_main_id = {0x647a018b, 0x05aa, 0x4232, {0xa7, 0xb3, 0x6b, 0xd0, 0x3b, 0xbd, 0x55, 0xeb}};
constexpr GUID guid_mirror = {0x9b526e5c, 0xc5b7, 0x4fe6, {0xb2, 0xe7, 0xc4, 0xdd, 0xfc, 0x88, 0x29, 0x98}};

int g_own_changes = 0;

}

OwnChange::OwnChange() {
	++g_own_changes;
}

OwnChange::~OwnChange() {
	--g_own_changes;
}

bool own_change_in_progress() {
	return g_own_changes > 0;
}

std::vector<Entry> read_entries(std::size_t index) {
	metadb_handle_list items;
	playlist_manager::get()->playlist_get_all_items(index, items);
	std::vector<Entry> entries;
	const std::size_t count = items.get_count();
	entries.reserve(count);
	for (std::size_t i = 0; i < count; ++i) {
		entries.push_back(Entry{items[i]->get_path(), items[i]->get_subsong_index()});
	}
	return entries;
}

std::optional<Id> read_main_id(std::size_t index) {
	pfc::array_t<t_uint8> data;
	if (!playlist_manager_v2::get()->playlist_get_property(index, guid_main_id, data)) return std::nullopt;
	Id id;
	if (data.get_size() != id.bytes.size()) return std::nullopt;
	for (std::size_t i = 0; i < id.bytes.size(); ++i) id.bytes[i] = data[i];
	return id;
}

bool write_main_id(std::size_t index, const Id& id) {
	auto manager = playlist_manager_v2::get();
	if (index >= manager->get_playlist_count()) return false;
	pfc::array_t<t_uint8> data;
	data.set_size(id.bytes.size());
	for (std::size_t i = 0; i < id.bytes.size(); ++i) data[i] = id.bytes[i];
	OwnChange guard;
	manager->playlist_set_property(index, guid_main_id, data);
	autosave::note_change();
	return true;
}

std::size_t MainSide::count() {
	return playlist_manager::get()->get_playlist_count();
}

MainPlaylist MainSide::describe(std::size_t index) {
	MainPlaylist result;
	pfc::string8 name;
	playlist_manager::get()->playlist_get_name(index, name);
	result.name = name.get_ptr();
	result.autoplaylist = autoplaylist_manager::get()->is_client_present(index);
	result.id = read_main_id(index);
	return result;
}

std::vector<Entry> MainSide::entries(std::size_t index) {
	return read_entries(index);
}

bool MainSide::set_id(std::size_t index, const Id& id) {
	return write_main_id(index, id);
}

std::optional<MirrorTag> read_tag(std::size_t index) {
	pfc::array_t<t_uint8> data;
	if (!playlist_manager_v2::get()->playlist_get_property(index, guid_mirror, data)) return std::nullopt;
	return decode_tag(ByteView(data.get_ptr(), data.get_size()));
}

void forget_copied_ids(std::size_t index) {
	auto manager = playlist_manager_v2::get();
	const std::size_t count = manager->get_playlist_count();
	if (index >= count) return;
	const std::optional<Id> main_id = read_main_id(index);
	const std::optional<MirrorTag> tag = read_tag(index);
	if (!main_id && !tag) return;
	bool main_held = false;
	bool tag_held = false;
	for (std::size_t other = 0; other < count; ++other) {
		if (other == index) continue;
		if (main_id && read_main_id(other) == main_id) main_held = true;
		if (!tag) continue;
		const std::optional<MirrorTag> other_tag = read_tag(other);
		if (other_tag && other_tag->playlist_id == tag->playlist_id) tag_held = true;
	}
	if (!main_held && !tag_held) return;
	OwnChange guard;
	if (main_held) manager->playlist_remove_property(index, guid_main_id);
	if (tag_held) manager->playlist_remove_property(index, guid_mirror);
	autosave::note_change();
}

std::size_t FollowerSide::count() {
	return playlist_manager::get()->get_playlist_count();
}

LocalPlaylist FollowerSide::describe(std::size_t index) {
	auto manager = playlist_manager::get();
	LocalPlaylist result;
	pfc::string8 name;
	manager->playlist_get_name(index, name);
	result.name = name.get_ptr();
	result.locked = manager->playlist_lock_is_present(index);
	result.autoplaylist = autoplaylist_manager::get()->is_client_present(index);
	result.tag = read_tag(index);
	return result;
}

std::vector<Entry> FollowerSide::entries(std::size_t index) {
	return read_entries(index);
}

bool FollowerSide::redo_available(std::size_t index) {
	return playlist_manager::get()->playlist_is_redo_available(index);
}

std::optional<std::size_t> FollowerSide::create(std::string_view name, std::size_t position) {
	auto manager = playlist_manager::get();
	OwnChange guard;
	const std::size_t wanted = position >= manager->get_playlist_count() ? SIZE_MAX : position;
	const std::size_t index = manager->create_playlist(name.data(), name.size(), wanted);
	if (index == SIZE_MAX) return std::nullopt;
	return index;
}

std::optional<std::size_t> FollowerSide::create_copy(std::size_t source, std::string_view name, std::size_t position) {
	auto manager = playlist_manager::get();
	if (source >= manager->get_playlist_count() || position <= source) return std::nullopt;
	metadb_handle_list items;
	manager->playlist_get_all_items(source, items);
	OwnChange guard;
	const std::size_t wanted = position >= manager->get_playlist_count() ? SIZE_MAX : position;
	const std::size_t index = manager->create_playlist(name.data(), name.size(), wanted);
	if (index == SIZE_MAX) return std::nullopt;
	if (items.get_count() > 0 && manager->playlist_insert_items(index, 0, items, pfc::bit_array_false()) == SIZE_MAX) {
		manager->remove_playlist(index);
		return std::nullopt;
	}
	return index;
}

bool FollowerSide::rename(std::size_t index, std::string_view name) {
	auto manager = playlist_manager::get();
	if (index >= manager->get_playlist_count()) return false;
	OwnChange guard;
	return manager->playlist_rename(index, name.data(), name.size());
}

bool FollowerSide::remove(std::size_t index) {
	auto manager = playlist_manager::get();
	if (index >= manager->get_playlist_count()) return false;
	OwnChange guard;
	return manager->remove_playlist_switch(index);
}

void FollowerSide::prepare(std::span<const Entry> entries) {
	auto database = metadb::get();
	for (const Entry& entry : entries) {
		m_prepared.add_item(database->handle_create(entry.path.c_str(), entry.subsong));
	}
}

void FollowerSide::discard_prepared() {
	m_prepared.remove_all();
}

ReplaceResult FollowerSide::change_tracks(std::size_t index, const TrackChange& change) {
	auto manager = playlist_manager::get();
	metadb_handle_list items;
	items.move_from(m_prepared);
	m_prepared.remove_all();
	if (index >= manager->get_playlist_count() || items.get_count() != change.inserted.size()) return ReplaceResult::refused_unchanged;
	const std::size_t rows = manager->playlist_get_item_count(index);
	if (!change.removed.empty() && change.removed.back() >= rows) return ReplaceResult::refused_unchanged;
	OwnChange guard;
	ReplaceResult if_stopped = ReplaceResult::refused_unchanged;
	if (!change.removed.empty()) {
		pfc::bit_array_bittable removed(rows);
		for (const std::size_t row : change.removed) removed.set(row, true);
		if (!manager->playlist_remove_items(index, removed)) return if_stopped;
		if_stopped = ReplaceResult::failed_changed;
	}
	std::size_t next = 0;
	for (const TrackRun& run : inserted_runs(change, rows)) {
		metadb_handle_list part;
		for (std::size_t i = 0; i < run.count; ++i) part.add_item(items[next + i]);
		if (manager->playlist_insert_items(index, run.at, part, pfc::bit_array_false()) == SIZE_MAX) return if_stopped;
		if_stopped = ReplaceResult::failed_changed;
		next += run.count;
	}
	if (!change.order.empty() && !manager->playlist_reorder_items(index, change.order.data(), change.order.size())) return if_stopped;
	m_inserted.add_items(items);
	return ReplaceResult::done;
}

bool FollowerSide::set_tag(std::size_t index, const MirrorTag* tag) {
	auto manager = playlist_manager_v2::get();
	if (index >= manager->get_playlist_count()) return false;
	OwnChange guard;
	if (tag) {
		const Bytes bytes = encode_tag(*tag);
		pfc::array_t<t_uint8> data;
		data.set_size(bytes.size());
		for (std::size_t i = 0; i < bytes.size(); ++i) data[i] = bytes[i];
		manager->playlist_set_property(index, guid_mirror, data);
	} else {
		manager->playlist_remove_property(index, guid_mirror);
	}
	autosave::note_change();
	return true;
}

std::optional<std::size_t> FollowerSide::active() {
	const std::size_t index = playlist_manager::get()->get_active_playlist();
	if (index == SIZE_MAX) return std::nullopt;
	return index;
}

void FollowerSide::activate(std::size_t index) {
	OwnChange guard;
	playlist_manager::get()->set_active_playlist(index);
}

std::optional<std::uint64_t> FollowerSide::back_up(std::span<const std::size_t> indices, BackupReason reason) {
	auto manager = playlist_manager::get();
	const std::size_t count = manager->get_playlist_count();
	std::vector<backups::Playlist> saved;
	saved.reserve(indices.size());
	for (const std::size_t index : indices) {
		if (index >= count) return std::nullopt;
		backups::Playlist playlist;
		pfc::string8 name;
		manager->playlist_get_name(index, name);
		playlist.name = name.get_ptr();
		manager->playlist_get_all_items(index, playlist.items);
		saved.push_back(std::move(playlist));
	}
	const std::uint64_t ticket = backups::save(reason, std::move(saved), m_backup_wanted, m_backup_finished);
	if (ticket == 0) return std::nullopt;
	return ticket;
}

BackupProgress FollowerSide::backup_progress(std::uint64_t ticket) {
	return backups::progress(ticket);
}

metadb_handle_list FollowerSide::take_inserted() {
	metadb_handle_list result;
	result.move_from(m_inserted);
	m_inserted.remove_all();
	return result;
}

}
