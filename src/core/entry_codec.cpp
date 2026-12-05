#include "core/entry_codec.h"

#include <algorithm>

namespace unison {

namespace {

constexpr std::size_t kLongestEncodedEntry = 3 * kMaxVarintBytes + kMaxPathBytes;

std::size_t varint_bytes(std::uint64_t value) {
	std::size_t bytes = 1;
	while (value >= 0x80) {
		value >>= 7;
		++bytes;
	}
	return bytes;
}

}

bool expansion_allowed(std::size_t path_bytes, std::size_t encoded_bytes) {
	return path_bytes <= kFreeExpansionBytes || (path_bytes - kFreeExpansionBytes) / kMostExpansion < encoded_bytes;
}

bool valid_path(std::string_view path) {
	return !path.empty() && path.size() <= kMaxPathBytes && path.find('\0') == std::string_view::npos;
}

bool can_send(const std::vector<Entry>& entries) {
	if (entries.size() > kMaxPlaylistEntries) return false;
	std::size_t total = 0;
	std::size_t encoded = 0;
	const std::string* previous = nullptr;
	for (const Entry& entry : entries) {
		if (!valid_path(entry.path)) return false;
		total += entry.path.size();
		if (total > kMaxPlaylistPathBytes) return false;
		std::size_t shared = 0;
		if (previous) {
			const std::size_t limit = (std::min)(previous->size(), entry.path.size());
			while (shared < limit && (*previous)[shared] == entry.path[shared]) ++shared;
		}
		encoded += varint_bytes(shared) + varint_bytes(entry.path.size() - shared) + (entry.path.size() - shared) + varint_bytes(entry.subsong);
		if (!expansion_allowed(total, encoded)) return false;
		previous = &entry.path;
	}
	return true;
}

std::string name_within_limit(const std::string& name) {
	std::string result = name.substr(0, name.find('\0'));
	if (result.size() <= kMaxNameBytes) return result;
	std::size_t cut = kMaxNameBytes;
	while (cut > 0 && (static_cast<unsigned char>(result[cut]) & 0xC0) == 0x80) --cut;
	result.resize(cut);
	return result;
}

void EntryEncoder::append(const Entry& entry, Bytes& out) {
	const std::size_t limit = (std::min)(m_previous.size(), entry.path.size());
	std::size_t shared = 0;
	while (shared < limit && m_previous[shared] == entry.path[shared]) ++shared;
	ByteWriter writer(out);
	writer.varint(shared);
	writer.varint(entry.path.size() - shared);
	writer.text(std::string_view(entry.path).substr(shared));
	writer.varint(entry.subsong);
	m_previous = entry.path;
}

bool EntryDecoder::parse(ByteView data, std::size_t& consumed, std::vector<Entry>& out) {
	consumed = 0;
	while (consumed < data.size()) {
		ByteReader reader(data.subspan(consumed));
		std::uint64_t shared = 0;
		std::uint64_t rest_size = 0;
		std::uint64_t subsong = 0;
		ByteView rest;
		const bool read = reader.varint(shared) && reader.varint(rest_size) && rest_size <= kMaxPathBytes && reader.raw(static_cast<std::size_t>(rest_size), rest) && reader.varint(subsong);
		if (!read) {
			if (reader.ran_out()) return true;
			return false;
		}
		if (shared > m_previous.size() || shared + rest_size > kMaxPathBytes || subsong > 0xFFFFFFFFull) return false;
		if (m_count >= m_expected) return false;
		Entry entry;
		entry.path.reserve(static_cast<std::size_t>(shared + rest_size));
		entry.path.assign(m_previous, 0, static_cast<std::size_t>(shared));
		entry.path.append(reinterpret_cast<const char*>(rest.data()), rest.size());
		entry.subsong = static_cast<std::uint32_t>(subsong);
		if (!valid_path(entry.path)) return false;
		m_path_bytes += entry.path.size();
		if (m_path_bytes > kMaxPlaylistPathBytes) return false;
		m_encoded_bytes += reader.position();
		if (!expansion_allowed(m_path_bytes, m_encoded_bytes)) return false;
		m_previous = entry.path;
		out.push_back(std::move(entry));
		++m_count;
		consumed += reader.position();
	}
	return true;
}

bool EntryDecoder::feed(ByteView data, std::vector<Entry>& out) {
	if (m_invalid) return false;
	std::size_t consumed = 0;
	if (m_pending.empty()) {
		if (!parse(data, consumed, out)) {
			m_invalid = true;
			return false;
		}
		m_pending.assign(data.begin() + static_cast<std::ptrdiff_t>(consumed), data.end());
	} else {
		m_pending.insert(m_pending.end(), data.begin(), data.end());
		if (!parse(m_pending, consumed, out)) {
			m_invalid = true;
			return false;
		}
		m_pending.erase(m_pending.begin(), m_pending.begin() + static_cast<std::ptrdiff_t>(consumed));
	}
	if (m_pending.size() > kLongestEncodedEntry) {
		m_invalid = true;
		return false;
	}
	return true;
}

}
