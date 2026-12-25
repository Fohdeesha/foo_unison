#include "test.h"

#include "core/session.h"
#include "host/platform_win.h"
#include "support.h"

#include <algorithm>
#include <map>
#include <stdexcept>

using namespace unison;

namespace {

Identity main_identity(std::string key = {}) {
	return Identity{support::id_of(0xA1), "Leader", std::move(key)};
}

Identity follower_identity(std::string key = {}) {
	return Identity{support::id_of(0xF1), "Follower PC", std::move(key)};
}

Bytes frame(const Message& message) {
	Bytes data;
	if (!encode_frame(message, data)) throw std::runtime_error("a test message did not encode");
	return data;
}

std::vector<Message> messages_in(ByteView data) {
	FrameReader reader;
	reader.feed(data);
	std::vector<Message> messages;
	std::uint8_t type = 0;
	Bytes payload;
	while (reader.next(type, payload) == FrameReader::Status::frame) {
		const auto message = decode_message(type, payload);
		if (!message) throw std::runtime_error("a session wrote a frame that does not decode");
		messages.push_back(*message);
	}
	return messages;
}

template <typename T, typename Events>
const T* find_event(const Events& events) {
	for (const auto& event : events) {
		if (const T* found = std::get_if<T>(&event)) return found;
	}
	return nullptr;
}

template <typename T, typename Events>
int count_events(const Events& events) {
	int count = 0;
	for (const auto& event : events) {
		if (std::holds_alternative<T>(event)) ++count;
	}
	return count;
}

struct Pair {
	Platform& platform = windows_platform();
	std::uint64_t now = 5000;
	MainSession main;
	FollowerSession follower;
	std::vector<MainEvent> main_events;
	std::vector<FollowerEvent> follower_events;
	std::shared_ptr<const Manifest> manifest;
	std::map<Id, std::vector<Entry>> playlists;
	std::size_t chunk = static_cast<std::size_t>(-1);
	std::size_t delivered_to_follower = 0;
	std::size_t delivered_to_main = 0;
	std::size_t follower_limit = static_cast<std::size_t>(-1);
	bool answer_requests = true;
	bool main_reachable = true;
	bool follower_reachable = true;
	Bytes seen_by_follower;
	Bytes seen_by_main;

	Pair(Identity main_id = main_identity(), Identity follower_id = follower_identity(), std::optional<Id> expected = std::nullopt, MainSession::Verdict verdict = MainSession::Verdict::welcome)
		: main(platform, std::move(main_id), [verdict](const Id&) { return verdict; }, now), follower(platform, std::move(follower_id), expected, now) {}

	bool step() {
		bool moved = false;
		if (follower_reachable) {
			const ByteView out = main.output();
			const std::size_t count = (std::min)({out.size(), chunk, follower_limit - delivered_to_follower});
			if (count > 0) {
				const Bytes copy(out.begin(), out.begin() + static_cast<std::ptrdiff_t>(count));
				main.consumed(count);
				seen_by_follower.insert(seen_by_follower.end(), copy.begin(), copy.end());
				follower.receive(copy, now);
				delivered_to_follower += count;
				moved = true;
			}
		} else {
			(void)main.output();
		}
		if (main_reachable) {
			const ByteView out = follower.output();
			const std::size_t count = (std::min)(out.size(), chunk);
			if (count > 0) {
				const Bytes copy(out.begin(), out.begin() + static_cast<std::ptrdiff_t>(count));
				follower.consumed(count);
				seen_by_main.insert(seen_by_main.end(), copy.begin(), copy.end());
				main.receive(copy, now);
				delivered_to_main += count;
				moved = true;
			}
		}
		for (auto& event : main.take_events()) {
			moved = true;
			if (const auto* wanted = std::get_if<PlaylistWanted>(&event)) {
				if (answer_requests) {
					const auto found = playlists.find(wanted->id);
					if (found == playlists.end()) main.playlist_missing(wanted->id);
					else main.provide_playlist(wanted->id, support::content_of(found->second));
				}
			} else if (std::holds_alternative<FollowerAccepted>(event)) {
				if (manifest) main.offer_manifest(manifest);
			}
			main_events.push_back(std::move(event));
		}
		for (auto& event : follower.take_events()) {
			moved = true;
			follower_events.push_back(std::move(event));
		}
		return moved;
	}

	void pump() {
		for (int guard = 0; guard < 10000000 && step(); ++guard) {
		}
	}

	void advance(std::uint64_t ms) {
		now += ms;
		main.tick(now);
		follower.tick(now);
		pump();
	}

	CloseReason follower_close() const {
		const auto* closed = find_event<SessionClosed>(follower_events);
		return closed ? closed->reason : CloseReason::none;
	}

