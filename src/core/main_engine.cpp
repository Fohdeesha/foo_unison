#include "core/main_engine.h"

#include "core/entry_codec.h"
#include "core/messages.h"

#include <algorithm>

namespace unison {

namespace {

bool name_unsendable(const std::string& name) {
	return name.size() > kMaxNameBytes || name.find('\0') != std::string::npos;
}

}

void MainEngine::configure(const std::vector<std::string>& ignore_names) {
	m_ignore = IgnoreList(m_platform, ignore_names);
	rescan();
}

void MainEngine::rescan() {
	m_scan_requested = true;
}

void MainEngine::content_changed(const Id& id) {
	m_cache.erase(id);
	m_scan_requested = true;
}

void MainEngine::note(std::string text) {
	if (std::find(m_reported.begin(), m_reported.end(), text) != m_reported.end()) return;
	if (m_reported.size() < 200) m_reported.push_back(text);
	if (m_log.size() < 200) m_log.push_back(std::move(text));
}

bool MainEngine::shared(const MainPlaylist& playlist) const {
	return !playlist.autoplaylist && !m_ignore.contains(m_platform, playlist.name);
}

void MainEngine::scan() {
	const std::vector<Listed> previous = std::move(m_listed);
	m_listed.clear();
	const std::size_t count = m_host.count();
	std::vector<MainPlaylist> playlists;
	playlists.reserve(count);
	std::map<Id, std::size_t> owners;
	const auto preference = [&previous, &playlists](const Id& id, std::size_t index) {
		const auto before = std::find_if(previous.begin(), previous.end(), [&id](const Listed& item) { return item.id == id; });
		if (before == previous.end()) return 0;
		return (before->name == playlists[index].name ? 2 : 0) + (before->index == index ? 1 : 0);
	};
	for (std::size_t index = 0; index < count; ++index) {
		playlists.push_back(m_host.describe(index));
		const MainPlaylist& playlist = playlists.back();
		if (!shared(playlist) || !playlist.id || playlist.id->is_zero()) continue;
		const auto owner = owners.find(*playlist.id);
		if (owner == owners.end()) owners.emplace(*playlist.id, index);
		else if (preference(*playlist.id, index) > preference(*playlist.id, owner->second)) owner->second = index;
	}
	std::vector<Id> seen;
	for (std::size_t index = 0; index < count; ++index) {
		const MainPlaylist& playlist = playlists[index];
		if (!shared(playlist)) continue;
		const bool owned = playlist.id && !playlist.id->is_zero() && owners.at(*playlist.id) == index;
		const bool bad_name = name_unsendable(playlist.name);
		if (bad_name) {
			note("\"" + name_within_limit(playlist.name).substr(0, 60) + "\" cannot be sent to followers: its name is too long" + std::string(owned ? "; they keep their copy as it is" : ""));
			if (!owned) continue;
		}
		Id id;
		if (owned) {
			id = *playlist.id;
		} else {
			id = random_id(m_platform);
			if (!m_host.set_id(index, id)) {
				note("\"" + playlist.name + "\" could not be given an id and is not shared yet; trying again in 30 seconds");
				m_retry_wanted = true;
				continue;
			}
		}
		seen.push_back(id);
		m_listed.push_back(Listed{id, bad_name ? name_within_limit(playlist.name) : playlist.name, index, bad_name ? kEntryHeld : std::uint8_t{0}});
	}
	for (std::size_t index = 0; index < count; ++index) {
		const MainPlaylist& playlist = playlists[index];
		if (shared(playlist) || !playlist.id || playlist.id->is_zero() || std::find(seen.begin(), seen.end(), *playlist.id) != seen.end()) continue;
		seen.push_back(*playlist.id);
		m_listed.push_back(Listed{*playlist.id, std::string(), index, static_cast<std::uint8_t>(kEntryHeld | kEntryNotShared)});
	}
	for (auto cached = m_cache.begin(); cached != m_cache.end();) {
		if (std::find(seen.begin(), seen.end(), cached->first) == seen.end()) cached = m_cache.erase(cached);
		else ++cached;
	}
	m_cursor = 0;
	m_phase = Phase::hash;
}

void MainEngine::hash_one() {
	while (m_cursor < m_listed.size() && (m_listed[m_cursor].flags != 0 || m_cache.count(m_listed[m_cursor].id) > 0)) ++m_cursor;
	if (m_cursor == m_listed.size()) {
		m_phase = Phase::build;
		return;
	}
	Listed& listed = m_listed[m_cursor];
	if (listed.index >= m_host.count() || m_host.describe(listed.index).id != std::optional<Id>(listed.id)) {
		m_phase = Phase::idle;
		if (++m_lost_ids < kLostIdsBeforeWaiting) {
			m_scan_requested = true;
			return;
		}
		m_lost_ids = 0;
		note("the ids of shared playlists keep disappearing (another component may be removing them); the list is checked again in 30 seconds");
		m_retry_wanted = true;
		return;
	}
	std::vector<Entry> entries;
	try {
		entries = m_host.entries(listed.index);
	} catch (...) {
		note("\"" + listed.name + "\" could not be read, so followers keep their copy as it is; it is tried again every 30 seconds");
		listed.flags = kEntryHeld;
		m_retry_wanted = true;
		++m_cursor;
		return;
	}
	store_as_saved(entries);
	Cached cached;
	cached.sendable = can_send(entries);
	if (cached.sendable) {
		cached.hash = content_hash(m_platform, entries);
		cached.entries = static_cast<std::uint32_t>(entries.size());
	} else {
		note("\"" + listed.name + "\" cannot be sent to followers (too many tracks, or a track location that is too long); they keep their copy as it is");
	}
	m_cache[listed.id] = cached;
	++m_cursor;
}

void MainEngine::build() {
	m_phase = Phase::idle;
	m_lost_ids = 0;
	auto next = std::make_shared<Manifest>();
	for (const Listed& listed : m_listed) {
		ManifestEntry entry;
		entry.id = listed.id;
		entry.name = listed.name;
		entry.flags = listed.flags;
		if (entry.flags == 0) {
			const auto cached = m_cache.find(listed.id);
			if (cached == m_cache.end()) continue;
			if (cached->second.sendable) {
				entry.hash = cached->second.hash;
				entry.entry_count = cached->second.entries;
			} else {
				entry.flags = kEntryHeld;
			}
		}
		next->entries.push_back(std::move(entry));
	}
	if (m_manifest && m_manifest->entries == next->entries && !m_send_again) return;
	next->generation = m_manifest ? m_manifest->generation + 1 : 1;
	if (!fits_in_a_frame(*next)) {
		note("there are too many playlists to list in one message; the list was not updated");
		return;
	}
	m_manifest = std::move(next);
	m_send_again = false;
	m_changed = true;
}

bool MainEngine::step() {
	if (m_scan_requested) {
		m_scan_requested = false;
		try {
			scan();
		} catch (...) {
			m_scan_requested = true;
			throw;
		}
	} else if (m_phase == Phase::hash) {
		hash_one();
	} else if (m_phase == Phase::build) {
		build();
	}
	return has_work();
}

bool MainEngine::take_retry_wanted() {
	const bool wanted = m_retry_wanted;
	m_retry_wanted = false;
	return wanted;
}

bool MainEngine::take_manifest_changed() {
	const bool changed = m_changed;
	m_changed = false;
	return changed;
}

std::optional<std::size_t> MainEngine::row_of(const Id& id) {
	const std::size_t count = m_host.count();
	const auto holds = [this, &id](std::size_t index) {
		const MainPlaylist playlist = m_host.describe(index);
		return playlist.id == std::optional<Id>(id) && shared(playlist);
	};
	const auto listed = std::find_if(m_listed.begin(), m_listed.end(), [&id](const Listed& item) { return item.id == id; });
	if (listed != m_listed.end() && listed->index < count && holds(listed->index)) return listed->index;
	for (std::size_t index = 0; index < count; ++index) {
		if (holds(index)) return index;
	}
	return std::nullopt;
}

std::shared_ptr<const PlaylistContent> MainEngine::read(const Id& id) {
	const auto index = row_of(id);
	if (!index) return nullptr;
	auto content = std::make_shared<PlaylistContent>();
	content->entries = m_host.entries(*index);
	store_as_saved(content->entries);
	if (!can_send(content->entries)) return nullptr;
	content->hash = content_hash(m_platform, content->entries);
	if (m_manifest) {
		const auto listed = std::find_if(m_manifest->entries.begin(), m_manifest->entries.end(), [&id](const ManifestEntry& entry) { return entry.id == id; });
		if (listed != m_manifest->entries.end() && listed->hash != content->hash) m_send_again = true;
	}
	return content;
}

ShareStatus MainEngine::status_of(const MainPlaylist& playlist) const {
	if (playlist.autoplaylist) return ShareStatus::autoplaylist;
	if (m_ignore.contains(m_platform, playlist.name)) return ShareStatus::never_sync;
	if (name_unsendable(playlist.name)) return ShareStatus::name_too_long;
	if (playlist.id) {
		const auto cached = m_cache.find(*playlist.id);
		if (cached != m_cache.end() && !cached->second.sendable) return ShareStatus::cannot_send;
	}
	return ShareStatus::shared;
}

std::vector<std::string> MainEngine::take_log() {
	std::vector<std::string> log;
	log.swap(m_log);
	return log;
}

}
