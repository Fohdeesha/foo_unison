#include "test.h"

#include "core/entry_codec.h"
#include "support.h"

#include <algorithm>

using namespace unison;

namespace {

Bytes encode_all(const std::vector<Entry>& entries) {
	EntryEncoder encoder;
	Bytes out;
	for (const Entry& entry : entries) encoder.append(entry, out);
	return out;
}

Bytes raw_entry(std::uint64_t shared, std::string_view rest, std::uint64_t subsong) {
	ByteWriter writer;
	writer.varint(shared);
	writer.varint(rest.size());
	writer.text(rest);
	writer.varint(subsong);
	return writer.take();
}

bool decodes(const Bytes& data, std::uint32_t expected, std::vector<Entry>& out) {
	EntryDecoder decoder(expected);
	return decoder.feed(data, out) && decoder.complete();
}

}

TEST(entry_codec_round_trip) {
	const std::vector<Entry> entries = {
		{"file://D:\\Music\\A\\01.flac", 0},
		{"file://D:\\Music\\A\\02.flac", 0},
		{"file://D:\\Music\\A\\02.flac", 0},
		{"file://D:\\Music\\B\\disc.cue", 4294967295u},
		{"file://D:\\Music\\B\\disc.cue", 3},
		{"x", 1},
		{"file://\\\\server\\share\\\xE6\xB5\x8B\xE8\xAF\x95\\t\xC3\xABst.mp3", 0},
		{"file://\\\\server\\share\\\xE6\xB5\x8B\xE8\xAF\x96.mp3", 0},
		{"http://example.invalid/stream?x=1", 0},
	};
	const Bytes data = encode_all(entries);
	std::vector<Entry> back;
	CHECK(decodes(data, static_cast<std::uint32_t>(entries.size()), back));
	CHECK(back == entries);
}

TEST(entry_codec_shares_the_common_prefix) {
	const auto entries = support::sample_entries(2000, 11);
	std::size_t raw = 0;
	for (const Entry& entry : entries) raw += entry.path.size();
	const Bytes data = encode_all(entries);
	CHECK(data.size() * 2 < raw);
	const Bytes second = raw_entry(0, "file://a/1", 0);
	Bytes pair = second;
	const Bytes shared = raw_entry(9, "2", 0);
	pair.insert(pair.end(), shared.begin(), shared.end());
	CHECK(encode_all({{"file://a/1", 0}, {"file://a/2", 0}}) == pair);
}

TEST(entry_codec_an_empty_playlist_is_complete_without_bytes) {
	EntryDecoder decoder(0);
	std::vector<Entry> out;
	CHECK(decoder.complete());
	CHECK(decoder.feed(ByteView(), out));
	CHECK(decoder.complete());
	CHECK(out.empty());
}

TEST(entry_codec_decodes_when_cut_at_every_position) {
	const auto entries = support::sample_entries(60, 5);
	const Bytes data = encode_all(entries);
	for (std::size_t cut = 0; cut <= data.size(); ++cut) {
		EntryDecoder decoder(static_cast<std::uint32_t>(entries.size()));
		std::vector<Entry> out;
		CHECK(decoder.feed(ByteView(data.data(), cut), out));
		CHECK(decoder.complete() == (cut == data.size()));
		CHECK(decoder.feed(ByteView(data.data() + cut, data.size() - cut), out));
		CHECK(decoder.complete());
		CHECK(out == entries);
	}
}

TEST(entry_codec_decodes_in_pieces_of_every_small_size) {
	const auto entries = support::sample_entries(300, 9);
	const Bytes data = encode_all(entries);
	for (std::size_t piece = 1; piece <= 40; ++piece) {
		EntryDecoder decoder(static_cast<std::uint32_t>(entries.size()));
		std::vector<Entry> out;
		for (std::size_t offset = 0; offset < data.size(); offset += piece) {
			CHECK(decoder.feed(ByteView(data.data() + offset, (std::min)(piece, data.size() - offset)), out));
		}
		CHECK(decoder.complete());
		CHECK(out == entries);
	}
}

TEST(entry_codec_a_large_playlist_round_trips) {
	const auto entries = support::sample_entries(50000, 21);
	const Bytes data = encode_all(entries);
	EntryDecoder decoder(50000);
	std::vector<Entry> out;
	for (std::size_t offset = 0; offset < data.size(); offset += kMaxPartBytes) {
		CHECK(decoder.feed(ByteView(data.data() + offset, (std::min)(kMaxPartBytes, data.size() - offset)), out));
	}
	CHECK(decoder.complete());
	CHECK(out == entries);
}

TEST(entry_codec_rejects_a_prefix_longer_than_the_previous_path) {
	std::vector<Entry> out;
	CHECK(!decodes(raw_entry(1, "abc", 0), 1, out));
	Bytes data = raw_entry(0, "abc", 0);
	const Bytes second = raw_entry(4, "d", 0);
	data.insert(data.end(), second.begin(), second.end());
	out.clear();
	CHECK(!decodes(data, 2, out));
}

TEST(entry_codec_rejects_empty_paths_and_zero_bytes) {
	std::vector<Entry> out;
	CHECK(!decodes(raw_entry(0, "", 0), 1, out));
	out.clear();
	CHECK(!decodes(raw_entry(0, std::string_view("a\0b", 3), 0), 1, out));
	out.clear();
	Bytes data = raw_entry(0, "abc", 0);
	const Bytes same = raw_entry(3, "", 0);
	data.insert(data.end(), same.begin(), same.end());
	CHECK(decodes(data, 2, out));
	CHECK_EQ(out.size(), std::size_t{2});
}