	CloseReason main_close() const {
		const auto* closed = find_event<SessionClosed>(main_events);
		return closed ? closed->reason : CloseReason::none;
	}
};

Manifest manifest_for(const std::map<Id, std::vector<Entry>>& playlists) {
	Manifest manifest;
	manifest.generation = 1;
	int number = 0;
	for (const auto& [id, entries] : playlists) {
		manifest.entries.push_back({id, content_hash(windows_platform(), entries), static_cast<std::uint32_t>(entries.size()), Id(), "Playlist " + std::to_string(++number)});
	}
	return manifest;
}

Bytes greeting_for_follower(FollowerSession& follower, std::uint64_t now, const Identity& main = main_identity()) {
	Challenge challenge;
	challenge.main_id = main.id;
	challenge.nonce.fill(9);
	follower.receive(frame(challenge), now);
	const ByteView written = follower.output();
	const Bytes hello_bytes(written.begin(), written.end());
	follower.consumed(hello_bytes.size());
	const auto messages = messages_in(hello_bytes);
	const Hello& hello = std::get<Hello>(messages.at(0));
	Welcome welcome;
	welcome.proof = main_proof(windows_platform(), main.key, challenge.nonce, hello.nonce, hello.follower_id, main.id);
	welcome.name = main.name;
	follower.receive(frame(welcome), now);
	follower.take_events();
	return hello_bytes;
}

void greet_main(MainSession& main, std::uint64_t now) {
	main.consumed(main.output().size());
	Hello hello;
	hello.follower_id = support::id_of(0xF1);
	hello.name = "Raw follower";
	main.receive(frame(hello), now);
	main.consumed(main.output().size());
	main.take_events();
}

}

TEST(session_greeting_without_keys) {
	Pair pair;
	pair.pump();
	const auto* established = find_event<Established>(pair.follower_events);
	const auto* accepted = find_event<FollowerAccepted>(pair.main_events);
	CHECK(established != nullptr && accepted != nullptr);
	if (!established || !accepted) return;
	CHECK(established->main_id == support::id_of(0xA1));
	CHECK_EQ(established->main_name, std::string("Leader"));
	CHECK(accepted->follower_id == support::id_of(0xF1));
	CHECK_EQ(accepted->name, std::string("Follower PC"));
	CHECK(pair.main.accepted() && pair.follower.established());
	CHECK_EQ(count_events<SessionClosed>(pair.main_events) + count_events<SessionClosed>(pair.follower_events), 0);
}

TEST(session_manifest_follows_the_greeting) {
	Pair pair;
	pair.playlists[support::id_of(1)] = support::sample_entries(10, 1);
	pair.playlists[support::id_of(2)] = {};
	pair.manifest = std::make_shared<Manifest>(manifest_for(pair.playlists));
	pair.pump();
	const auto* received = find_event<ManifestReceived>(pair.follower_events);
	CHECK(received != nullptr);
	if (received) CHECK(received->manifest == *pair.manifest);
}

TEST(session_fetches_playlists_of_every_size) {
	for (std::size_t count : {std::size_t{0}, std::size_t{1}, std::size_t{37}, std::size_t{5000}, std::size_t{60000}}) {
		Pair pair;
		const auto entries = support::sample_entries(count, count + 3);
		pair.playlists[support::id_of(7)] = entries;
		pair.pump();
		CHECK(pair.follower.request(support::id_of(7), pair.now));
		CHECK(pair.follower.busy());
		CHECK(!pair.follower.request(support::id_of(7), pair.now));
		pair.pump();
		const auto* received = find_event<PlaylistReceived>(pair.follower_events);
		CHECK(received != nullptr);
		if (!received) continue;
		CHECK(received->entries == entries);
		CHECK(received->hash == content_hash(pair.platform, entries));
		CHECK(received->id == support::id_of(7));
		CHECK(!pair.follower.busy());
		int parts = 0;
		for (const Message& message : messages_in(pair.seen_by_follower)) {
			if (const auto* part = std::get_if<PlaylistPart>(&message)) {
				CHECK_EQ(part->part_index, static_cast<std::uint32_t>(parts));
				CHECK(part->data.size() <= kMaxPartBytes);
				++parts;
			}
		}
		CHECK(parts >= 1);
		if (count == 60000) CHECK(parts >= 3);
	}
}

TEST(session_works_one_byte_at_a_time) {
	Pair pair(main_identity("secret"), follower_identity("secret"));
	pair.chunk = 1;
	const auto entries = support::sample_entries(200, 4);
	pair.playlists[support::id_of(7)] = entries;
	pair.manifest = std::make_shared<Manifest>(manifest_for(pair.playlists));
	pair.pump();
	CHECK(find_event<ManifestReceived>(pair.follower_events) != nullptr);
	CHECK(pair.follower.request(support::id_of(7), pair.now));
	pair.pump();
	const auto* received = find_event<PlaylistReceived>(pair.follower_events);
	CHECK(received != nullptr && received->entries == entries);
}

TEST(session_an_unknown_playlist_is_reported_gone) {
	Pair pair;
	pair.pump();
	CHECK(pair.follower.request(support::id_of(9), pair.now));
	pair.pump();
	const auto* gone = find_event<PlaylistGone>(pair.follower_events);
	CHECK(gone != nullptr && gone->id == support::id_of(9));
	CHECK(!pair.follower.busy());
	CHECK(pair.follower.established());
}

TEST(session_a_playlist_without_content_is_reported_gone) {
	Pair pair;
	pair.answer_requests = false;
	pair.pump();
	CHECK(pair.follower.request(support::id_of(7), pair.now));
	pair.pump();
	pair.main.provide_playlist(support::id_of(7), nullptr);
	pair.pump();
	CHECK(find_event<PlaylistGone>(pair.follower_events) != nullptr);
	CHECK(find_event<PlaylistReceived>(pair.follower_events) == nullptr);
	CHECK(pair.follower.established() && pair.main.accepted());
}

