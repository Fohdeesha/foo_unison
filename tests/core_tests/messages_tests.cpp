#include "test.h"

#include "core/messages.h"
#include "support.h"

#include <algorithm>
#include <stdexcept>

using namespace unison;

namespace {

Nonce nonce_of(std::uint8_t fill) {
	Nonce nonce;
	nonce.fill(fill);
	return nonce;
}

Proof proof_of(std::uint8_t fill) {
	Proof proof;
	proof.fill(fill);
	return proof;
}

Manifest sample_manifest() {
	Manifest manifest;
	manifest.generation = 0x0102030405060708ull;
	manifest.entries.push_back({support::id_of(1), support::hash_of(2), 300, Id(), "Rock"});
	manifest.entries.push_back({support::id_of(3), support::hash_of(4), 0, Id(), ""});
	manifest.entries.push_back({support::id_of(5), support::hash_of(6), 1000000, support::id_of(7), "\xE6\xB5\x8B\xE8\xAF\x95 \xC3\xBC"});
	manifest.entries.push_back({support::id_of(8), ContentHash(), 0, Id(), "Held", kEntryHeld});
	return manifest;
}

std::vector<Message> sample_messages() {
	PlaylistPart part;
	part.id = support::id_of(9);
	part.hash = support::hash_of(8);
	part.total_entries = 12;
	part.part_index = 3;
	part.last = true;
	part.data = {1, 2, 3, 4, 5};
	PlaylistPart empty_part;
	empty_part.id = support::id_of(9);
	return {
		Challenge{1, 0, support::id_of(0x11), nonce_of(0x22), kFlagKeyRequired},
		Hello{1, 7, support::id_of(0x33), nonce_of(0x44), proof_of(0x55), "Studio PC"},
		Hello{1, 0, support::id_of(0x33), nonce_of(0x44), proof_of(0x55), ""},
		Welcome{proof_of(0x66), "Main \xE2\x99\xAB"},
		Refused{RefusedReason::version},
		Refused{RefusedReason::full},
		sample_manifest(),
		Manifest{},
		Get{support::id_of(0x77)},
		part,
		empty_part,
		Gone{support::id_of(0x88)},
		Ping{0xFFFFFFFFFFFFFFFFull},
		Pong{42},
		Bye{},
	};
}

struct Frame {
	std::uint8_t type = 0;
	Bytes payload;
};

Frame frame_of(const Message& message) {
	Bytes data;
	if (!encode_frame(message, data)) throw std::runtime_error("a sample message did not encode");
	FrameReader reader;
	reader.feed(data);
	Frame frame;
	if (reader.next(frame.type, frame.payload) != FrameReader::Status::frame) throw std::runtime_error("a sample frame did not read back");
	return frame;
}

}

TEST(messages_round_trip) {
	for (const Message& message : sample_messages()) {
		const Frame frame = frame_of(message);
		const auto back = decode_message(frame.type, frame.payload);
		CHECK(back.has_value());
		if (back) CHECK(*back == message);
	}
}

TEST(messages_frame_layout) {
	Bytes data;
	CHECK(encode_frame(Ping{0x1122334455667788ull}, data));
	const Bytes expected = {8, 0, 0, 0, 9, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11};
	CHECK(data == expected);
	CHECK(encode_frame(Bye{}, data));
	CHECK_EQ(data.size(), std::size_t{18});
	CHECK_EQ(data[13], 0);
	CHECK_EQ(data[17], 11);
}

TEST(messages_truncated_at_every_length_are_refused) {
	for (const Message& message : sample_messages()) {
		const Frame frame = frame_of(message);
		const bool tail_is_free_data = std::holds_alternative<PlaylistPart>(message);
		for (std::size_t keep = 0; keep < frame.payload.size(); ++keep) {
			const auto back = decode_message(frame.type, ByteView(frame.payload.data(), keep));
			if (tail_is_free_data && keep >= 41) {
				CHECK(back.has_value());
			} else {
				CHECK(!back.has_value());
			}
		}
	}
}

TEST(messages_with_bytes_left_over_are_refused) {
	for (const Message& message : sample_messages()) {
		if (std::holds_alternative<PlaylistPart>(message)) continue;
		Frame frame = frame_of(message);
		frame.payload.push_back(0);
		CHECK(!decode_message(frame.type, frame.payload).has_value());
	}
}

