#include "test.h"

#include "core/bytes.h"

#include <limits>

using namespace unison;

namespace {

const std::uint64_t kVarintSamples[] = {
	0, 1, 127, 128, 129, 255, 256, 16383, 16384, 2097151, 2097152,
	0xFFFFFFFFull, 0x100000000ull, 0x7FFFFFFFFFFFFFFFull, 0x8000000000000000ull,
	std::numeric_limits<std::uint64_t>::max(),
};

}

TEST(bytes_fixed_width_round_trip) {
	ByteWriter writer;
	writer.u8(0xAB);
	writer.u16(0xBEEF);
	writer.u32(0xDEADBEEFu);
	writer.u64(0x0123456789ABCDEFull);
	const Bytes data = writer.take();
	const Bytes expected = {0xAB, 0xEF, 0xBE, 0xEF, 0xBE, 0xAD, 0xDE, 0xEF, 0xCD, 0xAB, 0x89, 0x67, 0x45, 0x23, 0x01};
	CHECK(data == expected);

	ByteReader reader(data);
	std::uint8_t a = 0;
	std::uint16_t b = 0;
	std::uint32_t c = 0;
	std::uint64_t d = 0;
	CHECK(reader.u8(a));
	CHECK(reader.u16(b));
	CHECK(reader.u32(c));
	CHECK(reader.u64(d));
	CHECK_EQ(a, 0xAB);
	CHECK_EQ(b, 0xBEEF);
	CHECK_EQ(c, 0xDEADBEEFu);
	CHECK_EQ(d, 0x0123456789ABCDEFull);
	CHECK(reader.at_end());
	CHECK(!reader.failed());
}

TEST(bytes_reads_past_the_end_fail_and_stay_failed) {
	const Bytes data = {1, 2, 3};
	ByteReader reader(data);
	std::uint32_t wide = 0;
	CHECK(!reader.u32(wide));
	CHECK(reader.failed());
	std::uint8_t narrow = 0;
	CHECK(!reader.u8(narrow));
	CHECK_EQ(reader.position(), std::size_t{0});
}

TEST(bytes_varint_round_trip) {
	for (std::uint64_t value : kVarintSamples) {
		ByteWriter writer;
		writer.varint(value);
		const Bytes data = writer.take();
		CHECK_EQ(data.size(), varint_size(value));
		CHECK(data.size() <= kMaxVarintBytes);
		ByteReader reader(data);
		std::uint64_t back = 0;
		CHECK(reader.varint(back));
		CHECK_EQ(back, value);
		CHECK(reader.at_end());
	}
}

TEST(bytes_varint_truncated_at_every_length) {
	for (std::uint64_t value : kVarintSamples) {
		ByteWriter writer;
		writer.varint(value);
		const Bytes data = writer.take();
		for (std::size_t keep = 0; keep < data.size(); ++keep) {
			ByteReader reader(ByteView(data.data(), keep));
			std::uint64_t back = 0;
			CHECK(!reader.varint(back));
			CHECK(reader.failed());
		}
	}
}

TEST(bytes_varint_rejects_overflow_and_padding) {
	const Bytes eleven(11, 0x80);
	{
		ByteReader reader(eleven);
		std::uint64_t value = 0;
		CHECK(!reader.varint(value));
	}
	const Bytes too_big = {0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x02};
	{
		ByteReader reader(too_big);
		std::uint64_t value = 0;
		CHECK(!reader.varint(value));
	}
	const Bytes ten_with_more = {0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x81, 0x00};
	{
		ByteReader reader(ten_with_more);
		std::uint64_t value = 0;
		CHECK(!reader.varint(value));
	}
	const Bytes padded = {0x80, 0x00};
	{
		ByteReader reader(padded);
		std::uint64_t value = 0;
		CHECK(!reader.varint(value));
	}
	const Bytes padded_long = {0x81, 0x80, 0x00};
	{
		ByteReader reader(padded_long);
		std::uint64_t value = 0;
		CHECK(!reader.varint(value));
	}
	const Bytes zero = {0x00};
	{
		ByteReader reader(zero);
		std::uint64_t value = 7;
		CHECK(reader.varint(value));
		CHECK_EQ(value, std::uint64_t{0});
	}
}

TEST(bytes_raw_and_text) {
	ByteWriter writer;
	writer.text("abc");
	const std::uint8_t tail[] = {9, 8};
	writer.raw(tail);
	const Bytes data = writer.take();
	ByteReader reader(data);
	std::string text;
	CHECK(reader.text(3, text));
	CHECK_EQ(text, std::string("abc"));
	ByteView rest;
	CHECK(!reader.raw(3, rest));
	CHECK(reader.failed());

	ByteReader second(data);
	std::uint8_t buffer[5] = {};
	CHECK(second.fill(buffer));
	CHECK_EQ(buffer[4], 8);
	CHECK(second.at_end());
	std::string none;
	CHECK(second.text(0, none));
	CHECK(!second.text(std::numeric_limits<std::size_t>::max(), none));
}

TEST(bytes_writer_appends_to_a_given_buffer) {
	Bytes target = {1};
	ByteWriter writer(target);
	writer.u8(2);
	writer.varint(300);
	const Bytes expected = {1, 2, 0xAC, 0x02};
	CHECK(target == expected);
	CHECK_EQ(writer.size(), std::size_t{4});
}