TEST(session_requests_are_served_one_after_another) {
	Pair pair;
	for (std::uint8_t i = 1; i <= 5; ++i) pair.playlists[support::id_of(i)] = support::sample_entries(100 * i, i);
	pair.pump();
	for (std::uint8_t i = 1; i <= 5; ++i) {
		CHECK(pair.follower.request(support::id_of(i), pair.now));
		pair.pump();
	}
	CHECK_EQ(count_events<PlaylistReceived>(pair.follower_events), 5);
	std::uint8_t expected = 1;
	for (const auto& event : pair.follower_events) {
		if (const auto* received = std::get_if<PlaylistReceived>(&event)) {
			CHECK(received->id == support::id_of(expected));
			CHECK(received->entries == pair.playlists[support::id_of(expected)]);
			++expected;
		}
	}
}

TEST(session_key_on_both_sides) {
	Pair pair(main_identity("shared key"), follower_identity("shared key"));
	pair.pump();
	const auto* established = find_event<Established>(pair.follower_events);
	CHECK(established != nullptr);
	CHECK(pair.main.accepted());
}

TEST(session_main_with_a_key_refuses_a_follower_without_or_with_another) {
	for (const char* follower_key : {"", "wrong", "shared ke", "Shared key"}) {
		Pair pair(main_identity("shared key"), follower_identity(follower_key));
		pair.pump();
		CHECK(pair.follower_close() == CloseReason::refused_key);
		CHECK(pair.main_close() == CloseReason::refused_key);
		CHECK(find_event<Established>(pair.follower_events) == nullptr);
		CHECK(find_event<FollowerAccepted>(pair.main_events) == nullptr);
		CHECK(pair.main.closed() && pair.follower.closed());
	}
}

TEST(session_follower_with_a_key_refuses_a_main_without_it) {
	Pair pair(main_identity(""), follower_identity("only here"));
	pair.pump();
	CHECK(pair.follower_close() == CloseReason::main_failed_key_check);
	CHECK(find_event<Established>(pair.follower_events) == nullptr);
	CHECK(pair.follower.closed());
	CHECK(pair.seen_by_main.empty());
}

TEST(session_follower_with_a_key_refuses_a_main_whose_proof_is_wrong) {
	FollowerSession follower(windows_platform(), follower_identity("the right key"), std::nullopt, 0);
	Challenge challenge;
	challenge.main_id = main_identity().id;
	challenge.nonce.fill(9);
	challenge.flags = kFlagKeyRequired;
	follower.receive(frame(challenge), 0);
	const ByteView written = follower.output();
	const Bytes hello_bytes(written.begin(), written.end());
	follower.consumed(hello_bytes.size());
	const auto messages = messages_in(hello_bytes);
	CHECK_EQ(messages.size(), std::size_t{1});
	if (messages.size() != 1) return;
	const Hello& hello = std::get<Hello>(messages.at(0));
	Welcome welcome;
	welcome.proof = main_proof(windows_platform(), "another key", challenge.nonce, hello.nonce, hello.follower_id, challenge.main_id);
	welcome.name = "Pretender";
	follower.receive(frame(welcome), 0);
	const auto events = follower.take_events();
	CHECK(find_event<Established>(events) == nullptr);
	const auto* closed = find_event<SessionClosed>(events);
	CHECK(closed != nullptr && closed->reason == CloseReason::main_failed_key_check);
	CHECK(follower.closed());
}

TEST(session_the_key_itself_never_travels) {
	const std::string key = "a long and recognisable network key";
	Pair pair(main_identity(key), follower_identity(key));
	pair.pump();
	for (const Bytes* stream : {&pair.seen_by_follower, &pair.seen_by_main}) {
		const std::string text(stream->begin(), stream->end());
		CHECK(text.find(key) == std::string::npos);
		CHECK(text.find(key.substr(0, 8)) == std::string::npos);
	}
}

TEST(session_proofs_differ_from_one_connection_to_the_next) {
	Pair first(main_identity("k"), follower_identity("k"));
	first.pump();
	Pair second(main_identity("k"), follower_identity("k"));
	second.pump();
	CHECK(first.seen_by_main != second.seen_by_main);
	CHECK(first.seen_by_follower != second.seen_by_follower);
}

TEST(session_a_replayed_greeting_is_refused) {
	Pair first(main_identity("k"), follower_identity("k"));
	first.pump();
	CHECK(first.main.accepted());
	MainSession main(windows_platform(), main_identity("k"), {}, 0);
	main.consumed(main.output().size());
	main.receive(first.seen_by_main, 0);
	const auto events = main.take_events();
	const auto* closed = find_event<SessionClosed>(events);
	CHECK(closed != nullptr && closed->reason == CloseReason::refused_key);
}

TEST(session_another_major_version_is_refused_by_the_main) {
	MainSession main(windows_platform(), main_identity(), {}, 0);
	main.consumed(main.output().size());
	Hello hello;
	hello.major = 2;
	hello.minor = 5;
	hello.follower_id = support::id_of(3);
	main.receive(frame(hello), 0);
	const auto events = main.take_events();
	const auto* closed = find_event<SessionClosed>(events);
	CHECK(closed != nullptr && closed->reason == CloseReason::refused_version);
	if (closed) CHECK(closed->detail.find("2.5") != std::string::npos);
	const auto written = messages_in(main.output());
	CHECK_EQ(written.size(), std::size_t{1});
	CHECK(std::get<Refused>(written.at(0)).reason == RefusedReason::version);
}

