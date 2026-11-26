#include "core/bytes.h"

#include <cstring>

namespace unison {

void ByteWriter::u8(std::uint8_t value) {
	m_out->push_back(value);
}

void ByteWriter::u16(std::uint16_t value) {
	m_out->push_back(static_cast<std::uint8_t>(value));
	m_out->push_back(static_cast<std::uint8_t>(value >> 8));
}

void ByteWriter::u32(std::uint32_t value) {
	for (int shift = 0; shift < 32; shift += 8) m_out->push_back(static_cast<std::uint8_t>(value >> shift));
}

void ByteWriter::u64(std::uint64_t value) {
	for (int shift = 0; shift < 64; shift += 8) m_out->push_back(static_cast<std::uint8_t>(value >> shift));
}

void ByteWriter::varint(std::uint64_t value) {
	while (value >= 0x80) {
		m_out->push_back(static_cast<std::uint8_t>(value | 0x80));
		value >>= 7;
	}
	m_out->push_back(static_cast<std::uint8_t>(value));
}

void ByteWriter::raw(ByteView data) {
	m_out->insert(m_out->end(), data.begin(), data.end());
}

void ByteWriter::text(std::string_view data) {
	const auto* first = reinterpret_cast<const std::uint8_t*>(data.data());
	m_out->insert(m_out->end(), first, first + data.size());
}

Bytes ByteWriter::take() {
	Bytes result = std::move(*m_out);
	m_out->clear();
	return result;
}

bool ByteReader::fail(bool out_of_data) {
	if (!m_failed) m_ran_out = out_of_data;
	m_failed = true;
	return false;
}

bool ByteReader::take(std::size_t count) {
	if (m_failed) return false;
	if (count > remaining()) return fail(true);
	return true;
}

bool ByteReader::u8(std::uint8_t& value) {
	if (!take(1)) return false;
	value = m_data[m_pos++];
	return true;
}

bool ByteReader::u16(std::uint16_t& value) {
	if (!take(2)) return false;
	value = static_cast<std::uint16_t>(m_data[m_pos] | (m_data[m_pos + 1] << 8));
	m_pos += 2;
	return true;
}

bool ByteReader::u32(std::uint32_t& value) {
	if (!take(4)) return false;
	std::uint32_t result = 0;
	for (int i = 0; i < 4; ++i) result |= static_cast<std::uint32_t>(m_data[m_pos + i]) << (8 * i);
	m_pos += 4;
	value = result;
	return true;
}

bool ByteReader::u64(std::uint64_t& value) {
	if (!take(8)) return false;
	std::uint64_t result = 0;
	for (int i = 0; i < 8; ++i) result |= static_cast<std::uint64_t>(m_data[m_pos + i]) << (8 * i);
	m_pos += 8;
	value = result;
	return true;
}

bool ByteReader::varint(std::uint64_t& value) {
	if (m_failed) return false;
	std::uint64_t result = 0;
	std::size_t used = 0;
	for (;;) {
		if (m_pos + used >= m_data.size()) return fail(true);
		const std::uint8_t byte = m_data[m_pos + used];
		if (used == kMaxVarintBytes - 1 && byte > 1) return fail(false);
		result |= static_cast<std::uint64_t>(byte & 0x7F) << (7 * used);
		++used;
		if ((byte & 0x80) == 0) {
			if (byte == 0 && used > 1) return fail(false);
			break;
		}
	}
	m_pos += used;
	value = result;
	return true;
}

bool ByteReader::raw(std::size_t count, ByteView& value) {
	if (!take(count)) return false;
	value = m_data.subspan(m_pos, count);
	m_pos += count;
	return true;
}

bool ByteReader::fill(std::span<std::uint8_t> target) {
	if (!take(target.size())) return false;
	if (!target.empty()) std::memcpy(target.data(), m_data.data() + m_pos, target.size());
	m_pos += target.size();
	return true;
}

bool ByteReader::text(std::size_t count, std::string& value) {
	if (!take(count)) return false;
	value.assign(reinterpret_cast<const char*>(m_data.data() + m_pos), count);
	m_pos += count;
	return true;
}

std::size_t varint_size(std::uint64_t value) {
	std::size_t size = 1;
	while (value >= 0x80) {
		value >>= 7;
		++size;
	}
	return size;
}

}