TEST(entry_codec_path_length_limit) {
	std::vector<Entry> out;
	const std::string longest(kMaxPathBytes, 'p');
	CHECK(decodes(raw_entry(0, longest, 0), 1, out));
	out.clear();
	const std::string too_long(kMaxPathBytes + 1, 'p');
	CHECK(!decodes(raw_entry(0, too_long, 0), 1, out));
	out.clear();
	Bytes data = raw_entry(0, longest, 0);
	const Bytes grow = raw_entry(kMaxPathBytes, "x", 0);
	data.insert(data.end(), grow.begin(), grow.end());
	CHECK(!decodes(data, 2, out));
	out.clear();
	ByteWriter huge;
	huge.varint(0);
	huge.varint(0xFFFFFFFFFFull);
	EntryDecoder decoder(1);
	CHECK(!decoder.feed(huge.bytes(), out));
	CHECK(decoder.invalid());
}

TEST(entry_codec_rejects_a_subsong_beyond_32_bits) {
	std::vector<Entry> out;
	CHECK(decodes(raw_entry(0, "a", 0xFFFFFFFFull), 1, out));
	out.clear();
	CHECK(!decodes(raw_entry(0, "a", 0x100000000ull), 1, out));
}

TEST(entry_codec_entry_count_must_match) {
	const std::vector<Entry> entries = {{"a", 0}, {"b", 0}, {"c", 0}};
	const Bytes data = encode_all(entries);
	std::vector<Entry> out;
	CHECK(!decodes(data, 2, out));
	out.clear();
	EntryDecoder more(4);
	CHECK(more.feed(data, out));
	CHECK(!more.complete());
	CHECK(!more.invalid());
}

TEST(entry_codec_a_truncated_stream_is_incomplete_not_invalid) {
	const Bytes data = encode_all({{"file://abc", 2}});
	for (std::size_t keep = 0; keep < data.size(); ++keep) {
		EntryDecoder decoder(1);
		std::vector<Entry> out;
		CHECK(decoder.feed(ByteView(data.data(), keep), out));
		CHECK(!decoder.complete());
		CHECK(!decoder.invalid());
	}
}

TEST(entry_codec_rejects_malformed_varints) {
	const Bytes padded = {0x80, 0x00, 0x01, 'a', 0x00};
	std::vector<Entry> out;
	CHECK(!decodes(padded, 1, out));
	const Bytes endless(12, 0xFF);
	EntryDecoder decoder(1);
	CHECK(!decoder.feed(endless, out));
}

TEST(entry_codec_stays_invalid_after_an_error) {
	EntryDecoder decoder(2);
	std::vector<Entry> out;
	CHECK(!decoder.feed(raw_entry(5, "a", 0), out));
	CHECK(!decoder.feed(raw_entry(0, "a", 0), out));
	CHECK(decoder.invalid());
	CHECK(!decoder.complete());
}

TEST(entry_codec_random_bytes_never_break_the_decoder) {
	support::Random random(99);
	for (int round = 0; round < 3000; ++round) {
		const Bytes data = random.bytes(random.below(200));
		EntryDecoder decoder(random.below(50));
		std::vector<Entry> out;
		std::size_t offset = 0;
		bool ok = true;
		while (ok && offset < data.size()) {
			const std::size_t count = (std::min)(data.size() - offset, static_cast<std::size_t>(1 + random.below(30)));
			ok = decoder.feed(ByteView(data.data() + offset, count), out);
			offset += count;
		}
		for (const Entry& entry : out) CHECK(valid_path(entry.path));
		CHECK(out.size() <= 50);
	}
}

TEST(entry_codec_damaged_streams_never_break_the_decoder) {
	support::Random random(123);
	const auto entries = support::sample_entries(40, 77);
	const Bytes good = encode_all(entries);
	for (int round = 0; round < 3000; ++round) {
		Bytes data = good;
		const int flips = 1 + static_cast<int>(random.below(4));
		for (int i = 0; i < flips; ++i) data[random.below(static_cast<std::uint32_t>(data.size()))] = random.byte();
		EntryDecoder decoder(40);
		std::vector<Entry> out;
		decoder.feed(data, out);
		for (const Entry& entry : out) CHECK(valid_path(entry.path));
		CHECK(out.size() <= 40);
	}
}

TEST(entry_codec_refuses_paths_that_grow_far_beyond_what_was_received) {
	Bytes data = raw_entry(0, std::string(kMaxPathBytes, 'x'), 0);
	const std::uint32_t count = 2000;
	for (std::uint32_t i = 1; i < count; ++i) {
		const Bytes next = raw_entry(kMaxPathBytes, "", 0);
		data.insert(data.end(), next.begin(), next.end());
	}
	std::vector<Entry> out;
	CHECK(!decodes(data, count, out));
	CHECK(out.size() < count);
	const std::vector<Entry> huge(count, Entry{std::string(kMaxPathBytes, 'x'), 0});
	CHECK(!can_send(huge));
	const std::vector<Entry> same(20000, Entry{"file://D:\\Music\\" + std::string(250, 'a') + ".flac", 0});
	CHECK(can_send(same));
	std::vector<Entry> back;
	CHECK(decodes(encode_all(same), 20000, back));
	CHECK(back == same);
}