TEST(session_another_major_version_is_noticed_by_the_follower) {
	FollowerSession follower(windows_platform(), follower_identity(), std::nullopt, 0);
	Challenge challenge;
	challenge.major = 3;
	challenge.minor = 1;
	challenge.main_id = support::id_of(1);
	follower.receive(frame(challenge), 0);
	const auto events = follower.take_events();
	const auto* closed = find_event<SessionClosed>(events);
	CHECK(closed != nullptr && closed->reason == CloseReason::version_mismatch);
	if (closed) CHECK(closed->detail.find("3.1") != std::string::npos && closed->detail.find("1.0") != std::string::npos);
	CHECK(!follower.has_output());
}

TEST(session_a_newer_minor_version_is_accepted) {
	MainSession main(windows_platform(), main_identity(), {}, 0);
	main.consumed(main.output().size());
	Hello hello;
	hello.minor = 9;
	hello.follower_id = support::id_of(3);
	main.receive(frame(hello), 0);
	const auto events = main.take_events();
	const auto* accepted = find_event<FollowerAccepted>(events);
	CHECK(accepted != nullptr && accepted->follower_id == support::id_of(3));
}

TEST(session_follower_only_accepts_the_main_it_follows) {
	Pair wrong(main_identity(), follower_identity(), support::id_of(0xEE));
	wrong.pump();
	CHECK(wrong.follower_close() == CloseReason::other_main);
	CHECK(find_event<Established>(wrong.follower_events) == nullptr);
	Pair right(main_identity(), follower_identity(), support::id_of(0xA1));
	right.pump();
	CHECK(find_event<Established>(right.follower_events) != nullptr);
}

TEST(session_a_leader_decides_when_it_knows_who_asks) {
	Pair full(main_identity(), follower_identity(), std::nullopt, MainSession::Verdict::full);
	full.pump();
	CHECK(full.follower_close() == CloseReason::refused_full);
	CHECK(full.main.closed());
	Pair twin(main_identity(), follower_identity(), std::nullopt, MainSession::Verdict::same_identity);
	twin.pump();
	CHECK(twin.follower_close() == CloseReason::refused_same_identity);
	CHECK(twin.main.closed());
	Id asked;
	MainSession main(windows_platform(), main_identity(), [&asked](const Id& id) { asked = id; return MainSession::Verdict::welcome; }, 0);
	greet_main(main, 0);
	CHECK(main.accepted());
	CHECK(asked == main.follower_id());
	Pair wrong_key(main_identity("one"), follower_identity("two"), std::nullopt, MainSession::Verdict::full);
	wrong_key.pump();
	CHECK(wrong_key.follower_close() == CloseReason::refused_key);
}

TEST(session_a_probe_tells_a_living_follower_from_a_dead_one) {
	Pair pair;
	pair.pump();
	CHECK(!pair.main.probe_says_gone(pair.now));
	pair.pump();
	pair.now += kProbeAnswerMs + 1;
	CHECK(!pair.main.probe_says_gone(pair.now));
	pair.follower_reachable = false;
	pair.pump();
	CHECK(!pair.main.probe_says_gone(pair.now + kProbeAnswerMs - 1));
	CHECK(pair.main.probe_says_gone(pair.now + kProbeAnswerMs));
}

TEST(session_a_silent_client_is_dropped_after_ten_seconds) {
	MainSession main(windows_platform(), main_identity(), {}, 1000);
	CHECK_EQ(*main.next_deadline(), std::uint64_t{1000} + kHandshakeTimeoutMs);
	main.tick(1000 + kHandshakeTimeoutMs - 1);
	CHECK(!main.closed());
	main.tick(1000 + kHandshakeTimeoutMs);
	CHECK(main.closed());
	const auto events = main.take_events();
	const auto* closed = find_event<SessionClosed>(events);
	CHECK(closed != nullptr && closed->reason == CloseReason::timeout);
	CHECK(!main.next_deadline().has_value());
}

TEST(session_a_silent_main_is_dropped_after_ten_seconds) {
	FollowerSession follower(windows_platform(), follower_identity(), std::nullopt, 1000);
	follower.tick(1000 + kHandshakeTimeoutMs - 1);
	CHECK(!follower.closed());
	follower.tick(1000 + kHandshakeTimeoutMs);
	CHECK(follower.closed());
}

TEST(session_idle_costs_one_ping_and_one_pong_per_thirty_seconds) {
	Pair pair;
	pair.pump();
	pair.seen_by_follower.clear();
	pair.seen_by_main.clear();
	for (int second = 0; second < 600; ++second) pair.advance(1000);
	CHECK(pair.main.accepted() && pair.follower.established());
	const auto to_main = messages_in(pair.seen_by_main);
	const auto to_follower = messages_in(pair.seen_by_follower);
	CHECK_EQ(to_main.size(), std::size_t{20});
	CHECK_EQ(to_follower.size(), std::size_t{20});
	for (const Message& message : to_main) CHECK(std::holds_alternative<Ping>(message));
	for (const Message& message : to_follower) CHECK(std::holds_alternative<Pong>(message));
	CHECK_EQ(pair.seen_by_main.size(), std::size_t{20 * 13});
}

