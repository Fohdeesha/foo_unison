#pragma once

#include <cstddef>
#include <cstdint>
#include <span>
#include <string>
#include <string_view>
#include <vector>

namespace unison {

using Bytes = std::vector<std::uint8_t>;
using ByteView = std::span<const std::uint8_t>;

inline constexpr std::size_t kMaxVarintBytes = 10;

inline ByteView as_bytes(std::string_view text) {
	return ByteView(reinterpret_cast<const std::uint8_t*>(text.data()), text.size());
}

class ByteWriter {
public:
	ByteWriter() = default;
	explicit ByteWriter(Bytes& target) : m_out(&target) {}
	ByteWriter(const ByteWriter&) = delete;
	ByteWriter& operator=(const ByteWriter&) = delete;

	void u8(std::uint8_t value);
	void u16(std::uint16_t value);
	void u32(std::uint32_t value);
	void u64(std::uint64_t value);
	void varint(std::uint64_t value);
	void raw(ByteView data);
	void text(std::string_view data);

	std::size_t size() const { return m_out->size(); }
	const Bytes& bytes() const { return *m_out; }
	Bytes take();

private:
	Bytes m_own;
	Bytes* m_out = &m_own;
};

class ByteReader {
public:
	explicit ByteReader(ByteView data) : m_data(data) {}

	bool u8(std::uint8_t& value);
	bool u16(std::uint16_t& value);
	bool u32(std::uint32_t& value);
	bool u64(std::uint64_t& value);
	bool varint(std::uint64_t& value);
	bool raw(std::size_t count, ByteView& value);
	bool fill(std::span<std::uint8_t> target);
	bool text(std::size_t count, std::string& value);

	std::size_t remaining() const { return m_data.size() - m_pos; }
	std::size_t position() const { return m_pos; }
	bool at_end() const { return m_pos == m_data.size(); }
	bool failed() const { return m_failed; }
	bool ran_out() const { return m_failed && m_ran_out; }

private:
	bool take(std::size_t count);
	bool fail(bool out_of_data);

	ByteView m_data;
	std::size_t m_pos = 0;
	bool m_failed = false;
	bool m_ran_out = false;
};

std::size_t varint_size(std::uint64_t value);

}
