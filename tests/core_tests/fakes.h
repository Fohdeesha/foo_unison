#pragma once

#include "core/follower_engine.h"
#include "core/main_engine.h"
#include "core/session.h"

#include <functional>
#include <initializer_list>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace fakes {

struct MainList {
	std::string name;
	std::vector<unison::Entry> entries;
	bool autoplaylist = false;
	std::optional<unison::Id> id;
};

class MainSide : public unison::MainHost {
public:
	std::vector<MainList> playlists;
	bool refuse_ids = false;
	bool lose_ids = false;
	int id_writes = 0;
	int entry_reads = 0;

	std::size_t count() override { return playlists.size(); }
	unison::MainPlaylist describe(std::size_t index) override;
	std::vector<unison::Entry> entries(std::size_t index) override;
	bool set_id(std::size_t index, const unison::Id& id) override;

	MainList* find(const std::string& name);
};

struct LocalList {
	std::string name;
	std::vector<unison::Entry> entries;
	bool locked = false;
	bool autoplaylist = false;
	bool can_redo = false;
	std::optional<unison::MirrorTag> tag;
	bool made_by_user = true;
	bool ever_tagged = false;
	bool paired_by_name = false;
	std::optional<unison::Id> mirrored;
	int released_in = -1;
};

struct Removed {
	LocalList playlist;
	std::size_t index = 0;
};

struct Backup {
	unison::BackupReason reason = unison::BackupReason::started_following;
	std::vector<LocalList> playlists;
	unison::BackupProgress progress = unison::BackupProgress::writing;
};

class FollowerSide : public unison::PlaylistHost {
public:
	std::vector<LocalList> playlists;
	std::optional<std::size_t> active_index;
	std::vector<unison::Entry> prepared;
	std::vector<Removed> recycler;
	std::vector<std::string> violations;
	std::map<unison::Id, unison::ContentHash> on_leader;
	int step = 0;

	std::function<std::string(std::string_view)> store_name;
	bool refuse_create = false;
	bool refuse_copy = false;
	bool refuse_rename = false;
	bool refuse_remove = false;
	bool refuse_replace = false;
	std::string throw_on_path;
	std::string throw_on_create;
	bool refuse_tag = false;
	int refuse_tags_from = 1 << 30;
	std::function<void(std::size_t)> after_entries;
	bool break_replace = false;
	bool allow_user_playlist_changes = false;
	bool refuse_backups = false;
	bool hold_backups = false;
	bool fail_backups = false;
	bool first_backup_expected = false;
	std::vector<Backup> backups;

	int creates = 0;
	int copies = 0;
	int renames = 0;
	int removes = 0;
	int replaces = 0;
	int tag_writes = 0;
	int entry_reads = 0;
	int prepares = 0;
	std::size_t largest_prepare = 0;
	std::size_t last_first = 0;
	std::size_t last_removed = 0;
	std::size_t last_inserted = 0;
	int reorders = 0;

	std::size_t count() override { return playlists.size(); }
	unison::LocalPlaylist describe(std::size_t index) override;
	std::vector<unison::Entry> entries(std::size_t index) override;
	bool redo_available(std::size_t index) override { return playlists[index].can_redo; }
	std::optional<std::size_t> create(std::string_view name, std::size_t position) override;
	std::optional<std::size_t> create_copy(std::size_t source, std::string_view name, std::size_t position) override;
	bool rename(std::size_t index, std::string_view name) override;
	bool remove(std::size_t index) override;
	void prepare(std::span<const unison::Entry> entries) override;
	void discard_prepared() override { prepared.clear(); }
	unison::ReplaceResult change_tracks(std::size_t index, const unison::TrackChange& change) override;
	bool set_tag(std::size_t index, const unison::MirrorTag* tag) override;
	std::optional<std::size_t> active() override { return active_index; }
	void activate(std::size_t index) override { active_index = index; }
	std::optional<std::uint64_t> back_up(std::span<const std::size_t> indices, unison::BackupReason reason) override;
	unison::BackupProgress backup_progress(std::uint64_t ticket) override;

	void finish_backups(bool written);
	std::size_t backups_of(unison::BackupReason reason) const;
	bool saved(const LocalList& list) const;
	bool held_elsewhere(std::size_t index) const;
	int changes() const { return creates + copies + renames + removes + replaces + tag_writes; }
	LocalList* find(const std::string& name);
	std::optional<std::size_t> index_of(const std::string& name) const;
	int count_named(const std::string& name) const;
	std::vector<std::string> names() const;

private:
	void check_owned(std::size_t index, const char* what, bool may_be_released_now = false);
	void check_first_backup(const char* what);
};

struct World {
	unison::Platform& platform;
	std::uint64_t now = 1000;
	std::uint64_t engine_clock = 0;
	std::uint64_t engine_clock_step = 1000;
	unison::Id main_id;
	MainSide main_side;
	unison::MainEngine main_engine;
	std::unique_ptr<unison::MainSession> main_session;
	FollowerSide follower_side;
	unison::FollowerEngine follower_engine;
	std::unique_ptr<unison::FollowerSession> follower_session;
	unison::FollowerSettings settings;
	unison::SyncCounts counts;
	std::vector<std::string> log;
	int fetches = 0;
	int playlists_gone = 0;
	int manifests = 0;
	int most_prepares_in_a_step = 0;
	bool approve_deletions = false;
	bool catch_step_errors = false;
	int step_errors = 0;

	World();
	World(const World&) = delete;
	World& operator=(const World&) = delete;

	void connect();
	void disconnect();
	void reconfigure();
	bool turn();
	void run();
	void settle();

	void main_add(const std::string& name, std::vector<unison::Entry> entries);
	void main_changed(const std::string& name);
	void main_structure_changed();
	void user_edit(const std::string& name, std::vector<unison::Entry> entries);
	void user_undo(const std::string& name, std::vector<unison::Entry> entries);
	void user_redo(const std::string& name, std::vector<unison::Entry> entries);
	void user_rename(const std::string& name, const std::string& new_name);
	void user_remove(const std::string& name);
	void user_restore();
	void user_move(std::size_t from, std::size_t to);
	void answer_deletions(bool delete_them);
	std::string mirrors_differ();

private:
	void user_puts(const std::string& name, std::vector<unison::Entry> entries, unison::EditBy by, bool can_redo);
};

unison::Entry song(const std::string& name);
std::vector<unison::Entry> songs(std::initializer_list<const char*> names);
LocalList own_list(const std::string& name, std::vector<unison::Entry> entries);
LocalList* mirror(World& world, const std::string& name);
unison::MirrorStatus status_of(World& world, const std::string& name);
void set_rules(World& world, bool order, bool removed, bool added);
void add_others(World& world);
void leader_sets(World& world, const std::string& name, std::vector<unison::Entry> entries);

}