TEST(session_deadlines_tell_the_host_when_to_wake) {
	Pair pair;
	pair.pump();
	const std::uint64_t start = pair.now;
	CHECK_EQ(*pair.follower.next_deadline(), start + kPingAfterMs);
	CHECK_EQ(*pair.main.next_deadline(), start + kSilenceTimeoutMs);
	pair.now = *pair.follower.next_deadline();
	pair.follower.tick(pair.now);
	pair.pump();
	CHECK_EQ(*pair.follower.next_deadline(), pair.now + kPingAfterMs);
	CHECK_EQ(*pair.main.next_deadline(), pair.now + kSilenceTimeoutMs);
}

TEST(session_a_follower_that_only_listens_still_keeps_the_connection) {
	Pair pair;
	pair.pump();
	for (int round = 0; round < 60; ++round) {
		auto manifest = std::make_shared<Manifest>();
		manifest->generation = static_cast<std::uint64_t>(round + 2);
		pair.main.offer_manifest(manifest);
		pair.advance(10000);
	}
	CHECK(pair.main.accepted() && pair.follower.established());
	CHECK_EQ(count_events<ManifestReceived>(pair.follower_events), 60);
}

TEST(session_a_dead_main_is_noticed_after_ninety_seconds) {
	Pair pair;
	pair.pump();
	pair.follower_reachable = false;
	const std::uint64_t start = pair.now;
	while (!pair.follower.closed() && pair.now < start + 200000) pair.advance(1000);
	CHECK(pair.follower_close() == CloseReason::timeout);
	CHECK_EQ(pair.now - start, kSilenceTimeoutMs);
}

TEST(session_a_dead_follower_is_noticed_after_ninety_seconds) {
	Pair pair;
	pair.pump();
	pair.main_reachable = false;
	const std::uint64_t start = pair.now;
	while (!pair.main.closed() && pair.now < start + 200000) pair.advance(1000);
	CHECK(pair.main_close() == CloseReason::timeout);
	CHECK_EQ(pair.now - start, kSilenceTimeoutMs);
}

TEST(session_a_transfer_that_never_comes_is_given_up_after_a_minute) {
	Pair pair;
	pair.answer_requests = false;
	pair.pump();
	CHECK(pair.follower.request(support::id_of(1), pair.now));
	const std::uint64_t start = pair.now;
	while (!pair.follower.closed() && pair.now < start + 200000) pair.advance(1000);
	CHECK(pair.follower_close() == CloseReason::stalled);
	CHECK_EQ(pair.now - start, kTransferStallMs);
}

TEST(session_cut_at_every_byte_of_a_small_transfer) {
	const auto entries = support::sample_entries(40, 6);
	std::size_t full = 0;
	{
		Pair pair;
		pair.playlists[support::id_of(7)] = entries;
		pair.pump();
		pair.follower.request(support::id_of(7), pair.now);
		pair.pump();
		full = pair.delivered_to_follower;
		CHECK(find_event<PlaylistReceived>(pair.follower_events) != nullptr);
	}
	CHECK(full > 500);
	for (std::size_t cut = 0; cut < full; ++cut) {
		Pair pair;
		pair.playlists[support::id_of(7)] = entries;
		pair.follower_limit = cut;
		pair.pump();
		if (pair.follower.established()) pair.follower.request(support::id_of(7), pair.now);
		pair.pump();
		CHECK(find_event<PlaylistReceived>(pair.follower_events) == nullptr);
		CHECK(find_event<SessionClosed>(pair.follower_events) == nullptr);
	}
}

TEST(session_cut_around_the_part_borders_of_a_large_transfer) {
	const auto entries = support::sample_entries(15000, 8);
	std::vector<std::size_t> borders;
	std::size_t full = 0;
	{
		Pair pair;
		pair.playlists[support::id_of(7)] = entries;
		pair.pump();
		pair.follower.request(support::id_of(7), pair.now);
		pair.pump();
		full = pair.delivered_to_follower;
		FrameReader reader;
		reader.feed(pair.seen_by_follower);
		std::uint8_t type = 0;
		Bytes payload;
		std::size_t offset = 0;
		while (reader.next(type, payload) == FrameReader::Status::frame) {
			offset += kFrameHeaderBytes + payload.size();
			borders.push_back(offset);
		}
	}
	CHECK(borders.size() >= 4);
	std::vector<std::size_t> cuts;
	for (std::size_t border : borders) {
		for (std::size_t delta = 0; delta <= 12; ++delta) {
			if (border >= delta) cuts.push_back(border - delta);
			cuts.push_back(border + delta);
		}
	}
	support::Random random(31);
	for (int i = 0; i < 60; ++i) cuts.push_back(random.below(static_cast<std::uint32_t>(full)));
	for (std::size_t cut : cuts) {
		if (cut >= full) continue;
		Pair pair;
		pair.playlists[support::id_of(7)] = entries;
		pair.follower_limit = cut;
		pair.pump();
		if (pair.follower.established()) pair.follower.request(support::id_of(7), pair.now);
		pair.pump();
		CHECK(find_event<PlaylistReceived>(pair.follower_events) == nullptr);
		CHECK(find_event<SessionClosed>(pair.follower_events) == nullptr);
	}
}

