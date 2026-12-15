#pragma once

#include "core/mirror.h"
#include "core/model.h"
#include "core/platform.h"

#include <deque>
#include <map>
#include <optional>
#include <string>
#include <vector>

namespace unison {

inline constexpr std::size_t kPrepareChunk = 4000;
inline constexpr std::uint64_t kTrustedBackups = 10;
inline constexpr std::size_t kSplitsBeforeLeftAlone = 3;
inline constexpr std::uint64_t kSplitWindowMs = 600000;

struct NotWanted {
	Id id;
	std::string name;
	Id main_id;
	friend bool operator==(const NotWanted&, const NotWanted&) = default;
};

struct MirrorsAtStop {
	Id main_id;
	std::vector<NotWanted> mirrors;
};

MirrorsAtStop mirrors_at_stop(PlaylistHost& host, const Id& main_id);
std::vector<NotWanted> gone_while_away(const MirrorsAtStop& record, PlaylistHost& host, const Id& main_id, const std::vector<NotWanted>& not_wanted);

enum class ClashChoice { keep_mine, replace_mine, do_not_mirror };

struct Clash {
	Id id;
	std::string name;
	std::uint32_t main_entries = 0;
	std::size_t local_entries = 0;
	ContentHash local_hash;
	std::size_t local_index = 0;
};

struct PendingDeletion {
	Id id;
	std::string name;
};

struct SyncCounts {
	unsigned created = 0;
	unsigned updated = 0;
	unsigned renamed = 0;
	unsigned deleted = 0;
	unsigned adopted = 0;
	unsigned split = 0;
	unsigned repaired = 0;
	unsigned kept = 0;

	bool any() const { return created + updated + renamed + deleted + adopted + split + repaired + kept > 0; }
};

enum class MirrorStatus { own, synced, edited, offline, locked, left_alone, leader_holds, never_sync, clash, deleted_on_leader };

struct FollowerSettings {
	Id main_id;
	std::vector<std::string> ignore_names;
	bool deleted_mirrors_return = false;
	LocalRules rules;
};

class FollowerEngine {
public:
	FollowerEngine(Platform& platform, PlaylistHost& host) : m_platform(platform), m_host(host) {}

	void configure(const FollowerSettings& settings, std::vector<NotWanted> not_wanted);
	void require_first_backup();

	void connected();
	void disconnected();
	void manifest_received(Manifest manifest);
	void playlist_received(const Id& id, const ContentHash& hash, std::vector<Entry> entries);
	void playlist_gone(const Id& id);

	void mirror_touched(const Id& playlist_id);
	void mirror_removed_by_user(const MirrorTag& tag);
	void playlists_changed();
	void edit_timer_fired();
	void retry_timer_fired();

	bool resolve_clash(const Id& id, ClashChoice choice);
	void resolve_deletions(bool delete_them, const std::vector<Id>& shown);
	void mirror_again(const Id& id);
	void verify_all();
	std::size_t use_leader_order();
	std::size_t make_exact_copies();
	std::size_t revert_to_leader(const std::vector<Id>& ids);
	bool revertible(const LocalPlaylist& playlist) const;

	bool step();
	void clock(std::uint64_t now_ms) { m_now = now_ms; }
	std::vector<std::string> left_alone() const;
	bool has_work() const;
	bool settled() const;
	std::optional<Id> take_fetch();
	bool take_edit_timer_wanted();
	bool take_retry_wanted();
	bool take_not_wanted_changed();
	bool take_first_backup_written();
	SyncCounts take_counts();
	std::vector<std::string> take_log();

	bool saving_backup() const { return m_backup.has_value(); }
	bool waiting_for_first_backup() const { return m_first_backup != FirstBackup::not_needed; }
	bool backup_failing() const { return m_backup_failing; }

	const std::vector<Clash>& clashes() const { return m_clashes; }
	const std::vector<PendingDeletion>& pending_deletions() const { return m_pending_deletions; }
	const std::vector<NotWanted>& not_wanted() const { return m_not_wanted; }
	std::size_t mirror_count();
	MirrorStatus status_of(std::size_t index, const LocalPlaylist& playlist);
	bool is_connected() const { return m_connected; }
	const char* last_step() const { return m_last_step; }

private:
	enum class Phase { idle, normalize, entries, deletions };
	enum class SplitResult { clean, split, failed, deferred };
	enum class FirstBackup { not_needed, needed, failed };
	enum class BackupFor { everything, takeovers, deletions, resets };

	struct SavedContent {
		Id id;
		std::string name;
		ContentHash hash;
		friend bool operator==(const SavedContent&, const SavedContent&) = default;
	};

	struct PendingBackup {
		std::uint64_t ticket = 0;
		BackupFor purpose = BackupFor::everything;
		std::vector<Id> ids;
		std::vector<ContentHash> hashes;
		std::vector<SavedContent> contents;
	};

	struct Takeover {
		Id id;
		std::string name;
		ContentHash local_hash;
		bool fetch = false;
		bool counted = false;
		bool saved = false;
		bool dropped = false;
	};

