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

struct NotWanted {
	Id id;
	std::string name;
	friend bool operator==(const NotWanted&, const NotWanted&) = default;
};

enum class ClashChoice { keep_mine, replace_mine, do_not_mirror };

struct Clash {
	Id id;
	std::string name;
	std::uint32_t main_entries = 0;
	std::size_t local_entries = 0;
	std::size_t ordinal = 0;
	ContentHash local_hash;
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

	bool any() const { return created + updated + renamed + deleted + adopted + split + repaired > 0; }
};

struct FollowerSettings {
	Id main_id;
	std::vector<std::string> ignore_names;
	bool deleted_mirrors_return = false;
};

class FollowerEngine {
public:
	FollowerEngine(Platform& platform, PlaylistHost& host) : m_platform(platform), m_host(host) {}

	void configure(const FollowerSettings& settings, std::vector<NotWanted> not_wanted);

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

	bool step();
	bool has_work() const;
	bool settled() const;
	std::optional<Id> take_fetch();
	bool take_edit_timer_wanted();
	bool take_retry_wanted();
	bool take_not_wanted_changed();
	SyncCounts take_counts();
	std::vector<std::string> take_log();

	const std::vector<Clash>& clashes() const { return m_clashes; }
	const std::vector<PendingDeletion>& pending_deletions() const { return m_pending_deletions; }
	const std::vector<NotWanted>& not_wanted() const { return m_not_wanted; }
	std::size_t mirror_count();
	bool is_connected() const { return m_connected; }
	const char* last_step() const { return m_last_step; }

private:
	enum class Phase { idle, normalize, entries, deletions };
	enum class SplitResult { clean, split, failed };

	struct Found {
		std::size_t index = 0;
		LocalPlaylist info;
	};

	struct Arrived {
		Id id;
		ContentHash hash;
		std::vector<Entry> entries;
		bool prepared = false;
		ContentDifference planned;
		std::size_t prepared_count = 0;
	};

	bool mine(const LocalPlaylist& playlist) const;
	bool ignored(std::string_view name) const;
	bool not_wanted_contains(const Id& id) const;
	std::optional<Found> find_mirror(const Id& id);
	std::optional<Found> find_candidate(const std::string& name, std::size_t ordinal);
	std::optional<Found> find_orphan(const ManifestEntry& entry);
	bool listed(const Id& id) const;
	std::vector<std::string> all_names();
	void request_pass();
	void want_fetch(const Id& id);
	void note(std::string text);
	void refused(const char* what, const std::string& name);
	void split_failed(const Id& id);

	SplitResult ensure_split(const Found& found, std::vector<Entry>* current = nullptr);
	void apply_step();
	void split_step();
	void verify_step();
	void pass_step();
	void normalize();
	bool entry_step(const ManifestEntry& entry);
	void plan_deletions();
	void delete_step();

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
	std::map<std::string, std::size_t> m_clash_ordinals;
	std::vector<Clash> m_new_clashes;
	std::vector<Clash> m_clashes;

	std::vector<Id> m_unverified;
	std::vector<Id> m_edited;
	std::vector<Id> m_split_later;
	bool m_edit_due = false;
	bool m_edit_timer_wanted = false;
	bool m_retry_wanted = false;

	std::deque<Id> m_fetch_queue;
	std::optional<Id> m_fetch_outstanding;
	std::optional<Arrived> m_arrived;

	std::deque<Id> m_delete_queue;
	std::vector<PendingDeletion> m_pending_deletions;
	std::vector<Id> m_approved_deletions;
	bool m_hold = false;

	SyncCounts m_counts;
	std::vector<std::string> m_log;
	const char* m_last_step = "nothing";
};

}