TEST(messages_unknown_types_are_refused) {
	const Bytes payload = {1, 2, 3, 4, 5, 6, 7, 8};
	for (int type : {0, 12, 13, 31, 32, 47, 48, 128, 255}) {
		CHECK(!decode_message(static_cast<std::uint8_t>(type), payload).has_value());
		CHECK(!decode_message(static_cast<std::uint8_t>(type), ByteView()).has_value());
	}
}

TEST(messages_limits_on_encode) {
	Bytes data = {7};
	PlaylistPart part;
	part.data.assign(kMaxPartBytes, 1);
	CHECK(encode_frame(part, data));
	data = {7};
	part.data.assign(kMaxPartBytes + 1, 1);
	CHECK(!encode_frame(part, data));
	CHECK(data == Bytes{7});

	Hello hello;
	hello.name.assign(kMaxNameBytes, 'n');
	CHECK(encode_frame(hello, data));
	data = {7};
	hello.name.assign(kMaxNameBytes + 1, 'n');
	CHECK(!encode_frame(hello, data));
	CHECK(data == Bytes{7});

	Manifest big;
	for (std::uint32_t i = 0; i < 2000; ++i) big.entries.push_back({support::id_of(1), support::hash_of(2), 1, Id(), std::string(kMaxNameBytes, 'x')});
	CHECK(!encode_frame(big, data));
	CHECK(data == Bytes{7});
	Manifest many;
	many.entries.resize(kMaxManifestEntries + 1);
	CHECK(!encode_frame(many, data));
}

TEST(messages_limits_on_decode) {
	ByteWriter part;
	part.raw(support::id_of(1).view());
	part.raw(support::hash_of(2).view());
	part.u32(1);
	part.u32(0);
	part.u8(1);
	Bytes payload = part.take();
	payload.resize(payload.size() + kMaxPartBytes, 0);
	CHECK(decode_message(7, payload).has_value());
	payload.push_back(0);
	CHECK(!decode_message(7, payload).has_value());

	ByteWriter flag;
	flag.raw(support::id_of(1).view());
	flag.raw(support::hash_of(2).view());
	flag.u32(1);
	flag.u32(0);
	flag.u8(2);
	CHECK(!decode_message(7, flag.bytes()).has_value());

	ByteWriter total;
	total.raw(support::id_of(1).view());
	total.raw(support::hash_of(2).view());
	total.u32(kMaxPlaylistEntries + 1);
	total.u32(0);
	total.u8(1);
	CHECK(!decode_message(7, total.bytes()).has_value());

	for (int reason : {0, 3, 6, 255}) {
		const Bytes refused = {static_cast<std::uint8_t>(reason)};
		CHECK(!decode_message(4, refused).has_value());
	}

	const Bytes oversized(kMaxFramePayload + 1, 0);
	CHECK(!decode_message(7, oversized).has_value());
}

TEST(messages_manifest_is_checked) {
	ByteWriter claims_many;
	claims_many.u64(1);
	claims_many.u32(0xFFFFFFFFu);
	CHECK(!decode_message(5, claims_many.bytes()).has_value());

	ByteWriter claims_two;
	claims_two.u64(1);
	claims_two.u32(2);
	claims_two.raw(support::id_of(1).view());
	claims_two.raw(support::hash_of(2).view());
	claims_two.u32(5);
	claims_two.raw(Id().view());
	claims_two.u8(0);
	claims_two.u16(1);
	claims_two.text("a");
	CHECK(!decode_message(5, claims_two.bytes()).has_value());

	Manifest zero_id;
	zero_id.entries.push_back({Id(), support::hash_of(2), 1, Id(), "x"});
	const Frame frame = frame_of(zero_id);
	CHECK(!decode_message(frame.type, frame.payload).has_value());

	const auto one_entry_named = [](std::uint16_t size, std::string_view name) {
		ByteWriter writer;
		writer.u64(1);
		writer.u32(1);
		writer.raw(support::id_of(1).view());
		writer.raw(support::hash_of(2).view());
		writer.u32(5);
		writer.raw(Id().view());
		writer.u8(0);
		writer.u16(size);
		writer.text(name);
		return decode_message(5, writer.bytes());
	};
	const std::string longest(kMaxNameBytes, 'n');
	const auto at_limit = one_entry_named(static_cast<std::uint16_t>(longest.size()), longest);
	CHECK(at_limit.has_value());
	if (at_limit) {
		const auto* manifest = std::get_if<Manifest>(&*at_limit);
		CHECK(manifest != nullptr && manifest->entries.size() == 1 && manifest->entries[0].name == longest);
	}
	const std::string too_long(kMaxNameBytes + 1, 'n');
	CHECK(!one_entry_named(static_cast<std::uint16_t>(too_long.size()), too_long).has_value());
	CHECK(one_entry_named(3, std::string_view("a_b", 3)).has_value());
	CHECK(!one_entry_named(3, std::string_view("a\0b", 3)).has_value());
}