	struct Found {
		std::size_t index = 0;
		LocalPlaylist info;
	};

	struct Arrived {
		Id id;
		ContentHash hash;
		std::vector<Entry> entries;
		bool stored_otherwise = false;
		bool prepared = false;
		ContentDifference planned;
		std::size_t prepared_count = 0;
		bool exact = true;
		std::vector<Entry> target;
		std::vector<std::uint64_t> target_keys;
		std::vector<std::uint64_t> leader_keys;
		LocalChanges local;

		const std::vector<Entry>& wanted() const { return exact ? entries : target; }
	};

	bool mine(const LocalPlaylist& playlist) const;
	bool ignored(std::string_view name) const;
	bool not_wanted_contains(const Id& id) const;
	std::optional<Found> find_mirror(const Id& id);
	std::optional<Found> find_candidate(const ManifestEntry& entry);
	std::optional<std::size_t> find_by_content(const std::string& name, const ContentHash& hash, const std::vector<std::size_t>& taken);
	std::optional<Found> find_orphan(const ManifestEntry& entry);
	bool takeover_pending(const Id& id) const;
	bool waiting_as_clash(std::size_t index, const LocalPlaylist& playlist);
	bool listed(const Id& id) const;
	std::vector<std::string> all_names();
	void request_pass();
	void want_fetch(const Id& id);
	void note(std::string text);
	void refused(const char* what, const std::string& name);
	void split_failed(const Id& id);

	SplitResult ensure_split(const Found& found, std::vector<Entry>* current = nullptr, ContentHash* current_hash = nullptr, std::vector<std::uint64_t>* current_keys = nullptr);
	bool keep_local_edit(const Found& found, MirrorTag& tag, const std::vector<Entry>& entries, const ContentHash& hash);
	void keep_name_as_stored(std::size_t index, MirrorTag& tag);
	void note_locked(const Found& found);
	bool leave_alone(const Found& found);
	void count_split(const MirrorTag& tag);
	void reset_step();
	void apply_step();
	void drop_failed_arrival();
	void skip_failed_pass_step();
	void split_step();
	void verify_step();
	void pass_step();
	void normalize();
	bool entry_step(const ManifestEntry& entry);
	void plan_deletions();
	void delete_step();
	void clear_delete_queue();
	void save_deletions();
	void takeover_step();
	void save_takeovers();
	bool record_step();
	void first_backup_step();
	void start_backup(const std::vector<std::size_t>& indices, BackupReason reason, BackupFor purpose, std::vector<Id> ids, std::vector<ContentHash> hashes);
	bool already_saved(const SavedContent& content) const;
	void remember_saved(SavedContent content);
	bool backup_finished();
	void backup_written(const PendingBackup& backup);
	void backup_failed(BackupFor purpose, std::size_t count);

	Platform& m_platform;
	PlaylistHost& m_host;
	FollowerSettings m_settings;
	IgnoreList m_ignore;
	std::vector<NotWanted> m_not_wanted;
	bool m_not_wanted_changed = false;

	bool m_connected = false;
	std::optional<Manifest> m_manifest;
	bool m_pass_requested = false;
	Phase m_phase = Phase::idle;
	std::size_t m_cursor = 0;
	std::vector<std::size_t> m_claimed;
	std::vector<Clash> m_new_clashes;
	std::vector<Clash> m_clashes;

	std::vector<Id> m_unverified;
	std::vector<Id> m_edited;
	std::vector<Id> m_split_later;
	bool m_edit_due = false;
	bool m_edit_timer_wanted = false;
	bool m_retry_wanted = false;

	std::deque<Id> m_fetch_queue;
	std::vector<Id> m_fresh;
	std::optional<Id> m_fetch_outstanding;
	std::optional<Arrived> m_arrived;

	std::deque<Id> m_delete_queue;
	std::vector<Id> m_saved_deletions;
	std::vector<PendingDeletion> m_pending_deletions;
	std::vector<Id> m_approved_deletions;
	bool m_hold = false;

	std::vector<Takeover> m_takeovers;
	std::vector<Id> m_resets;
	std::vector<Id> m_kept_before_deleting;
	std::vector<Id> m_locked_noted;
	std::map<Id, ContentHash> m_copied;
	std::map<Id, std::deque<std::uint64_t>> m_split_times;
	std::vector<std::pair<Id, std::string>> m_left_alone;
	std::uint64_t m_now = 0;
	std::map<Id, std::vector<std::uint64_t>> m_shown;
	std::map<Id, std::string> m_asked_names;
	std::size_t m_recorded = 0;
	FirstBackup m_first_backup = FirstBackup::not_needed;
	bool m_first_backup_written = false;
	std::optional<PendingBackup> m_backup;
	bool m_backup_failing = false;
	std::deque<std::pair<std::uint64_t, SavedContent>> m_saved_content;
	std::uint64_t m_backups_written = 0;

	SyncCounts m_counts;
	std::vector<std::string> m_log;
	const char* m_last_step = "nothing";
};

}
