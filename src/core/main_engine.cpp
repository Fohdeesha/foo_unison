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

bool MainEngine::synced(const MainPlaylist& playlist) const {
	return !playlist.autoplaylist && !playlist.from_follower && !m_ignore.contains(m_platform, playlist.name);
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
		if (!synced(playlist) || !playlist.id || playlist.id->is_zero()) continue;
		const auto owner = owners.find(*playlist.id);
		if (owner == owners.end()) owners.emplace(*playlist.id, index);
		else if (preference(*playlist.id, index) > preference(*playlist.id, owner->second)) owner->second = index;
	}
	std::vector<Id> seen;
	for (std::size_t index = 0; index < count; ++index) {
		const MainPlaylist& playlist = playlists[index];
		if (!synced(playlist)) continue;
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
		m_listed.push_back(Listed{id, bad_name ? name_within_limit(playlist.name) : playlist.name, index, bad_name});
	}
	for (auto cached = m_cache.begin(); cached != m_cache.end();) {
		if (std::find(seen.begin(), seen.end(), cached->first) == seen.end()) cached = m_cache.erase(cached);
		else ++cached;
	}
	m_cursor = 0;
	m_phase = Phase::hash;
}

void MainEngine::hash_one() {
	while (m_cursor < m_listed.size() && m_cache.count(m_listed[m_cursor].id) > 0) ++m_cursor;
	if (m_cursor == m_listed.size()) {
		m_phase = Phase::build;
		return;
	}
	const Listed& listed = m_listed[m_cursor];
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
	std::vector<Entry> entries = m_host.entries(listed.index);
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
		const auto cached = m_cache.find(listed.id);
		if (cached == m_cache.end()) continue;
		if (listed.held || !cached->second.sendable) next->entries.push_back(ManifestEntry{listed.id, ContentHash(), 0, Id(), listed.name, kEntryHeld});
		else next->entries.push_back(ManifestEntry{listed.id, cached->second.hash, cached->second.entries, Id(), listed.name});
	}
	if (m_manifest && m_manifest->entries == next->entries) return;
	next->generation = m_manifest ? m_manifest->generation + 1 : 1;
	Bytes scratch;
	if (!encode_frame(*next, scratch)) {
		note("there are too many playlists to list in one message; the list was not updated");
		return;
	}
	m_manifest = std::move(next);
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

std::optional<std::vector<Entry>> MainEngine::read(const Id& id) {
	const std::size_t count = m_host.count();
	for (std::size_t index = 0; index < count; ++index) {
		const MainPlaylist playlist = m_host.describe(index);
		if (playlist.id != std::optional<Id>(id)) continue;
		if (!synced(playlist)) return std::nullopt;
		std::vector<Entry> entries = m_host.entries(index);
		store_as_saved(entries);
		return entries;
	}
	return std::nullopt;
}

ShareStatus MainEngine::status_of(const MainPlaylist& playlist) const {
	if (playlist.autoplaylist) return ShareStatus::autoplaylist;
	if (playlist.from_follower) return ShareStatus::from_follower;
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