TEST(session_manifests_are_not_piled_up_for_a_slow_follower) {
	Pair pair;
	pair.pump();
	pair.follower_reachable = false;
	for (std::uint64_t generation = 10; generation < 500; ++generation) {
		auto manifest = std::make_shared<Manifest>();
		manifest->generation = generation;
		manifest->entries.push_back({support::id_of(1), support::hash_of(1), 1, Id(), std::string(900, 'n')});
		pair.main.offer_manifest(manifest);
		pair.pump();
	}
	CHECK(pair.main.output().size() < 4096);
	pair.follower_reachable = true;
	pair.pump();
	int count = 0;
	std::uint64_t last = 0;
	for (const auto& event : pair.follower_events) {
		if (const auto* received = std::get_if<ManifestReceived>(&event)) {
			++count;
			last = received->manifest.generation;
		}
	}
	CHECK(count <= 2);
	CHECK_EQ(last, std::uint64_t{499});
}

TEST(session_a_manifest_waits_for_the_end_of_a_running_transfer) {
	Pair pair;
	pair.playlists[support::id_of(7)] = support::sample_entries(30000, 2);
	pair.chunk = 50000;
	pair.pump();
	pair.follower.request(support::id_of(7), pair.now);
	for (int i = 0; i < 6; ++i) pair.step();
	auto manifest = std::make_shared<Manifest>();
	manifest->generation = 77;
	pair.main.offer_manifest(manifest);
	pair.pump();
	bool manifest_seen = false;
	bool last_part_seen = false;
	bool part_seen = false;
	for (const Message& message : messages_in(pair.seen_by_follower)) {
		if (const auto* part = std::get_if<PlaylistPart>(&message)) {
			part_seen = true;
			CHECK(!manifest_seen);
			if (part->last) last_part_seen = true;
		} else if (std::holds_alternative<Manifest>(message)) {
			CHECK(!part_seen || last_part_seen);
			manifest_seen = true;
		}
	}
	CHECK(manifest_seen && last_part_seen);
	CHECK(find_event<PlaylistReceived>(pair.follower_events) != nullptr);
}

TEST(session_goodbye_from_either_side) {
	Pair a;
	a.pump();
	a.main.say_bye();
	a.pump();
	CHECK(a.follower_close() == CloseReason::peer_said_bye);
	CHECK(a.main.closed());
	Pair b;
	b.pump();
	b.follower.say_bye();
	b.pump();
	CHECK(b.main_close() == CloseReason::peer_said_bye);
	CHECK(b.follower.closed());
}

TEST(session_follower_refuses_playlist_data_it_did_not_ask_for) {
	FollowerSession follower(windows_platform(), follower_identity(), std::nullopt, 0);
	greeting_for_follower(follower, 0);
	CHECK(follower.established());
	PlaylistPart part;
	part.id = support::id_of(5);
	part.last = true;
	follower.receive(frame(part), 0);
	const auto events = follower.take_events();
	const auto* closed = find_event<SessionClosed>(events);
	CHECK(closed != nullptr && closed->reason == CloseReason::protocol_error);
}

TEST(session_follower_checks_how_the_parts_fit) {
	const std::vector<Entry> entries = {{"file://a", 0}, {"file://b", 0}};
	const ContentHash hash = content_hash(windows_platform(), entries);
	EntryEncoder encoder;
	Bytes first;
	Bytes second;
	encoder.append(entries[0], first);
	encoder.append(entries[1], second);
	const auto part = [&](std::uint32_t index, bool last, const Bytes& data) {
		PlaylistPart result;
		result.id = support::id_of(5);
		result.hash = hash;
		result.total_entries = 2;
		result.part_index = index;
		result.last = last;
		result.data = data;
		return result;
	};
	const auto run = [&](const std::vector<PlaylistPart>& parts) {
		FollowerSession follower(windows_platform(), follower_identity(), std::nullopt, 0);
		greeting_for_follower(follower, 0);
		follower.request(support::id_of(5), 0);
		std::vector<FollowerEvent> events;
		for (const PlaylistPart& item : parts) {
			follower.receive(frame(item), 0);
			for (auto& event : follower.take_events()) events.push_back(std::move(event));
		}
		return events;
	};

	const auto good = run({part(0, false, first), part(1, true, second)});
	const auto* received = find_event<PlaylistReceived>(good);
	CHECK(received != nullptr && received->entries == entries);

	const auto expect_refused = [&](const std::vector<PlaylistPart>& parts) {
		const auto events = run(parts);
		const auto* closed = find_event<SessionClosed>(events);
		CHECK(find_event<PlaylistReceived>(events) == nullptr);
		CHECK(closed != nullptr && closed->reason == CloseReason::protocol_error);
	};
	expect_refused({part(1, false, first)});
	expect_refused({part(0, false, first), part(0, true, second)});
	expect_refused({part(0, false, first), part(2, true, second)});
	expect_refused({part(0, true, first)});
	PlaylistPart other_hash = part(1, true, second);
	other_hash.hash = support::hash_of(9);
	expect_refused({part(0, false, first), other_hash});
	PlaylistPart other_total = part(1, true, second);
	other_total.total_entries = 3;
	expect_refused({part(0, false, first), other_total});
	PlaylistPart other_id = part(1, true, second);
	other_id.id = support::id_of(6);
	expect_refused({part(0, false, first), other_id});
	Bytes changed = second;
	changed.back() = 1;
	expect_refused({part(0, false, first), part(1, true, changed)});
	Bytes garbage = {0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF};
	expect_refused({part(0, true, garbage)});
	Bytes both = first;
	both.insert(both.end(), second.begin(), second.end());
	Bytes extra = both;
	extra.insert(extra.end(), second.begin(), second.end());
	expect_refused({part(0, true, extra)});
	const auto whole = run({part(0, true, both)});
	CHECK(find_event<PlaylistReceived>(whole) != nullptr);
}

