#include "core/main_engine.h"

#include "core/entry_codec.h"
#include "core/messages.h"

#include <algorithm>

namespace unison {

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
	m_listed.clear();
	std::vector<Id> seen;
	const std::size_t count = m_host.count();
	for (std::size_t index = 0; index < count; ++index) {
		const MainPlaylist playlist = m_host.describe(index);
		if (!synced(playlist)) continue;
		if (playlist.name.size() > kMaxNameBytes || playlist.name.find('\0') != std::string::npos) {
			note("\"" + playlist.name.substr(0, 60) + "\" is not shared: its name is too long");
			continue;
		}
		Id id;
		if (playlist.id && !playlist.id->is_zero() && std::find(seen.begin(), seen.end(), *playlist.id) == seen.end()) {
			id = *playlist.id;
		} else {
			id = random_id(m_platform);
			if (!m_host.set_id(index, id)) {
				note("\"" + playlist.name + "\" could not be given an id and is not shared yet");
				continue;
			}
		}
		seen.push_back(id);
		m_listed.push_back(Listed{id, playlist.name, index});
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
		m_scan_requested = true;
		m_phase = Phase::idle;
		return;
	}
	const std::vector<Entry> entries = m_host.entries(listed.index);
	Cached cached;
	cached.sendable = entries.size() <= kMaxPlaylistEntries && std::all_of(entries.begin(), entries.end(), [](const Entry& entry) { return valid_path(entry.path); });
	if (cached.sendable) {
		cached.hash = content_hash(m_platform, entries);
		cached.entries = static_cast<std::uint32_t>(entries.size());
	} else {
		note("\"" + listed.name + "\" is not shared: it holds a track location that cannot be sent");
	}
	m_cache[listed.id] = cached;
	++m_cursor;
}

void MainEngine::build() {
	m_phase = Phase::idle;
	auto next = std::make_shared<Manifest>();
	for (const Listed& listed : m_listed) {
		const auto cached = m_cache.find(listed.id);
		if (cached == m_cache.end() || !cached->second.sendable) continue;
		next->entries.push_back(ManifestEntry{listed.id, cached->second.hash, cached->second.entries, Id(), listed.name});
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
		scan();
	} else if (m_phase == Phase::hash) {
		hash_one();
	} else if (m_phase == Phase::build) {
		build();
	}
	return has_work();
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
		return m_host.entries(index);
	}
	return std::nullopt;
}

std::vector<std::string> MainEngine::take_log() {
	std::vector<std::string> log;
	log.swap(m_log);
	return log;
}

}
