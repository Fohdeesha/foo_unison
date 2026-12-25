#pragma once

#include "core/mirror.h"
#include "core/model.h"
#include "core/platform.h"

#include <map>
#include <memory>
#include <optional>
#include <string>
#include <vector>

namespace unison {

inline constexpr int kLostIdsBeforeWaiting = 3;

struct MainPlaylist {
	std::string name;
	bool autoplaylist = false;
	std::optional<Id> id;
};

enum class ShareStatus { shared, autoplaylist, never_sync, name_too_long, cannot_send };

class MainHost {
public:
	virtual ~MainHost() = default;
	virtual std::size_t count() = 0;
	virtual MainPlaylist describe(std::size_t index) = 0;
	virtual std::vector<Entry> entries(std::size_t index) = 0;
	virtual bool set_id(std::size_t index, const Id& id) = 0;
};

class MainEngine {
public:
	MainEngine(Platform& platform, MainHost& host) : m_platform(platform), m_host(host) {}

	void configure(const std::vector<std::string>& ignore_names);
	void rescan();
	void content_changed(const Id& id);

	bool step();
	bool has_work() const { return m_phase != Phase::idle || m_scan_requested; }

	std::shared_ptr<const Manifest> manifest() const { return m_manifest; }
	bool take_manifest_changed();
	bool take_retry_wanted();
	std::shared_ptr<const PlaylistContent> read(const Id& id);
	ShareStatus status_of(const MainPlaylist& playlist) const;
	std::vector<std::string> take_log();

private:
	enum class Phase { idle, hash, build };

	struct Listed {
		Id id;
		std::string name;
		std::size_t index = 0;
		std::uint8_t flags = 0;
	};

	struct Cached {
		ContentHash hash;
		std::uint32_t entries = 0;
		bool sendable = true;
	};

	bool shared(const MainPlaylist& playlist) const;
	std::optional<std::size_t> row_of(const Id& id);
	void scan();
	void hash_one();
	void build();
	void note(std::string text);

	Platform& m_platform;
	MainHost& m_host;
	IgnoreList m_ignore;
	Phase m_phase = Phase::idle;
	bool m_scan_requested = false;
	std::vector<Listed> m_listed;
	std::size_t m_cursor = 0;
	std::map<Id, Cached> m_cache;
	std::shared_ptr<const Manifest> m_manifest;
	bool m_changed = false;
	bool m_send_again = false;
	bool m_retry_wanted = false;
	int m_lost_ids = 0;
	std::vector<std::string> m_log;
	std::vector<std::string> m_reported;
};

}