TEST(session_follower_refuses_other_surprises_from_a_main) {
	const auto closes_on = [](const Message& message) {
		FollowerSession follower(windows_platform(), follower_identity(), std::nullopt, 0);
		greeting_for_follower(follower, 0);
		follower.receive(frame(message), 0);
		const auto events = follower.take_events();
		const auto* closed = find_event<SessionClosed>(events);
		return closed != nullptr && closed->reason == CloseReason::protocol_error;
	};
	CHECK(closes_on(Gone{support::id_of(1)}));
	CHECK(closes_on(Hello{}));
	CHECK(closes_on(Get{support::id_of(1)}));
	CHECK(closes_on(Challenge{}));
	CHECK(closes_on(Welcome{}));
	CHECK(closes_on(Refused{RefusedReason::key}));
	Manifest twice;
	twice.entries.push_back({support::id_of(1), support::hash_of(1), 1, Id(), "a"});
	twice.entries.push_back({support::id_of(1), support::hash_of(2), 2, Id(), "b"});
	CHECK(closes_on(twice));
	CHECK(!closes_on(Manifest{}));
	CHECK(!closes_on(Pong{1}));
	CHECK(!closes_on(Ping{1}));

	FollowerSession early(windows_platform(), follower_identity(), std::nullopt, 0);
	early.receive(frame(Manifest{}), 0);
	CHECK(early.closed());
	FollowerSession no_id(windows_platform(), follower_identity(), std::nullopt, 0);
	no_id.receive(frame(Challenge{}), 0);
	CHECK(no_id.closed());
	FollowerSession oversized(windows_platform(), follower_identity(), std::nullopt, 0);
	const Bytes header = {0xFF, 0xFF, 0xFF, 0x7F, 5};
	oversized.receive(header, 0);
	CHECK(oversized.closed());
	FollowerSession unknown(windows_platform(), follower_identity(), std::nullopt, 0);
	const Bytes strange = {0, 0, 0, 0, 99};
	unknown.receive(strange, 0);
	CHECK(unknown.closed());
}

TEST(session_main_refuses_surprises_from_a_follower) {
	const auto closes_on = [](const Message& message, bool greeted) {
		MainSession main(windows_platform(), main_identity(), {}, 0);
		if (greeted) greet_main(main, 0);
		main.receive(frame(message), 0);
		const auto events = main.take_events();
		const auto* closed = find_event<SessionClosed>(events);
		return closed != nullptr && closed->reason == CloseReason::protocol_error;
	};
	CHECK(closes_on(Get{support::id_of(1)}, false));
	CHECK(closes_on(Ping{1}, false));
	CHECK(closes_on(Manifest{}, false));
	CHECK(closes_on(Hello{}, false));
	CHECK(closes_on(Manifest{}, true));
	CHECK(closes_on(Challenge{}, true));
	CHECK(closes_on(Welcome{}, true));
	CHECK(closes_on(PlaylistPart{}, true));
	CHECK(closes_on(Gone{support::id_of(1)}, true));
	CHECK(closes_on(Refused{RefusedReason::full}, true));
	CHECK(closes_on(Get{Id()}, true));
	Hello again;
	again.follower_id = support::id_of(2);
	CHECK(closes_on(again, true));
	CHECK(!closes_on(Ping{1}, true));
	CHECK(!closes_on(Pong{1}, true));
	CHECK(!closes_on(Get{support::id_of(1)}, true));
}

TEST(session_main_limits_queued_requests) {
	MainSession main(windows_platform(), main_identity(), {}, 0);
	greet_main(main, 0);
	for (std::size_t i = 0; i < kMaxQueuedRequests; ++i) main.receive(frame(Get{support::id_of(static_cast<std::uint8_t>(i + 1))}), 0);
	CHECK(!main.closed());
	const auto events = main.take_events();
	CHECK_EQ(count_events<PlaylistWanted>(events), 1);
	main.receive(frame(Get{support::id_of(99)}), 0);
	CHECK(main.closed());
}

TEST(session_main_drops_a_follower_that_asks_and_never_reads) {
	MainSession main(windows_platform(), main_identity(), {}, 0);
	greet_main(main, 0);
	Bytes pings;
	for (int i = 0; i < 1000; ++i) encode_frame(Ping{static_cast<std::uint64_t>(i)}, pings);
	for (int round = 0; round < 400 && !main.closed(); ++round) main.receive(pings, 0);
	CHECK(main.closed());
	const auto events = main.take_events();
	const auto* closed = find_event<SessionClosed>(events);
	CHECK(closed != nullptr && closed->reason == CloseReason::flooded);
	CHECK(main.output().size() <= kMaxQueuedOutput + 64);
}

