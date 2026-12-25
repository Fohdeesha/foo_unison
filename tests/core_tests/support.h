#pragma once

#include "core/bytes.h"
#include "core/local_changes.h"
#include "core/model.h"

#include <cstdint>
#include <memory>
#include <string>
#include <vector>

namespace support {

class Random {
public:
	explicit Random(std::uint64_t seed) : m_state(seed * 2685821657736338717ull + 1442695040888963407ull) {}

	std::uint64_t next() {
		m_state ^= m_state << 13;
		m_state ^= m_state >> 7;
		m_state ^= m_state << 17;
		return m_state;
	}
	std::uint32_t below(std::uint32_t limit) { return limit == 0 ? 0 : static_cast<std::uint32_t>(next() % limit); }
	std::uint8_t byte() { return static_cast<std::uint8_t>(next() >> 24); }
	unison::Bytes bytes(std::size_t count) {
		unison::Bytes result(count);
		for (auto& value : result) value = byte();
		return result;
	}

private:
	std::uint64_t m_state;
};

unison::Bytes hex(const std::string& text);
unison::Id id_of(std::uint8_t fill);
unison::ContentHash hash_of(std::uint8_t fill);
std::vector<unison::Entry> sample_entries(std::size_t count, std::uint64_t seed = 1);
std::shared_ptr<const unison::PlaylistContent> content_of(std::vector<unison::Entry> entries);
std::vector<unison::Entry> merged(const std::vector<unison::Entry>& current, const std::vector<unison::Entry>& leader, unison::LocalChanges& local);

}