TEST(frame_reader_byte_by_byte_and_many_at_once) {
	Bytes stream;
	const auto messages = sample_messages();
	for (const Message& message : messages) CHECK(encode_frame(message, stream));

	FrameReader all;
	all.feed(stream);
	std::size_t seen = 0;
	std::uint8_t type = 0;
	Bytes payload;
	while (all.next(type, payload) == FrameReader::Status::frame) {
		const auto back = decode_message(type, payload);
		CHECK(back.has_value() && *back == messages[seen]);
		++seen;
	}
	CHECK_EQ(seen, messages.size());
	CHECK_EQ(all.buffered(), std::size_t{0});

	FrameReader slow;
	seen = 0;
	for (std::uint8_t byte : stream) {
		slow.feed(ByteView(&byte, 1));
		FrameReader::Status status;
		while ((status = slow.next(type, payload)) == FrameReader::Status::frame) {
			const auto back = decode_message(type, payload);
			CHECK(back.has_value() && *back == messages[seen]);
			++seen;
		}
		CHECK(status == FrameReader::Status::need_more);
	}
	CHECK_EQ(seen, messages.size());
}

TEST(frame_reader_refuses_an_oversized_frame_and_stays_refusing) {
	FrameReader reader;
	const Bytes header = {0x01, 0x00, 0x10, 0x00, 7};
	reader.feed(header);
	std::uint8_t type = 0;
	Bytes payload;
	CHECK(reader.next(type, payload) == FrameReader::Status::invalid);
	Bytes good;
	CHECK(encode_frame(Bye{}, good));
	reader.feed(good);
	CHECK(reader.next(type, payload) == FrameReader::Status::invalid);
	CHECK_EQ(reader.buffered(), std::size_t{0});

	FrameReader largest;
	Bytes exact = {0x00, 0x00, 0x10, 0x00, 7};
	largest.feed(exact);
	CHECK(largest.next(type, payload) == FrameReader::Status::need_more);
}

TEST(frame_reader_keeps_its_buffer_small_over_a_long_stream) {
	FrameReader reader;
	Bytes frame;
	PlaylistPart part;
	part.data.assign(50000, 3);
	CHECK(encode_frame(part, frame));
	std::uint8_t type = 0;
	Bytes payload;
	for (int i = 0; i < 400; ++i) {
		reader.feed(frame);
		CHECK(reader.next(type, payload) == FrameReader::Status::frame);
		CHECK(reader.buffered() == 0);
	}
	support::Random random(4);
	Bytes stream;
	for (int i = 0; i < 300; ++i) CHECK(encode_frame(Ping{random.next()}, stream));
	std::size_t offset = 0;
	int frames = 0;
	while (offset < stream.size()) {
		const std::size_t count = (std::min)(stream.size() - offset, static_cast<std::size_t>(1 + random.below(40)));
		reader.feed(ByteView(stream.data() + offset, count));
		offset += count;
		while (reader.next(type, payload) == FrameReader::Status::frame) ++frames;
	}
	CHECK_EQ(frames, 300);
}

TEST(messages_random_payloads_never_break_the_decoder) {
	support::Random random(2024);
	for (int round = 0; round < 20000; ++round) {
		const Bytes payload = random.bytes(random.below(120));
		const auto type = static_cast<std::uint8_t>(random.below(14));
		const auto message = decode_message(type, payload);
		if (message) {
			Bytes again;
			CHECK(encode_frame(*message, again));
		}
	}
}

TEST(messages_damaged_frames_never_break_the_decoder) {
	support::Random random(77);
	const auto messages = sample_messages();
	for (int round = 0; round < 20000; ++round) {
		const Frame frame = frame_of(messages[random.below(static_cast<std::uint32_t>(messages.size()))]);
		Bytes payload = frame.payload;
		if (payload.empty()) continue;
		const int flips = 1 + static_cast<int>(random.below(3));
		for (int i = 0; i < flips; ++i) payload[random.below(static_cast<std::uint32_t>(payload.size()))] = random.byte();
		if (random.below(4) == 0) payload.resize(random.below(static_cast<std::uint32_t>(payload.size() + 1)));
		const auto message = decode_message(frame.type, payload);
		if (message) {
			Bytes again;
			CHECK(encode_frame(*message, again));
		}
	}
}