TEST(session_answers_from_the_host_that_nobody_asked_for_are_ignored) {
	MainSession main(windows_platform(), main_identity(), {}, 0);
	greet_main(main, 0);
	main.provide_playlist(support::id_of(1), support::content_of({{"file://a", 0}}));
	main.playlist_missing(support::id_of(1));
	CHECK(!main.has_output());
	main.receive(frame(Get{support::id_of(1)}), 0);
	main.provide_playlist(support::id_of(2), support::content_of({{"file://a", 0}}));
	CHECK(!main.has_output());
	main.provide_playlist(support::id_of(1), support::content_of({{"file://a", 0}}));
	CHECK(main.has_output());
	CHECK(!main.closed());
}

TEST(session_nothing_happens_after_a_session_closed) {
	Pair pair;
	pair.pump();
	pair.main.say_bye();
	pair.pump();
	pair.main.receive(frame(Get{support::id_of(1)}), pair.now);
	pair.main.offer_manifest(std::make_shared<Manifest>());
	pair.main.tick(pair.now + 1000000);
	pair.follower.receive(frame(Manifest{}), pair.now);
	pair.follower.tick(pair.now + 1000000);
	CHECK(!pair.follower.request(support::id_of(1), pair.now));
	CHECK(pair.main.take_events().empty());
	CHECK(pair.follower.take_events().empty());
	CHECK(!pair.main.has_output());
	CHECK(!pair.follower.has_output());
}

TEST(session_random_bytes_never_break_either_side) {
	support::Random random(404);
	for (int round = 0; round < 4000; ++round) {
		MainSession main(windows_platform(), main_identity(), {}, 0);
		FollowerSession follower(windows_platform(), follower_identity(), std::nullopt, 0);
		if (random.below(2) == 0) greet_main(main, 0);
		if (random.below(2) == 0) greeting_for_follower(follower, 0);
		for (int burst = 0; burst < 4; ++burst) {
			Bytes data = random.bytes(random.below(60));
			if (data.size() >= 5 && random.below(3) != 0) {
				data[0] = static_cast<std::uint8_t>(random.below(40));
				data[1] = 0;
				data[2] = 0;
				data[3] = 0;
				data[4] = static_cast<std::uint8_t>(random.below(13));
			}
			main.receive(data, burst);
			follower.receive(data, burst);
			for (const auto& event : main.take_events()) {
				if (const auto* wanted = std::get_if<PlaylistWanted>(&event)) main.playlist_missing(wanted->id);
			}
			follower.take_events();
			main.consumed(main.output().size());
			follower.consumed(follower.output().size());
		}
	}
}

TEST(session_damaged_streams_never_break_the_follower) {
	support::Random random(909);
	Pair source;
	source.playlists[support::id_of(7)] = support::sample_entries(300, 12);
	source.manifest = std::make_shared<Manifest>(manifest_for(source.playlists));
	source.pump();
	source.follower.request(support::id_of(7), source.now);
	source.pump();
	const Bytes good = source.seen_by_follower;
	for (int round = 0; round < 3000; ++round) {
		Bytes data = good;
		const int flips = 1 + static_cast<int>(random.below(3));
		for (int i = 0; i < flips; ++i) data[random.below(static_cast<std::uint32_t>(data.size()))] = random.byte();
		FollowerSession follower(windows_platform(), follower_identity(), std::nullopt, 0);
		std::size_t offset = 0;
		bool asked = false;
		while (offset < data.size() && !follower.closed()) {
			const std::size_t count = (std::min)(data.size() - offset, static_cast<std::size_t>(1 + random.below(3000)));
			follower.receive(ByteView(data.data() + offset, count), 0);
			offset += count;
			if (follower.established() && !asked) asked = follower.request(support::id_of(7), 0);
			for (const auto& event : follower.take_events()) {
				if (const auto* received = std::get_if<PlaylistReceived>(&event)) {
					CHECK(received->hash == content_hash(windows_platform(), received->entries));
				}
			}
			follower.consumed(follower.output().size());
		}
	}
}

TEST(session_main_gives_up_on_a_follower_that_stops_reading) {
	Pair pair;
	pair.playlists[support::id_of(7)] = support::sample_entries(30000, 3);
	pair.pump();
	CHECK(pair.follower.request(support::id_of(7), pair.now));
	pair.follower_reachable = false;
	pair.pump();
	const std::uint64_t start = pair.now;
	CHECK(*pair.main.next_deadline() == start + kTransferStallMs);
	while (!pair.main.closed() && pair.now < start + 200000) pair.advance(1000);
	CHECK(pair.main_close() == CloseReason::stalled);
	CHECK_EQ(pair.now - start, kTransferStallMs);
}

TEST(session_short_timings_can_be_given) {
	SessionTimings timings;
	timings.handshake_ms = 300;
	MainSession main(windows_platform(), main_identity(), {}, 1000, timings);
	main.tick(1299);
	CHECK(!main.closed());
	main.tick(1300);
	CHECK(main.closed());
	FollowerSession follower(windows_platform(), follower_identity(), std::nullopt, 1000, timings);
	CHECK_EQ(*follower.next_deadline(), std::uint64_t{1300});
	follower.tick(1300);
	CHECK(follower.closed());
}

TEST(session_a_clock_that_steps_back_closes_nothing) {
	Pair pair;
	pair.pump();
	pair.main.tick(pair.now - 4000);
	pair.follower.tick(pair.now - 4000);
	CHECK(pair.main.accepted() && pair.follower.established());
}
