#pragma once

#include "core/main_engine.h"
#include "core/mirror.h"
#include "core/model.h"

#include <optional>
#include <vector>

namespace unison::playlists {

class OwnChange {
public:
	OwnChange();
	~OwnChange();
	OwnChange(const OwnChange&) = delete;
	OwnChange& operator=(const OwnChange&) = delete;
};

bool own_change_in_progress();

std::vector<Entry> read_entries(std::size_t index);
std::optional<Id> read_main_id(std::size_t index);
bool write_main_id(std::size_t index, const Id& id);

std::optional<MirrorTag> read_tag(std::size_t index);
void forget_copied_ids(std::size_t index);

class MainSide : public MainHost {
public:
	std::size_t count() override;
	MainPlaylist describe(std::size_t index) override;
	std::vector<Entry> entries(std::size_t index) override;
	bool set_id(std::size_t index, const Id& id) override;
};

class FollowerSide : public PlaylistHost {
public:
	std::size_t count() override;
	LocalPlaylist describe(std::size_t index) override;
	std::vector<Entry> entries(std::size_t index) override;
	bool redo_available(std::size_t index) override;
	std::optional<std::size_t> create(std::string_view name, std::size_t position) override;
	std::optional<std::size_t> create_copy(std::size_t source, std::string_view name, std::size_t position) override;
	bool rename(std::size_t index, std::string_view name) override;
	bool remove(std::size_t index) override;
	void prepare(std::span<const Entry> entries) override;
	void discard_prepared() override;
	ReplaceResult change_tracks(std::size_t index, const TrackChange& change) override;
	bool set_tag(std::size_t index, const MirrorTag* tag) override;
	std::optional<std::size_t> active() override;
	void activate(std::size_t index) override;
	std::optional<std::uint64_t> back_up(std::span<const std::size_t> indices, BackupReason reason) override;
	BackupProgress backup_progress(std::uint64_t ticket) override;

	metadb_handle_list take_inserted();
	void on_backup_finished(std::function<bool()> wanted, std::function<void()> finished) {
		m_backup_wanted = std::move(wanted);
		m_backup_finished = std::move(finished);
	}

private:
	metadb_handle_list m_prepared;
	metadb_handle_list m_inserted;
	std::function<bool()> m_backup_wanted;
	std::function<void()> m_backup_finished;
};

}