TEST(discovery_round_trip) {
	DiscoveryQuery query;
	query.nonce = {1, 2, 3, 4, 5, 6, 7, 8};
	const Bytes query_bytes = encode_discovery(query);
	const Bytes expected = {'F', 'U', 'N', 'I', 1, 1, 1, 2, 3, 4, 5, 6, 7, 8};
	CHECK(query_bytes == expected);
	const auto query_back = decode_discovery_query(query_bytes);
	CHECK(query_back.has_value() && *query_back == query);

	DiscoveryAnnounce announce;
	announce.nonce = query.nonce;
	announce.main_id = support::id_of(0x42);
	announce.tcp_port = 47816;
	announce.flags = kFlagKeyRequired;
	announce.name = "Living room \xE2\x99\xAB";
	const Bytes announce_bytes = encode_discovery(announce);
	const auto announce_back = decode_discovery_announce(announce_bytes);
	CHECK(announce_back.has_value() && *announce_back == announce);
	CHECK(!decode_discovery_query(announce_bytes).has_value());
	CHECK(!decode_discovery_announce(query_bytes).has_value());
}

TEST(discovery_refuses_what_is_not_ours) {
	DiscoveryAnnounce announce;
	announce.main_id = support::id_of(0x42);
	announce.tcp_port = 47816;
	announce.name = "PC";
	const Bytes good = encode_discovery(announce);
	for (std::size_t keep = 0; keep < good.size(); ++keep) {
		CHECK(!decode_discovery_announce(ByteView(good.data(), keep)).has_value());
	}
	Bytes extra = good;
	extra.push_back(0);
	CHECK(!decode_discovery_announce(extra).has_value());
	Bytes magic = good;
	magic[0] = 'X';
	CHECK(!decode_discovery_announce(magic).has_value());

	DiscoveryAnnounce zero_id = announce;
	zero_id.main_id = Id();
	CHECK(!decode_discovery_announce(encode_discovery(zero_id)).has_value());
	DiscoveryAnnounce zero_port = announce;
	zero_port.tcp_port = 0;
	CHECK(!decode_discovery_announce(encode_discovery(zero_port)).has_value());

	const Bytes query = encode_discovery(DiscoveryQuery{});
	for (std::size_t keep = 0; keep < query.size(); ++keep) {
		CHECK(!decode_discovery_query(ByteView(query.data(), keep)).has_value());
	}
	Bytes long_query = query;
	long_query.push_back(1);
	CHECK(!decode_discovery_query(long_query).has_value());

	support::Random random(5);
	for (int round = 0; round < 20000; ++round) {
		Bytes data = random.bytes(random.below(80));
		if (random.below(2) == 0 && data.size() >= 5) {
			data[0] = 'F';
			data[1] = 'U';
			data[2] = 'N';
			data[3] = 'I';
			data[4] = static_cast<std::uint8_t>(1 + random.below(2));
		}
		const auto a = decode_discovery_announce(data);
		const auto q = decode_discovery_query(data);
		CHECK(!(a.has_value() && q.has_value()));
		if (a) CHECK(a->name.size() <= kMaxNameBytes && !a->main_id.is_zero());
	}
}

TEST(byte_reader_tells_running_out_from_malformed) {
	const Bytes short_data = {0x80};
	ByteReader ran_out(short_data);
	std::uint64_t value = 0;
	CHECK(!ran_out.varint(value));
	CHECK(ran_out.ran_out());
	const Bytes padded = {0x80, 0x00};
	ByteReader malformed(padded);
	CHECK(!malformed.varint(value));
	CHECK(malformed.failed());
	CHECK(!malformed.ran_out());
	const Bytes two = {1, 2};
	ByteReader fixed(two);
	std::uint32_t wide = 0;
	CHECK(!fixed.u32(wide));
	CHECK(fixed.ran_out());
	ByteReader fine(two);
	std::uint8_t narrow = 0;
	CHECK(fine.u8(narrow));
	CHECK(!fine.ran_out());
}
