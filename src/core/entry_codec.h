#pragma once

#include "core/bytes.h"
#include "core/model.h"

#include <string>
#include <vector>

namespace unison {

class EntryEncoder {
public:
	void append(const Entry& entry, Bytes& out);

private:
	std::string m_previous;
};

class EntryDecoder {
public:
	explicit EntryDecoder(std::uint32_t expected_total) : m_expected(expected_total) {}

	bool feed(ByteView data, std::vector<Entry>& out);
	bool complete() const { return !m_invalid && m_pending.empty() && m_count == m_expected; }
	bool invalid() const { return m_invalid; }
	std::uint32_t count() const { return m_count; }

private:
	bool parse(ByteView data, std::size_t& consumed, std::vector<Entry>& out);

	std::uint32_t m_expected;
	std::uint32_t m_count = 0;
	std::size_t m_path_bytes = 0;
	std::size_t m_encoded_bytes = 0;
	bool m_invalid = false;
	std::string m_previous;
	Bytes m_pending;
};

bool valid_path(std::string_view path);
bool can_send(const std::vector<Entry>& entries);
bool expansion_allowed(std::size_t path_bytes, std::size_t encoded_bytes);
std::string name_within_limit(const std::string& name);

}
