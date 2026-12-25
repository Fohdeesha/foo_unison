#include "harness.h"
#include "host/platform_win.h"
#include "support.h"
#include "test.h"

#include <algorithm>

using namespace unison;
using namespace unison::net;
using harness::Bench;
using harness::Follower;
using harness::Got;
using harness::RawFollower;
using harness::Station;
using harness::stretched;

namespace {

SessionTimings quick_timings() {
	SessionTimings timings;
	timings.handshake_ms = stretched(600);
	timings.ping_after_ms = stretched(150);
	timings.silence_ms = stretched(1500);
	timings.stall_ms = stretched(700);
	return timings;
}

ServerConfig quick_server(const std::string& key = {}) {
	ServerConfig config = harness::server_config(key);
	config.timings = quick_timings();
	return config;
}

ClientConfig quick_client(const std::string& name, const std::string& key = {}) {
	ClientConfig config = harness::client_config(name, key);
	config.timings = quick_timings();
	return config;
}

std::uint64_t processor_time_us() {
	FILETIME created;
	FILETIME exited;
	FILETIME kernel;
	FILETIME user;
	GetProcessTimes(GetCurrentProcess(), &created, &exited, &kernel, &user);
	const auto ticks = [](const FILETIME& time) { return (static_cast<std::uint64_t>(time.dwHighDateTime) << 32) | time.dwLowDateTime; };
	return (ticks(kernel) + ticks(user)) / 10;
}

template <typename Action>
std::uint64_t time_of(Action action) {
	const std::uint64_t before = harness::now();
	action();
	return harness::now() - before;
}

std::string knock(std::uint16_t port, const std::string& key, const char* source) {
	RawFollower raw(port, key, source);
	if (raw.socket == INVALID_SOCKET) return "no connection";
	if (raw.establish(3000)) return "welcomed";
	for (const auto& event : raw.events) {
		const auto* closed = std::get_if<SessionClosed>(&event);
		if (closed) return closed->reason == CloseReason::refused_key ? "refused key" : std::string("closed: ") + describe(closed->reason);
	}
	return raw.closed_by_peer ? "turned away" : "no answer";
}

}

TEST(net_follower_connects_and_is_given_the_playlist_list) {
	LIMIT(30);
	Bench bench;
	CHECK(bench.started);
	Station station(bench.queue, bench.reactor, harness::server_config());
	station.add("Road trip", support::sample_entries(40, 1));
	station.add("\xE6\xB5\x8B\xE8\xAF\x95", support::sample_entries(3, 2));
	station.add("Empty", {});
	station.publish();
	CHECK(station.open());
	CHECK(station.tcp_port != 0);
	CHECK(station.udp_port != 0);
	Follower follower(bench.queue, bench.reactor, harness::client_config("Kitchen"));
	follower.connect(station.tcp_port, station.config.identity.id);
	CHECK(bench.queue.pump_until([&] { return !follower.manifests.empty(); }, 5000));
	CHECK_EQ(follower.established, 1);
	CHECK(follower.main_id == station.config.identity.id);
	CHECK(follower.main_name == "Main under test");
	CHECK(follower.order == "cEM");
	if (!follower.manifests.empty()) CHECK(follower.manifests[0] == *station.current);
	CHECK(bench.queue.pump_until([&] { return station.joined.size() == 1; }, 3000));
	if (station.joined.size() == 1) CHECK(station.joined[0].name == "Kitchen");
	station.add("Added later", support::sample_entries(5, 3));
	station.publish();
	CHECK(bench.queue.pump_until([&] { return follower.manifests.size() == 2; }, 3000));
	if (follower.manifests.size() == 2) CHECK(follower.manifests[1] == *station.current);
	CHECK(follower.ended.empty());
	CHECK(station.left.empty());
}

TEST(net_follower_refuses_a_main_that_is_not_the_one_it_follows) {
	LIMIT(30);
	Bench bench;
	Station station(bench.queue, bench.reactor, harness::server_config());
	CHECK(station.open());
	Follower follower(bench.queue, bench.reactor, harness::client_config("Kitchen"));
	follower.connect(station.tcp_port, random_id(windows_platform()));
	CHECK(bench.queue.pump_until([&] { return !follower.ended.empty(); }, 5000));
	if (!follower.ended.empty()) CHECK(follower.ended[0].reason == CloseReason::other_main);
	CHECK_EQ(follower.established, 0);
}

TEST(net_fetches_playlists_of_every_size_intact) {
	LIMIT(180);
	Bench bench;
	Station station(bench.queue, bench.reactor, harness::server_config());
	const std::size_t sizes[] = {0, 1, 2, 700, 20000, 250000};
	std::vector<Id> ids;
	for (std::size_t size : sizes) ids.push_back(station.add("Size " + std::to_string(size), support::sample_entries(size, size + 7)));
	station.publish();
	CHECK(station.open());
	Follower follower(bench.queue, bench.reactor, harness::client_config("Kitchen"));
	follower.connect(station.tcp_port);
	CHECK(bench.queue.pump_until([&] { return !follower.manifests.empty(); }, 5000));
	const std::uint64_t start = harness::now();
	for (const Id& id : ids) follower.client->request(id);
	CHECK(bench.queue.pump_until([&] { return follower.playlists.size() == ids.size(); }, 120000));
	const std::uint64_t took = harness::now() - start;
	CHECK_EQ(follower.playlists.size(), ids.size());
	for (std::size_t i = 0; i < ids.size() && i < follower.playlists.size(); ++i) {
		const Got& got = follower.playlists[i];
		CHECK(got.id == ids[i]);
		CHECK(got.entries == station.playlists[ids[i]].entries);
		CHECK(got.hash == content_hash(windows_platform(), got.entries));
	}
	CHECK_EQ(station.requests, static_cast<int>(ids.size()));
	const Id unknown = random_id(windows_platform());
	follower.client->request(unknown);
	CHECK(bench.queue.pump_until([&] { return follower.gone.size() == 1; }, 5000));
	if (follower.gone.size() == 1) CHECK(follower.gone[0] == unknown);
	follower.client->request(ids[3]);
	follower.client->request(ids[3]);
	follower.client->request(ids[2]);
	CHECK(bench.queue.pump_until([&] { return follower.playlists.size() == ids.size() + 3; }, 10000));
	bench.queue.pump_for(200);
	CHECK_EQ(follower.playlists.size(), ids.size() + 3);
	follower.client->request(ids[4]);
	follower.client->request(ids[1]);
	follower.client->request(ids[1]);
	follower.client->request(ids[1]);
	CHECK(bench.queue.pump_until([&] { return follower.playlists.size() == ids.size() + 5; }, 10000));
	bench.queue.pump_for(200);
	CHECK_EQ(follower.playlists.size(), ids.size() + 5);
	CHECK(follower.ended.empty());
	CHECK(follower.order_is_sane());
	harness::note("six playlists, 270,703 entries in all, crossed in %llu ms", took);
}

TEST(net_network_key_must_match_on_both_sides) {
	LIMIT(60);
	Bench bench;
	Station locked(bench.queue, bench.reactor, harness::server_config("orange"));
	CHECK(locked.open());
	Follower right(bench.queue, bench.reactor, harness::client_config("Right", "orange"));
	Follower wrong(bench.queue, bench.reactor, harness::client_config("Wrong", "apple"));
	Follower none(bench.queue, bench.reactor, harness::client_config("None"));
	right.connect(locked.tcp_port);
	wrong.connect(locked.tcp_port);
	none.connect(locked.tcp_port);
	CHECK(bench.queue.pump_until([&] { return right.established == 1 && !wrong.ended.empty() && !none.ended.empty(); }, 5000));
	CHECK_EQ(wrong.established, 0);
	CHECK_EQ(none.established, 0);
	if (!wrong.ended.empty()) {
		CHECK(wrong.ended[0].reason == CloseReason::refused_key);
		CHECK(!wrong.ended[0].was_established);
	}
	if (!none.ended.empty()) CHECK(none.ended[0].reason == CloseReason::refused_key);
	CHECK(bench.queue.pump_until([&] { return locked.left.size() == 2; }, 5000));
	for (const PeerLeft& who : locked.left) {
		CHECK(!who.was_follower);
		CHECK(who.reason == CloseReason::refused_key);
	}
	CHECK_EQ(locked.joined.size(), std::size_t{1});
	Station open_main(bench.queue, bench.reactor, harness::server_config());
	CHECK(open_main.open());
	Follower keyed(bench.queue, bench.reactor, harness::client_config("Keyed", "orange"));
	keyed.connect(open_main.tcp_port);
	CHECK(bench.queue.pump_until([&] { return !keyed.ended.empty(); }, 5000));
	if (!keyed.ended.empty()) CHECK(keyed.ended[0].reason == CloseReason::main_failed_key_check);
	CHECK_EQ(keyed.established, 0);
}

TEST(net_main_takes_sixteen_followers_and_tells_the_next_it_is_full) {
	LIMIT(60);
	Bench bench;
	Station station(bench.queue, bench.reactor, harness::server_config());
	station.add("One", support::sample_entries(10, 1));
	station.publish();
	CHECK(station.open());
	std::vector<std::unique_ptr<Follower>> followers;
	for (int i = 0; i < 16; ++i) {
		followers.push_back(std::make_unique<Follower>(bench.queue, bench.reactor, harness::client_config("Follower " + std::to_string(i))));
		followers.back()->connect(station.tcp_port);
	}
	CHECK(bench.queue.pump_until([&] { return std::all_of(followers.begin(), followers.end(), [](const auto& follower) { return !follower->manifests.empty(); }); }, 10000));
	CHECK_EQ(station.followers_now(), std::size_t{16});
	Follower extra(bench.queue, bench.reactor, harness::client_config("Seventeenth"));
	extra.connect(station.tcp_port);
	CHECK(bench.queue.pump_until([&] { return !extra.ended.empty(); }, 5000));
	if (!extra.ended.empty()) CHECK(extra.ended[0].reason == CloseReason::refused_full);
	CHECK_EQ(extra.established, 0);
	followers[3]->destroy();
	CHECK(bench.queue.pump_until([&] { return station.followers_now() == 15; }, 5000));
	Follower late(bench.queue, bench.reactor, harness::client_config("Late"));
	late.connect(station.tcp_port);
	CHECK(bench.queue.pump_until([&] { return !late.manifests.empty(); }, 5000));
	CHECK_EQ(station.followers_now(), std::size_t{16});
}

TEST(net_twenty_four_followers_arriving_together_never_make_more_than_sixteen) {
	LIMIT(60);
	Bench bench;
	Station station(bench.queue, bench.reactor, harness::server_config());
	CHECK(station.open());
	std::vector<std::unique_ptr<Follower>> followers;
	for (int i = 0; i < 24; ++i) followers.push_back(std::make_unique<Follower>(bench.queue, bench.reactor, harness::client_config("Follower " + std::to_string(i))));
	for (auto& follower : followers) follower->connect(station.tcp_port);
	const auto settled = [&] { return std::all_of(followers.begin(), followers.end(), [](const auto& follower) { return follower->established == 1 || !follower->ended.empty(); }); };
	CHECK(bench.queue.pump_until(settled, 10000));
	bench.queue.pump_for(300);
	const auto accepted = std::count_if(followers.begin(), followers.end(), [](const auto& follower) { return follower->established == 1 && follower->ended.empty(); });
	const auto full = std::count_if(followers.begin(), followers.end(), [](const auto& follower) { return !follower->ended.empty() && follower->ended[0].reason == CloseReason::refused_full; });
	CHECK_EQ(accepted, 16);
	CHECK_EQ(full, 8);
	CHECK_EQ(station.followers_now(), std::size_t{16});
}

TEST(net_connections_opened_before_the_main_filled_up_are_refused_at_the_greeting) {
	LIMIT(60);
	Bench bench;
	Station station(bench.queue, bench.reactor, harness::server_config());
	CHECK(station.open());
	std::vector<std::unique_ptr<RawFollower>> waiting;
	for (int i = 0; i < 20; ++i) waiting.push_back(std::make_unique<RawFollower>(station.tcp_port));
	bench.queue.pump_for(300);
	int accepted = 0;
	int full = 0;
	for (auto& raw : waiting) {
		if (raw->establish(3000)) {
			++accepted;
			continue;
		}
		for (const auto& event : raw->events) {
			const auto* closed = std::get_if<SessionClosed>(&event);
			if (closed && closed->reason == CloseReason::refused_full) ++full;
		}
	}
	CHECK_EQ(accepted, 16);
	CHECK_EQ(full, 4);
	CHECK(bench.queue.pump_until([&] { return station.joined.size() == 16; }, 3000));
	bench.queue.pump_for(200);
	CHECK_EQ(station.joined.size(), std::size_t{16});
}

TEST(net_main_notices_followers_that_leave_in_every_way) {
	LIMIT(60);
	Bench bench;
	Station station(bench.queue, bench.reactor, quick_server());
	station.add("One", support::sample_entries(10, 1));
	station.publish();
	CHECK(station.open());
	{
		Follower polite(bench.queue, bench.reactor, quick_client("Polite"));
		polite.connect(station.tcp_port);
		CHECK(bench.queue.pump_until([&] { return polite.established == 1; }, 5000));
	}
	CHECK(bench.queue.pump_until([&] { return station.left.size() == 1; }, 5000));
	if (station.left.size() == 1) {
		CHECK(station.left[0].reason == CloseReason::peer_said_bye);
		CHECK(station.left[0].was_follower);
		CHECK(station.left[0].name == "Polite");
	}
	{
		RawFollower raw(station.tcp_port);
		CHECK(raw.establish(3000));
		harness::raw_abort(raw.socket);
		raw.socket = INVALID_SOCKET;
	}
	CHECK(bench.queue.pump_until([&] { return station.left.size() == 2; }, 5000));
	if (station.left.size() == 2) {
		CHECK(station.left[1].was_follower);
		CHECK(station.left[1].reason == CloseReason::none);
		CHECK(!station.left[1].why.empty());
	}
	{
		RawFollower raw(station.tcp_port);
		CHECK(raw.establish(3000));
		raw.drain(400);
		closesocket(raw.socket);
		raw.socket = INVALID_SOCKET;
	}
	CHECK(bench.queue.pump_until([&] { return station.left.size() == 3; }, 5000));
	if (station.left.size() == 3) CHECK_EQ(station.left[2].why, std::string("the other side closed the connection"));
	{
		RawFollower raw(station.tcp_port);
		CHECK(raw.establish(3000));
		raw.drain(400);
		station.add("Unread", support::sample_entries(10, 9));
		station.publish();
		bench.queue.pump_for(300);
		closesocket(raw.socket);
		raw.socket = INVALID_SOCKET;
	}
	CHECK(bench.queue.pump_until([&] { return station.left.size() == 4; }, 5000));
	if (station.left.size() == 4) {
		CHECK(station.left[3].was_follower);
		harness::note("a follower that closed with unread data is reported as: %s", station.left[3].why.c_str());
	}
	{
		RawFollower raw(station.tcp_port);
		CHECK(raw.establish(3000));
		const std::uint64_t start = harness::now();
		CHECK(bench.queue.pump_until([&] { return station.left.size() == 5; }, 6000));
		const std::uint64_t took = harness::now() - start;
		CHECK(took >= 1300);
		if (station.left.size() == 5) CHECK(station.left[4].reason == CloseReason::timeout);
		harness::note("a follower that went silent was dropped after %llu ms (limit set to 1500)", took);
	}
	CHECK_EQ(station.followers_now(), std::size_t{0});
}

TEST(net_followers_that_only_listen_stay_connected_by_their_own_pings) {
	LIMIT(60);
	Bench bench;
	Station station(bench.queue, bench.reactor, quick_server());
	station.publish();
	CHECK(station.open());
	std::vector<std::unique_ptr<Follower>> followers;
	for (int i = 0; i < 6; ++i) {
		followers.push_back(std::make_unique<Follower>(bench.queue, bench.reactor, quick_client("Follower " + std::to_string(i))));
		followers.back()->connect(station.tcp_port);
	}
	CHECK(bench.queue.pump_until([&] { return station.joined.size() == 6; }, 5000));
	bench.queue.pump_for(stretched(4500));
	CHECK(station.left.empty());
	for (const auto& follower : followers) {
		CHECK(follower->ended.empty());
		CHECK_EQ(follower->established, 1);
	}
}

TEST(net_follower_is_told_when_the_main_stops_in_the_middle_of_a_transfer) {
	LIMIT(180);
	Bench bench;
	Bench remote;
	CHECK(remote.started);
	Station station(bench.queue, bench.reactor, harness::server_config());
	const Id big = station.add("Big", support::sample_entries(400000, 5));
	station.publish();
	CHECK(station.open());
	Follower follower(remote.queue, remote.reactor, harness::client_config("Kitchen"));
	const auto pump_both = [&bench, &remote](const std::function<bool()>& done, std::uint64_t timeout_ms) {
		return remote.queue.pump_until([&bench, &done] {
			bench.queue.pump();
			return done();
		}, timeout_ms);
	};
	follower.connect(station.tcp_port);
	CHECK(pump_both([&] { return !follower.manifests.empty(); }, 5000));
	const HANDLE gate = CreateEventW(nullptr, TRUE, FALSE, nullptr);
	CHECK(gate != nullptr);
	follower.client->request(big);
	remote.reactor.run([gate] { WaitForSingleObject(gate, stretched(20000)); });
	CHECK(pump_both([&] { return station.requests == 1; }, 5000));
	bench.queue.pump_for(300);
	const std::uint64_t took = time_of([&] { station.close(); });
	if (gate) SetEvent(gate);
	CHECK(took < stretched(2500));
	CHECK(pump_both([&] { return !follower.ended.empty() || !follower.playlists.empty(); }, 20000));
	CHECK(follower.playlists.empty());
	CHECK_EQ(follower.received, std::size_t{0});
	CHECK(!follower.ended.empty());
	if (!follower.ended.empty()) {
		CHECK(follower.ended[0].was_established);
		CHECK(follower.ended[0].reason == CloseReason::none);
	}
	harness::note("closing a main in the middle of sending 400,000 entries, with the follower's thread held, took %llu ms; the follower saw: %s", took, follower.ended.empty() ? "the whole playlist" : follower.ended[0].why.c_str());
	if (gate) CloseHandle(gate);
	CHECK(station.open());
	follower.playlists.clear();
	follower.connect(station.tcp_port);
	CHECK(pump_both([&] { return follower.manifests.size() >= 2; }, 5000));
	follower.client->request(big);
	CHECK(pump_both([&] { return !follower.playlists.empty(); }, 120000));
	if (!follower.playlists.empty()) CHECK(follower.playlists[0].entries == station.playlists[big].entries);
	CHECK(follower.order_is_sane());
}

TEST(net_main_drops_a_follower_that_asks_and_then_stops_reading) {
	LIMIT(120);
	Bench bench;
	ServerConfig config = quick_server();
	config.timings.silence_ms = stretched(10000);
	Station station(bench.queue, bench.reactor, config);
	const Id big = station.add("Big", support::sample_entries(400000, 5));
	const Id modest = station.add("Small", support::sample_entries(500, 6));
	station.publish();
	CHECK(station.open());
	Follower healthy(bench.queue, bench.reactor, quick_client("Healthy"));
	healthy.connect(station.tcp_port);
	CHECK(bench.queue.pump_until([&] { return !healthy.manifests.empty(); }, 5000));
	RawFollower stuck(station.tcp_port);
	CHECK(stuck.establish(3000));
	CHECK(stuck.session.request(big, harness::now()));
	CHECK(stuck.flush());
	const std::uint64_t start = harness::now();
	CHECK(bench.queue.pump_until([&] { return station.requests == 1; }, 5000));
	healthy.client->request(modest);
	CHECK(bench.queue.pump_until([&] { return !healthy.playlists.empty(); }, 3000));
	const std::uint64_t healthy_took = harness::now() - start;
	CHECK(bench.queue.pump_until([&] { return !station.left.empty(); }, 10000));
	const std::uint64_t took = harness::now() - start;
	if (!station.left.empty()) {
		CHECK(station.left[0].reason == CloseReason::stalled);
		CHECK(station.left[0].was_follower);
	}
	CHECK(took >= 600);
	CHECK(healthy.ended.empty());
	harness::note("a follower that stopped reading was dropped after %llu ms (limit set to 700); another follower got its playlist in %llu ms meanwhile", took, healthy_took);
}

TEST(net_main_notices_a_follower_that_closes_with_much_left_unread) {
	LIMIT(120);
	for (const std::size_t reads : {std::size_t{16}, std::size_t{1}}) {
		Bench bench;
		ServerConfig config = harness::server_config();
		config.reads_per_event = reads;
		Station station(bench.queue, bench.reactor, config);
		station.publish();
		CHECK(station.open());
		for (int round = 0; round < 5; ++round) {
			RawFollower raw(station.tcp_port);
			CHECK(raw.establish(3000));
			int buffer = 8 << 20;
			setsockopt(raw.socket, SOL_SOCKET, SO_SNDBUF, reinterpret_cast<const char*>(&buffer), sizeof(buffer));
			Bytes burst;
			for (std::uint64_t i = 0; i < 300000; ++i) encode_frame(Pong{i}, burst);
			CHECK(harness::raw_send(raw.socket, burst));
			shutdown(raw.socket, SD_SEND);
			const std::size_t expected = static_cast<std::size_t>(round) + 1;
			const std::uint64_t start = harness::now();
			CHECK(bench.queue.pump_until([&] { return station.left.size() == expected; }, 10000));
			Bytes rest;
			harness::raw_closed_within(raw.socket, 2000, rest);
			closesocket(raw.socket);
			raw.socket = INVALID_SOCKET;
			if (station.left.size() == expected) {
				CHECK(station.left.back().was_follower);
				CHECK_EQ(station.left.back().why, std::string("the other side closed the connection"));
			}
			if (round == 0) harness::note("%zu reads an event: a follower that sent %zu bytes and closed at once was seen leaving %llu ms later", reads, burst.size(), harness::now() - start);
		}
	}
}

TEST(net_follower_notices_a_leader_that_closes_with_much_left_unread) {
	LIMIT(120);
	for (const std::size_t reads : {std::size_t{16}, std::size_t{1}}) {
		for (int round = 0; round < 3; ++round) {
			Bench bench;
			harness::start_sockets();
			const SOCKET listener = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
			sockaddr_in address = harness::loopback(0);
			CHECK(bind(listener, reinterpret_cast<const sockaddr*>(&address), sizeof(address)) == 0);
			CHECK(listen(listener, 1) == 0);
			int size = sizeof(address);
			getsockname(listener, reinterpret_cast<sockaddr*>(&address), &size);
			ClientConfig config = harness::client_config("Follower under test");
			config.reads_per_event = reads;
			Follower follower(bench.queue, bench.reactor, config);
			follower.connect(ntohs(address.sin_port));
			fd_set waiting;
			FD_ZERO(&waiting);
			FD_SET(listener, &waiting);
			timeval patience = {static_cast<long>(stretched(5)), 0};
			CHECK(select(0, &waiting, nullptr, nullptr, &patience) == 1);
			const SOCKET peer = accept(listener, nullptr, nullptr);
			CHECK(peer != INVALID_SOCKET);
			if (peer == INVALID_SOCKET) {
				closesocket(listener);
				return;
			}
			MainSession leader(windows_platform(), Identity{random_id(windows_platform()), "Raw leader", ""}, MainSession::Admit(), harness::now());
			const std::uint64_t deadline = harness::now() + stretched(5000);
			while (harness::now() < deadline && follower.established == 0) {
				const ByteView out = leader.output();
				if (!out.empty()) {
					const Bytes copy(out.begin(), out.end());
					leader.consumed(copy.size());
					harness::raw_send(peer, copy);
				}
				Bytes data;
				if (harness::raw_read(peer, data, 20) > 0) leader.receive(data, harness::now());
				bench.queue.pump();
			}
			CHECK_EQ(follower.established, 1);
			int buffer = 8 << 20;
			setsockopt(peer, SOL_SOCKET, SO_SNDBUF, reinterpret_cast<const char*>(&buffer), sizeof(buffer));
			Bytes burst;
			for (std::uint64_t i = 0; i < 300000; ++i) encode_frame(Pong{i}, burst);
			CHECK(harness::raw_send(peer, burst));
			shutdown(peer, SD_SEND);
			const std::uint64_t start = harness::now();
			CHECK(bench.queue.pump_until([&] { return !follower.ended.empty(); }, 10000));
			if (!follower.ended.empty()) CHECK_EQ(follower.ended.back().why, std::string("the other side closed the connection"));
			if (round == 0) harness::note("%zu reads an event: a leader that sent %zu bytes and closed at once was seen leaving %llu ms later", reads, burst.size(), harness::now() - start);
			closesocket(peer);
			closesocket(listener);
		}
	}
}

TEST(net_main_closes_connections_that_do_not_speak_the_protocol) {
	LIMIT(60);
	Bench bench;
	Station station(bench.queue, bench.reactor, quick_server());
	station.publish();
	CHECK(station.open());
	Bytes back;
	{
		const SOCKET junk = harness::raw_connect(station.tcp_port);
		CHECK(junk != INVALID_SOCKET);
		Bytes payload(4096);
		windows_platform().random(payload);
		payload[0] = 0xFF;
		payload[1] = 0xFF;
		payload[2] = 0xFF;
		payload[3] = 0x7F;
		harness::raw_send(junk, payload);
		CHECK(harness::raw_closed_within(junk, 3000, back));
		closesocket(junk);
	}
	{
		const SOCKET unknown = harness::raw_connect(station.tcp_port);
		const Bytes payload = {0, 0, 0, 0, 200};
		harness::raw_send(unknown, payload);
		CHECK(harness::raw_closed_within(unknown, 3000, back));
		closesocket(unknown);
	}
	{
		const SOCKET early = harness::raw_connect(station.tcp_port);
		Bytes payload;
		encode_frame(Get{random_id(windows_platform())}, payload);
		harness::raw_send(early, payload);
		CHECK(harness::raw_closed_within(early, 3000, back));
		closesocket(early);
	}
	{
		const SOCKET silent = harness::raw_connect(station.tcp_port);
		Bytes greeting;
		const std::uint64_t took = time_of([&] { CHECK(harness::raw_closed_within(silent, 5000, greeting)); });
		CHECK(took >= 500);
		CHECK(took < stretched(3000));
		CHECK(!greeting.empty());
		closesocket(silent);
		harness::note("a connection that said nothing was closed after %llu ms (limit set to 600)", took);
	}
	{
		const SOCKET half = harness::raw_connect(station.tcp_port);
		Hello hello;
		hello.follower_id = random_id(windows_platform());
		Bytes payload;
		encode_frame(hello, payload);
		payload.resize(payload.size() / 2);
		harness::raw_send(half, payload);
		CHECK(harness::raw_closed_within(half, 5000, back));
		closesocket(half);
	}
	CHECK(bench.queue.pump_until([&] { return station.left.size() == 5; }, 5000));
	CHECK(station.joined.empty());
	for (const PeerLeft& who : station.left) CHECK(!who.was_follower);
	Follower follower(bench.queue, bench.reactor, quick_client("Kitchen"));
	follower.connect(station.tcp_port);
	CHECK(bench.queue.pump_until([&] { return !follower.manifests.empty(); }, 5000));
}

TEST(net_follower_reports_an_address_where_nothing_answers) {
	LIMIT(60);
	Bench bench;
	Follower refused(bench.queue, bench.reactor, harness::client_config("Refused"));
	std::uint64_t start = harness::now();
	refused.connect(harness::closed_tcp_port());
	CHECK(bench.queue.pump_until([&] { return !refused.ended.empty(); }, 8000));
	if (!refused.ended.empty()) {
		CHECK(!refused.ended[0].was_established);
		CHECK(!refused.ended[0].why.empty());
		harness::note("a port nobody listens on: \"%s\" after %llu ms", refused.ended[0].why.c_str(), harness::now() - start);
	}
	ClientConfig impatient = harness::client_config("Impatient");
	impatient.connect_timeout_ms = 400;
	Follower lost(bench.queue, bench.reactor, impatient);
	start = harness::now();
	lost.connect_to("10.255.255.1", 47816);
	CHECK(bench.queue.pump_until([&] { return !lost.ended.empty(); }, 5000));
	const std::uint64_t took = harness::now() - start;
	CHECK(took < stretched(2500));
	if (!lost.ended.empty()) harness::note("an address that never answers: \"%s\" after %llu ms (limit set to 400)", lost.ended[0].why.c_str(), took);
	Follower pending(bench.queue, bench.reactor, harness::client_config("Pending"));
	pending.connect_to("10.255.255.1", 47816);
	bench.queue.pump_for(60);
	const std::uint64_t destroy_took = time_of([&] { pending.destroy(); });
	CHECK(destroy_took < stretched(500));
	Follower again(bench.queue, bench.reactor, harness::client_config("Again"));
	again.connect_to("10.255.255.1", 47816);
	bench.queue.pump_for(60);
	const std::uint64_t stop_took = time_of([&] { CHECK(bench.reactor.stop(stretched(3000))); });
	CHECK(stop_took < stretched(500));
	harness::note("with a connection attempt pending: destroying the follower took %llu ms, stopping the thread took %llu ms", destroy_took, stop_took);
}

TEST(net_only_the_newest_connection_of_a_follower_reports) {
	LIMIT(60);
	Bench bench;
	Station station(bench.queue, bench.reactor, harness::server_config());
	station.add("One", support::sample_entries(10, 1));
	station.publish();
	CHECK(station.open());
	Follower follower(bench.queue, bench.reactor, harness::client_config("Kitchen"));
	for (int i = 0; i < 12; ++i) follower.connect(station.tcp_port);
	CHECK(bench.queue.pump_until([&] { return !follower.manifests.empty(); }, 5000));
	bench.queue.pump_for(300);
	CHECK_EQ(follower.established, 1);
	CHECK_EQ(follower.manifests.size(), std::size_t{1});
	CHECK(follower.ended.empty());
	CHECK(follower.order_is_sane());
	CHECK(bench.queue.pump_until([&] { return station.followers_now() == 1; }, 5000));
	follower.disconnect();
	bench.queue.pump_for(300);
	CHECK(follower.ended.empty());
	CHECK(bench.queue.pump_until([&] { return station.followers_now() == 0; }, 5000));
	for (int i = 0; i < 30; ++i) {
		follower.connect(station.tcp_port);
		bench.queue.pump_for(static_cast<std::uint64_t>(i % 7));
		if (i % 3 == 0) follower.disconnect();
		if (i % 10 == 9) bench.queue.pump_for(150);
	}
	follower.connect(station.tcp_port);
	CHECK(bench.queue.pump_until([&] { return station.followers_now() == 1 && follower.order.back() == 'M'; }, 5000));
	bench.queue.pump_for(300);
	CHECK(follower.order_is_sane());
	CHECK_EQ(station.followers_now(), std::size_t{1});
	Follower unheard(bench.queue, bench.reactor, harness::client_config("Unheard"));
	unheard.connect(station.tcp_port);
	Sleep(500);
	unheard.disconnect();
	bench.queue.pump_for(400);
	CHECK_EQ(unheard.established, 0);
	CHECK(unheard.manifests.empty());
	CHECK(unheard.order == "cd");
	Follower twice(bench.queue, bench.reactor, harness::client_config("Twice"));
	twice.connect(station.tcp_port);
	Sleep(500);
	twice.connect(station.tcp_port);
	CHECK(bench.queue.pump_until([&] { return !twice.manifests.empty(); }, 5000));
	bench.queue.pump_for(400);
	CHECK_EQ(twice.established, 1);
	CHECK_EQ(twice.manifests.size(), std::size_t{1});
	CHECK(twice.order == "ccEM");
}

TEST(net_finder_finds_a_main_on_this_pc_and_says_whether_it_wants_a_key) {
	LIMIT(60);
	Bench bench;
	Station open_main(bench.queue, bench.reactor, harness::server_config());
	Station locked(bench.queue, bench.reactor, harness::server_config("orange"));
	CHECK(open_main.open());
	CHECK(locked.open());
	Finder finder(bench.reactor, windows_platform());
	std::vector<FoundMain> found;
	std::string error;
	int calls = 0;
	const auto done = [&](std::vector<FoundMain> list, std::string text) {
		if (!bench.queue.on_main()) harness::violation();
		++calls;
		found = std::move(list);
		error = std::move(text);
	};
	const auto local = [](const std::vector<FoundMain>& list) {
		return std::find_if(list.begin(), list.end(), [](const FoundMain& entry) { return entry.address.rfind("127.0.0.1:", 0) == 0; });
	};
	std::uint64_t start = harness::now();
	finder.query(open_main.udp_port, done, 400, {"127.0.0.1"});
	CHECK(bench.queue.pump_until([&] { return calls == 1; }, 4000));
	CHECK(harness::now() - start >= 380);
	CHECK(error.empty());
	auto entry = local(found);
	CHECK(entry != found.end());
	if (entry != found.end()) {
		CHECK(entry->id == open_main.config.identity.id);
		CHECK(entry->name == "Main under test");
		CHECK(!entry->key_required);
		CHECK_EQ(ntohs(entry->endpoint.sin_port), open_main.tcp_port);
		CHECK(entry->address == "127.0.0.1:" + std::to_string(open_main.tcp_port));
	}
	for (const FoundMain& each : found) CHECK(each.id == open_main.config.identity.id);
	harness::note("discovery of one main on this PC returned %zu answer(s)", found.size());
	finder.query(locked.udp_port, done, 300, {"127.0.0.1"});
	CHECK(bench.queue.pump_until([&] { return calls == 2; }, 4000));
	entry = local(found);
	CHECK(entry != found.end());
	if (entry != found.end()) {
		CHECK(entry->id == locked.config.identity.id);
		CHECK(entry->key_required);
	}
	finder.query(harness::closed_tcp_port(), done, 300, {"127.0.0.1"});
	CHECK(bench.queue.pump_until([&] { return calls == 3; }, 4000));
	CHECK(found.empty());
	CHECK(error.empty());
	int first = 0;
	int second = 0;
	finder.query(open_main.udp_port, [&](std::vector<FoundMain> list, std::string) { first += static_cast<int>(list.size()) > 0 ? 1 : 100; }, 300, {"127.0.0.1"});
	finder.query(open_main.udp_port, [&](std::vector<FoundMain> list, std::string) { second += static_cast<int>(list.size()) > 0 ? 1 : 100; }, 300, {"127.0.0.1"});
	CHECK(bench.queue.pump_until([&] { return first != 0 && second != 0; }, 4000));
	CHECK_EQ(first, 1);
	CHECK_EQ(second, 1);
	open_main.close();
	finder.query(open_main.udp_port, done, 300, {"127.0.0.1"});
	CHECK(bench.queue.pump_until([&] { return calls == 4; }, 4000));
	CHECK(found.empty());
}

TEST(net_finder_destroyed_while_collecting_never_calls_back) {
	LIMIT(30);
	Bench bench;
	Station station(bench.queue, bench.reactor, harness::server_config());
	CHECK(station.open());
	int never = 0;
	std::uint64_t took = 0;
	{
		auto finder = std::make_unique<Finder>(bench.reactor, windows_platform());
		finder->query(station.udp_port, [&never](std::vector<FoundMain>, std::string) { ++never; }, 300, {"127.0.0.1"});
		bench.queue.pump_for(60);
		took = time_of([&finder] { finder.reset(); });
	}
	bench.queue.pump_for(600);
	CHECK_EQ(never, 0);
	CHECK(took < stretched(500));
}

TEST(net_discovery_ignores_junk_and_answers_at_a_limited_rate) {
	LIMIT(60);
	Bench bench;
	Station station(bench.queue, bench.reactor, harness::server_config());
	CHECK(station.open());
	const SOCKET asker = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
	CHECK(asker != INVALID_SOCKET);
	int big = 1 << 20;
	setsockopt(asker, SOL_SOCKET, SO_RCVBUF, reinterpret_cast<const char*>(&big), sizeof(big));
	const sockaddr_in to = harness::loopback(station.udp_port);
	const auto send_to = [&](const Bytes& datagram) { sendto(asker, reinterpret_cast<const char*>(datagram.data()), static_cast<int>(datagram.size()), 0, reinterpret_cast<const sockaddr*>(&to), sizeof(to)); };
	std::uint64_t last_answer = 0;
	const auto count_answers = [&](std::uint32_t wait_ms, const DiscoveryNonce* nonce) {
		int answers = 0;
		const std::uint64_t deadline = harness::now() + stretched(wait_ms);
		while (harness::now() < deadline) {
			Bytes datagram;
			if (harness::raw_read(asker, datagram, 50) <= 0) continue;
			const auto announce = decode_discovery_announce(datagram);
			if (announce && (!nonce || announce->nonce == *nonce)) {
				++answers;
				last_answer = harness::now();
			}
		}
		return answers;
	};
	Bytes junk(100);
	windows_platform().random(junk);
	send_to(junk);
	send_to(Bytes{});
	send_to(Bytes(1500, 0x55));
	DiscoveryQuery other_version;
	other_version.major = 9;
	send_to(encode_discovery(other_version));
	CHECK_EQ(count_answers(400, nullptr), 0);
	DiscoveryQuery query;
	windows_platform().random(query.nonce);
	send_to(encode_discovery(query));
	CHECK_EQ(count_answers(400, &query.nonce), 1);
	Sleep(1100);
	const std::uint64_t next_second = (harness::now() / 1000 + 1) * 1000;
	while (harness::now() < next_second) Sleep(1);
	const std::uint64_t burst_start = harness::now();
	last_answer = burst_start;
	for (int i = 0; i < 400; ++i) send_to(encode_discovery(query));
	const int answers = count_answers(1500, &query.nonce);
	const std::uint64_t seconds = last_answer / 1000 - burst_start / 1000 + 1;
	const std::uint64_t per_second = 50;
	CHECK(answers >= 1);
	CHECK(static_cast<std::uint64_t>(answers) <= per_second * seconds);
	harness::note("400 discovery questions in one burst got %d answers, all answered within %llu second(s) of the clock (limit is 50 a second)", answers, seconds);
	closesocket(asker);
}

TEST(net_discovery_answers_at_most_fifty_a_second_from_many_askers) {
	LIMIT(60);
	Bench bench;
	Station station(bench.queue, bench.reactor, harness::server_config());
	CHECK(station.open());
	const sockaddr_in to = harness::loopback(station.udp_port);
	std::vector<SOCKET> askers;
	for (int i = 0; i < 30; ++i) {
		const SOCKET one = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
		CHECK(one != INVALID_SOCKET);
		if (one == INVALID_SOCKET) continue;
		sockaddr_in from = harness::loopback(0);
		const std::string address = "127.0.0." + std::to_string(11 + i);
		inet_pton(AF_INET, address.c_str(), &from.sin_addr);
		CHECK(bind(one, reinterpret_cast<const sockaddr*>(&from), sizeof(from)) == 0);
		askers.push_back(one);
	}
	DiscoveryQuery query;
	windows_platform().random(query.nonce);
	const Bytes datagram = encode_discovery(query);
	const std::uint64_t next_second = (harness::now() / 1000 + 1) * 1000;
	while (harness::now() < next_second) Sleep(1);
	const std::uint64_t started = harness::now();
	for (int round = 0; round < 4; ++round) {
		for (const SOCKET one : askers) sendto(one, reinterpret_cast<const char*>(datagram.data()), static_cast<int>(datagram.size()), 0, reinterpret_cast<const sockaddr*>(&to), sizeof(to));
	}
	const bool same_second = harness::now() / 1000 == started / 1000;
	Sleep(500);
	int answers = 0;
	for (const SOCKET one : askers) {
		for (;;) {
			Bytes back;
			if (harness::raw_read(one, back, 20) <= 0) break;
			const auto announce = decode_discovery_announce(back);
			if (announce && announce->nonce == query.nonce) ++answers;
		}
		closesocket(one);
	}
	harness::note("120 discovery questions from 30 addresses in one second got %d answers (the limit is 50 a second)", answers);
	CHECK(answers >= 1);
	if (same_second) CHECK(answers <= 50);
}

TEST(net_discovery_answers_another_asker_while_one_floods) {
	LIMIT(60);
	Bench bench;
	Station station(bench.queue, bench.reactor, harness::server_config());
	CHECK(station.open());
	const SOCKET flooder = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
	const SOCKET asker = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
	CHECK(flooder != INVALID_SOCKET && asker != INVALID_SOCKET);
	sockaddr_in from = harness::loopback(0);
	inet_pton(AF_INET, "127.0.0.2", &from.sin_addr);
	CHECK(bind(flooder, reinterpret_cast<const sockaddr*>(&from), sizeof(from)) == 0);
	const sockaddr_in to = harness::loopback(station.udp_port);
	DiscoveryQuery flood;
	windows_platform().random(flood.nonce);
	DiscoveryQuery query;
	windows_platform().random(query.nonce);
	const Bytes flood_datagram = encode_discovery(flood);
	const Bytes query_datagram = encode_discovery(query);
	const std::uint64_t next_second = (harness::now() / 1000 + 1) * 1000;
	while (harness::now() < next_second) Sleep(1);
	const std::uint64_t started = harness::now();
	for (int i = 0; i < 200; ++i) sendto(flooder, reinterpret_cast<const char*>(flood_datagram.data()), static_cast<int>(flood_datagram.size()), 0, reinterpret_cast<const sockaddr*>(&to), sizeof(to));
	Sleep(100);
	sendto(asker, reinterpret_cast<const char*>(query_datagram.data()), static_cast<int>(query_datagram.size()), 0, reinterpret_cast<const sockaddr*>(&to), sizeof(to));
	const bool same_second = harness::now() / 1000 == started / 1000;
	int answers = 0;
	const std::uint64_t deadline = harness::now() + stretched(500);
	while (harness::now() < deadline) {
		Bytes datagram;
		if (harness::raw_read(asker, datagram, 50) <= 0) continue;
		const auto announce = decode_discovery_announce(datagram);
		if (announce && announce->nonce == query.nonce) ++answers;
	}
	int flood_answers = 0;
	for (;;) {
		Bytes datagram;
		if (harness::raw_read(flooder, datagram, 50) <= 0) break;
		const auto announce = decode_discovery_announce(datagram);
		if (announce && announce->nonce == flood.nonce) ++flood_answers;
	}
	CHECK_EQ(answers, 1);
	CHECK(flood_answers >= 1);
	CHECK(flood_answers <= 8);
	harness::note("200 questions from 127.0.0.2 got %d answers; the question from 127.0.0.1 %s in the same second got %d", flood_answers, same_second ? "sent" : "not sent", answers);
	closesocket(flooder);
	closesocket(asker);
}

TEST(net_objects_can_be_destroyed_inside_their_own_callbacks) {
	LIMIT(60);
	Bench bench;
	Station station(bench.queue, bench.reactor, harness::server_config());
	station.add("One", support::sample_entries(10, 1));
	station.publish();
	CHECK(station.open());
	Follower follower(bench.queue, bench.reactor, harness::client_config("Kitchen"));
	follower.on_established = [&follower] { follower.destroy(); };
	follower.connect(station.tcp_port);
	CHECK(bench.queue.pump_until([&] { return follower.established == 1; }, 5000));
	bench.queue.pump_for(300);
	CHECK(follower.order == "cE");
	Follower stubborn(bench.queue, bench.reactor, harness::client_config("Stubborn"));
	int reconnects = 0;
	stubborn.on_established = [&] {
		if (++reconnects < 5) stubborn.connect(station.tcp_port);
	};
	stubborn.connect(station.tcp_port);
	CHECK(bench.queue.pump_until([&] { return reconnects == 5 && !stubborn.manifests.empty(); }, 5000));
	CHECK(stubborn.order_is_sane());
	bench.queue.pump_for(200);
	Follower second(bench.queue, bench.reactor, harness::client_config("Second"));
	station.on_joined = [&station] { station.close(); };
	second.connect(station.tcp_port);
	CHECK(bench.queue.pump_until([&] { return !second.ended.empty() && !stubborn.ended.empty(); }, 5000));
	CHECK(!station.server);
}

TEST(net_thread_may_stop_before_the_objects_that_use_it) {
	LIMIT(60);
	harness::warm_up();
	Bench bench;
	const DWORD handles_before = harness::handle_count();
	ServerConfig same_ports = harness::server_config();
	{
		Station station(bench.queue, bench.reactor, harness::server_config());
		const Id id = station.add("One", support::sample_entries(100000, 1));
		station.publish();
		CHECK(station.open());
		same_ports.tcp_port = station.tcp_port;
		same_ports.udp_port = station.udp_port;
		Follower follower(bench.queue, bench.reactor, harness::client_config("Kitchen"));
		follower.connect(station.tcp_port);
		CHECK(bench.queue.pump_until([&] { return !follower.manifests.empty(); }, 5000));
		Finder finder(bench.reactor, windows_platform());
		int never = 0;
		finder.query(station.udp_port, [&never](std::vector<FoundMain>, std::string) { ++never; }, 5000, {"127.0.0.1"});
		follower.client->request(id);
		bench.queue.pump_for(10);
		const std::uint64_t took = time_of([&] { CHECK(bench.reactor.stop(stretched(3000))); });
		CHECK(took < stretched(500));
		follower.client->request(id);
		follower.connect(station.tcp_port);
		follower.disconnect();
		station.publish();
		finder.query(station.udp_port, [&never](std::vector<FoundMain>, std::string) { ++never; }, 100, {"127.0.0.1"});
		const std::size_t playlists_before = follower.playlists.size();
		bench.queue.pump_for(300);
		CHECK_EQ(never, 0);
		CHECK_EQ(follower.playlists.size(), playlists_before);
		CHECK(follower.ended.empty());
		harness::note("stopping the thread under a live connection, a transfer and a search took %llu ms", took);
	}
	std::string error;
	CHECK(bench.reactor.start(error));
	{
		Station later(bench.queue, bench.reactor, same_ports);
		CHECK(later.open());
		bench.queue.pump_for(700);
		CHECK(later.joined.empty());
		CHECK(later.left.empty());
	}
	CHECK(bench.reactor.stop(stretched(3000)));
	const DWORD handles_after = harness::handle_count();
	CHECK(handles_after <= handles_before + 6);
	harness::note("handles %lu before and %lu after", handles_before, handles_after);
}

TEST(net_sixteen_idle_followers_cost_almost_no_processor_time) {
	LIMIT(60);
	Bench bench;
	Station station(bench.queue, bench.reactor, harness::server_config());
	station.add("One", support::sample_entries(1000, 1));
	station.publish();
	CHECK(station.open());
	std::vector<std::unique_ptr<Follower>> followers;
	for (int i = 0; i < 16; ++i) {
		followers.push_back(std::make_unique<Follower>(bench.queue, bench.reactor, harness::client_config("Follower " + std::to_string(i))));
		followers.back()->connect(station.tcp_port);
	}
	CHECK(bench.queue.pump_until([&] { return std::all_of(followers.begin(), followers.end(), [](const auto& follower) { return !follower->manifests.empty(); }); }, 10000));
	bench.queue.pump_for(200);
	const std::uint64_t before = processor_time_us();
	Sleep(4000);
	const std::uint64_t used = processor_time_us() - before;
	CHECK(used < stretched(100000));
	bench.queue.pump();
	CHECK(station.left.empty());
	harness::note("a main with 16 idle followers, all in this process, used %llu microseconds of processor time in 4 seconds", used);
}

TEST(net_everything_stops_quickly_whatever_it_is_doing) {
	LIMIT(180);
	std::uint64_t slowest = 0;
	const auto record = [&slowest](const char* what, std::uint64_t took) {
		slowest = (std::max)(slowest, took);
		harness::note("%s: %llu ms", what, took);
	};
	{
		auto bench = std::make_unique<Bench>();
		auto station = std::make_unique<Station>(bench->queue, bench->reactor, harness::server_config());
		CHECK(station->open());
		record("stop while only listening", time_of([&] {
			station.reset();
			CHECK(bench->reactor.stop(stretched(3000)));
		}));
	}
	{
		auto bench = std::make_unique<Bench>();
		auto station = std::make_unique<Station>(bench->queue, bench->reactor, harness::server_config());
		station->add("One", support::sample_entries(1000, 1));
		station->publish();
		CHECK(station->open());
		std::vector<std::unique_ptr<Follower>> followers;
		for (int i = 0; i < 16; ++i) {
			followers.push_back(std::make_unique<Follower>(bench->queue, bench->reactor, harness::client_config("Follower " + std::to_string(i))));
			followers.back()->connect(station->tcp_port);
		}
		CHECK(bench->queue.pump_until([&] { return station->joined.size() == 16; }, 10000));
		record("stop with 16 followers connected", time_of([&] {
			followers.clear();
			station.reset();
			CHECK(bench->reactor.stop(stretched(3000)));
		}));
	}
	{
		auto bench = std::make_unique<Bench>();
		auto station = std::make_unique<Station>(bench->queue, bench->reactor, harness::server_config());
		const Id big = station->add("Big", support::sample_entries(400000, 5));
		station->publish();
		CHECK(station->open());
		auto follower = std::make_unique<Follower>(bench->queue, bench->reactor, harness::client_config("Kitchen"));
		follower->connect(station->tcp_port);
		CHECK(bench->queue.pump_until([&] { return !follower->manifests.empty(); }, 5000));
		follower->client->request(big);
		CHECK(bench->queue.pump_until([&] { return station->requests == 1; }, 5000));
		bench->queue.pump_for(30);
		record("stop in the middle of a 400,000 entry transfer, follower first", time_of([&] {
			follower.reset();
			station.reset();
			CHECK(bench->reactor.stop(stretched(3000)));
		}));
	}
	{
		auto bench = std::make_unique<Bench>();
		auto station = std::make_unique<Station>(bench->queue, bench->reactor, harness::server_config());
		const Id big = station->add("Big", support::sample_entries(400000, 5));
		station->publish();
		CHECK(station->open());
		RawFollower stuck(station->tcp_port);
		CHECK(stuck.establish(3000));
		CHECK(stuck.session.request(big, harness::now()));
		CHECK(stuck.flush());
		CHECK(bench->queue.pump_until([&] { return station->requests == 1; }, 5000));
		bench->queue.pump_for(300);
		record("stop while a follower that stopped reading holds a transfer", time_of([&] {
			station.reset();
			CHECK(bench->reactor.stop(stretched(3000)));
		}));
	}
	{
		auto bench = std::make_unique<Bench>();
		auto follower = std::make_unique<Follower>(bench->queue, bench->reactor, harness::client_config("Kitchen"));
		follower->connect_to("10.255.255.1", 47816);
		auto finder = std::make_unique<Finder>(bench->reactor, windows_platform());
		finder->query(47999, [](std::vector<FoundMain>, std::string) {}, 5000);
		bench->queue.pump_for(100);
		record("stop while connecting to an address that never answers and searching", time_of([&] {
			finder.reset();
			follower.reset();
			CHECK(bench->reactor.stop(stretched(3000)));
		}));
	}
	CHECK(slowest < stretched(1500));
}

TEST(net_repeated_connections_leak_no_handles) {
	LIMIT(180);
	Bench bench;
	Station station(bench.queue, bench.reactor, harness::server_config());
	const Id id = station.add("One", support::sample_entries(300, 1));
	station.publish();
	CHECK(station.open());
	DWORD handles_before = 0;
	int completed = 0;
	for (int cycle = 0; cycle < 210; ++cycle) {
		if (cycle == 10) handles_before = harness::handle_count();
		Follower follower(bench.queue, bench.reactor, harness::client_config("Cycle"));
		follower.connect(station.tcp_port);
		if (!bench.queue.pump_until([&] { return !follower.manifests.empty(); }, 5000)) continue;
		follower.client->request(id);
		if (bench.queue.pump_until([&] { return !follower.playlists.empty(); }, 5000)) ++completed;
		if (cycle % 25 == 24) {
			station.close();
			CHECK(station.open());
		}
		if (cycle % 10 == 0) {
			Finder finder(bench.reactor, windows_platform());
			bool answered = false;
			finder.query(station.udp_port, [&answered](std::vector<FoundMain>, std::string) { answered = true; }, 20, {"127.0.0.1"});
			bench.queue.pump_until([&answered] { return answered; }, 2000);
		}
	}
	CHECK_EQ(completed, 210);
	CHECK(bench.queue.pump_until([&] { return station.followers_now() == 0; }, 5000));
	bench.queue.pump_for(200);
	const DWORD handles_after = harness::handle_count();
	CHECK(handles_after <= handles_before + 8);
	harness::note("210 connect, fetch and leave cycles: handles %lu after the tenth and %lu after the last", handles_before, handles_after);
}

TEST(net_main_takes_at_most_four_connections_from_one_address) {
	LIMIT(60);
	Bench bench;
	ServerConfig config = quick_server();
	config.connections_per_address = 4;
	Station station(bench.queue, bench.reactor, config);
	CHECK(station.open());
	std::vector<std::unique_ptr<Follower>> followers;
	for (int i = 0; i < 6; ++i) {
		followers.push_back(std::make_unique<Follower>(bench.queue, bench.reactor, quick_client("Follower " + std::to_string(i))));
		followers.back()->connect(station.tcp_port);
	}
	const auto tally = [&followers](int& established, int& ended) {
		established = 0;
		ended = 0;
		for (const auto& follower : followers) {
			established += follower->established;
			ended += follower->ended.empty() ? 0 : 1;
		}
	};
	int established = 0;
	int ended = 0;
	CHECK(bench.queue.pump_until([&] {
		tally(established, ended);
		return established == 4 && ended == 2;
	}, 10000));
	bench.queue.pump_for(300);
	tally(established, ended);
	CHECK_EQ(established, 4);
	CHECK_EQ(ended, 2);
	CHECK_EQ(station.joined.size(), std::size_t{4});
}

TEST(net_main_turns_an_address_away_for_a_while_after_a_wrong_key) {
	LIMIT(60);
	Bench bench;
	ServerConfig config = quick_server("orange");
	config.pause_after_wrong_key = true;
	Station station(bench.queue, bench.reactor, config);
	CHECK(station.open());
	Follower wrong(bench.queue, bench.reactor, quick_client("Wrong", "apple"));
	wrong.connect(station.tcp_port);
	CHECK(bench.queue.pump_until([&] { return !wrong.ended.empty(); }, 5000));
	if (!wrong.ended.empty()) CHECK(wrong.ended[0].reason == CloseReason::refused_key);
	Follower right(bench.queue, bench.reactor, quick_client("Right", "orange"));
	right.connect(station.tcp_port);
	CHECK(bench.queue.pump_until([&] { return !right.ended.empty() || right.established > 0; }, 5000));
	CHECK_EQ(right.established, 0);
	bench.queue.pump_for(1300);
	Follower later(bench.queue, bench.reactor, quick_client("Later", "orange"));
	later.connect(station.tcp_port);
	CHECK(bench.queue.pump_until([&] { return later.established == 1; }, 5000));
	CHECK_EQ(later.established, 1);
	Follower again(bench.queue, bench.reactor, quick_client("Again", "apple"));
	again.connect(station.tcp_port);
	CHECK(bench.queue.pump_until([&] { return !again.ended.empty(); }, 5000));
	if (!again.ended.empty()) CHECK(again.ended[0].reason == CloseReason::refused_key);
}

TEST(net_main_doubles_the_wrong_key_pause_of_one_address_and_forgets_it_after_a_good_connection) {
	LIMIT(60);
	Bench bench;
	ServerConfig config = quick_server("orange");
	config.pause_after_wrong_key = true;
	Station station(bench.queue, bench.reactor, config);
	CHECK(station.open());
	const std::uint16_t port = station.tcp_port;
	const char* const here = "127.0.0.2";
	const char* const elsewhere = "127.0.0.3";
	const auto wait_until = [&bench](std::uint64_t moment) {
		const std::uint64_t time = harness::now();
		if (moment > time) bench.queue.pump_for(moment - time);
	};
	CHECK_EQ(knock(port, "apple", here), std::string("refused key"));
	std::uint64_t paused_at = harness::now();
	CHECK_EQ(knock(port, "orange", here), std::string("turned away"));
	CHECK_EQ(knock(port, "orange", elsewhere), std::string("welcomed"));
	CHECK_EQ(knock(port, "orange", here), std::string("turned away"));
	wait_until(paused_at + 1300);
	CHECK_EQ(knock(port, "apple", here), std::string("refused key"));
	paused_at = harness::now();
	wait_until(paused_at + 1400);
	CHECK_EQ(knock(port, "orange", here), std::string("turned away"));
	wait_until(paused_at + 2400);
	CHECK_EQ(knock(port, "orange", here), std::string("welcomed"));
	CHECK_EQ(knock(port, "apple", here), std::string("refused key"));
	paused_at = harness::now();
	CHECK_EQ(knock(port, "orange", here), std::string("turned away"));
	wait_until(paused_at + 1300);
	CHECK_EQ(knock(port, "orange", here), std::string("welcomed"));
	CHECK_EQ(knock(port, "apple", elsewhere), std::string("refused key"));
	CHECK_EQ(knock(port, "orange", here), std::string("welcomed"));
	CHECK_EQ(knock(port, "orange", elsewhere), std::string("turned away"));
}

TEST(net_main_caps_the_wrong_key_pause_and_keeps_a_bounded_table_of_paused_addresses) {
	LIMIT(60);
	Bench bench;
	ServerConfig config = quick_server("orange");
	config.pause_after_wrong_key = true;
	config.first_key_pause_ms = stretched(300);
	config.longest_key_pause_ms = stretched(1200);
	config.most_paused_addresses = 3;
	Station station(bench.queue, bench.reactor, config);
	CHECK(station.open());
	const std::uint16_t port = station.tcp_port;
	const auto wait_until = [&bench](std::uint64_t moment) {
		const std::uint64_t time = harness::now();
		if (moment > time) bench.queue.pump_for(moment - time);
	};
	const char* const capped = "127.0.0.11";
	CHECK_EQ(knock(port, "apple", capped), std::string("refused key"));
	std::uint64_t paused_at = harness::now();
	wait_until(paused_at + stretched(400));
	CHECK_EQ(knock(port, "apple", capped), std::string("refused key"));
	paused_at = harness::now();
	wait_until(paused_at + stretched(450));
	CHECK_EQ(knock(port, "orange", capped), std::string("turned away"));
	wait_until(paused_at + stretched(700));
	CHECK_EQ(knock(port, "apple", capped), std::string("refused key"));
	paused_at = harness::now();
	wait_until(paused_at + stretched(1000));
	CHECK_EQ(knock(port, "orange", capped), std::string("turned away"));
	wait_until(paused_at + stretched(1300));
	CHECK_EQ(knock(port, "apple", capped), std::string("refused key"));
	paused_at = harness::now();
	wait_until(paused_at + stretched(1000));
	CHECK_EQ(knock(port, "orange", capped), std::string("turned away"));
	wait_until(paused_at + stretched(1400));
	CHECK_EQ(knock(port, "orange", capped), std::string("welcomed"));
	const char* const first = "127.0.0.21";
	const char* const second = "127.0.0.22";
	const char* const third = "127.0.0.23";
	const char* const fourth = "127.0.0.24";
	CHECK_EQ(knock(port, "apple", first), std::string("refused key"));
	CHECK_EQ(knock(port, "apple", second), std::string("refused key"));
	CHECK_EQ(knock(port, "apple", third), std::string("refused key"));
	paused_at = harness::now();
	CHECK_EQ(knock(port, "apple", fourth), std::string("refused key"));
	CHECK_EQ(knock(port, "orange", fourth), std::string("welcomed"));
	CHECK_EQ(knock(port, "orange", first), std::string("turned away"));
	CHECK_EQ(knock(port, "orange", third), std::string("turned away"));
	CHECK(harness::now() < paused_at + stretched(250));
	wait_until(paused_at + stretched(400));
	CHECK_EQ(knock(port, "apple", fourth), std::string("refused key"));
	CHECK_EQ(knock(port, "orange", fourth), std::string("turned away"));
	CHECK_EQ(knock(port, "orange", second), std::string("welcomed"));
}

TEST(net_main_with_the_shipped_limits_takes_four_from_one_address_and_pauses_it_after_a_wrong_key) {
	LIMIT(60);
	Bench bench;
	const ServerConfig shipped;
	ServerConfig config = quick_server("orange");
	config.connections_per_address = shipped.connections_per_address;
	config.pause_after_wrong_key = shipped.pause_after_wrong_key;
	CHECK_EQ(config.connections_per_address, std::size_t{4});
	CHECK(config.pause_after_wrong_key);
	const std::size_t per_address = config.connections_per_address;
	Station station(bench.queue, bench.reactor, config);
	station.add("One", support::sample_entries(10, 1));
	station.publish();
	CHECK(station.open());
	const std::uint16_t port = station.tcp_port;
	std::vector<std::unique_ptr<Follower>> followers;
	for (std::size_t i = 0; i < per_address + 2; ++i) {
		followers.push_back(std::make_unique<Follower>(bench.queue, bench.reactor, quick_client("Follower " + std::to_string(i), "orange")));
		followers.back()->connect(port);
	}
	const auto up = [&followers] {
		return static_cast<std::size_t>(std::count_if(followers.begin(), followers.end(), [](const auto& follower) { return follower && follower->established == 1 && follower->ended.empty(); }));
	};
	const auto refused = [&followers] {
		return static_cast<std::size_t>(std::count_if(followers.begin(), followers.end(), [](const auto& follower) { return follower && follower->established == 0 && !follower->ended.empty(); }));
	};
	CHECK(bench.queue.pump_until([&] { return up() == per_address && refused() == 2; }, 10000));
	bench.queue.pump_for(300);
	CHECK_EQ(up(), per_address);
	CHECK_EQ(refused(), std::size_t{2});
	CHECK_EQ(station.followers_now(), per_address);
	CHECK_EQ(knock(port, "apple", nullptr), std::string("turned away"));
	const auto leaving = std::find_if(followers.begin(), followers.end(), [](const auto& follower) { return follower->established == 1 && follower->ended.empty(); });
	CHECK(leaving != followers.end());
	if (leaving != followers.end()) leaving->reset();
	CHECK(bench.queue.pump_until([&] { return station.followers_now() == per_address - 1; }, 5000));
	CHECK_EQ(knock(port, "apple", nullptr), std::string("refused key"));
	const std::uint64_t paused_at = harness::now();
	CHECK_EQ(knock(port, "orange", nullptr), std::string("turned away"));
	station.add("Two", support::sample_entries(20, 2));
	station.publish();
	CHECK(bench.queue.pump_until([&] { return std::all_of(followers.begin(), followers.end(), [](const auto& follower) { return !follower || !follower->ended.empty() || follower->manifests.size() >= 2; }); }, 5000));
	CHECK_EQ(up(), per_address - 1);
	CHECK_EQ(station.followers_now(), per_address - 1);
	const std::uint64_t moment = paused_at + 1300;
	const std::uint64_t time = harness::now();
	if (moment > time) bench.queue.pump_for(moment - time);
	Follower later(bench.queue, bench.reactor, quick_client("Later", "orange"));
	later.connect(port);
	CHECK(bench.queue.pump_until([&] { return later.established == 1 || !later.ended.empty(); }, 5000));
	CHECK_EQ(later.established, 1);
	CHECK(bench.queue.pump_until([&] { return station.followers_now() == per_address; }, 5000));
	CHECK_EQ(knock(port, "orange", nullptr), std::string("turned away"));
	bench.queue.pump_for(300);
	CHECK_EQ(up(), per_address - 1);
	CHECK(later.ended.empty());
	CHECK_EQ(station.followers_now(), per_address);
}

TEST(net_a_destroyed_main_drops_the_events_still_on_their_way_to_the_main_thread) {
	LIMIT(30);
	Bench bench;
	Station station(bench.queue, bench.reactor, harness::server_config());
	const Id id = station.add("One", support::sample_entries(10, 1));
	station.publish();
	CHECK(station.open());
	bench.queue.pump();
	RawFollower raw(station.tcp_port);
	CHECK(raw.establish(3000));
	CHECK(raw.session.request(id, harness::now()));
	CHECK(raw.flush());
	Sleep(200);
	station.close();
	CHECK(bench.queue.pump() >= 1);
	bench.queue.pump_for(200);
	CHECK(station.joined.empty());
	CHECK_EQ(station.requests, 0);
}

TEST(net_resolver_looks_up_names_and_reports_unknown_ones) {
	LIMIT(60);
	Bench bench;
	if (!names_supported()) {
		harness::note("this Windows cannot look names up in the background");
		return;
	}
	Resolver resolver(bench.reactor);
	std::optional<sockaddr_in> found;
	std::string error;
	int calls = 0;
	const auto done = [&](std::optional<sockaddr_in> address, std::string text) {
		if (!bench.queue.on_main()) harness::violation();
		++calls;
		found = address;
		error = std::move(text);
	};
	resolver.lookup("localhost", 4711, done);
	CHECK(bench.queue.pump_until([&] { return calls > 0; }, 15000));
	CHECK_EQ(calls, 1);
	CHECK(found.has_value());
	if (found) CHECK_EQ(describe_address(*found), std::string("127.0.0.1:4711"));
	CHECK(error.empty());
	calls = 0;
	const std::uint64_t took = time_of([&] {
		resolver.lookup("unison-no-such-pc.invalid", 4711, done);
		CHECK(bench.queue.pump_until([&] { return calls > 0; }, 15000));
	});
	CHECK_EQ(calls, 1);
	CHECK(!found.has_value());
	CHECK(!error.empty());
	harness::note("an unknown name was reported after %llu ms: %s", took, error.c_str());
	std::size_t handles = 99;
	CHECK(bench.reactor.run_and_wait([&] { handles = bench.reactor.watched_handles(); }, stretched(3000)));
	CHECK_EQ(handles, std::size_t{0});
}

TEST(net_resolver_drops_a_lookup_when_destroyed_or_replaced) {
	LIMIT(60);
	Bench bench;
	if (!names_supported()) return;
	int stale = 0;
	int fresh = 0;
	std::optional<sockaddr_in> found;
	{
		Resolver resolver(bench.reactor);
		resolver.lookup("unison-replaced-lookup.invalid", 1, [&](std::optional<sockaddr_in>, std::string) { ++stale; });
		resolver.lookup("localhost", 2, [&](std::optional<sockaddr_in> address, std::string) {
			++fresh;
			found = address;
		});
		CHECK(bench.queue.pump_until([&] { return fresh > 0; }, 15000));
	}
	CHECK_EQ(fresh, 1);
	if (found) CHECK_EQ(ntohs(found->sin_port), 2);
	int late = 0;
	const std::uint64_t took = time_of([&] {
		Resolver resolver(bench.reactor);
		resolver.lookup("unison-destroyed-lookup.invalid", 1, [&](std::optional<sockaddr_in>, std::string) { ++late; });
	});
	CHECK(took < stretched(3000));
	bench.queue.pump_for(500);
	CHECK_EQ(stale, 0);
	CHECK_EQ(late, 0);
	std::size_t handles = 99;
	CHECK(bench.reactor.run_and_wait([&] { handles = bench.reactor.watched_handles(); }, stretched(3000)));
	CHECK_EQ(handles, std::size_t{0});
	harness::note("a lookup dropped by destroying its resolver took %llu ms to let go", took);
}

TEST(net_a_follower_that_comes_back_replaces_its_silent_session) {
	LIMIT(60);
	Bench bench;
	ServerConfig config = harness::server_config();
	config.most_followers = 1;
	config.timings.ping_after_ms = 600;
	config.timings.silence_ms = 60000;
	Station station(bench.queue, bench.reactor, config);
	CHECK(station.open());
	const Id same = random_id(windows_platform());
	RawFollower first(station.tcp_port, {}, nullptr, same);
	CHECK(first.establish(3000));
	CHECK(bench.queue.pump_until([&] { return station.followers_now() == 1; }, 3000));
	Sleep(1000);
	RawFollower second(station.tcp_port, {}, nullptr, same);
	CHECK(second.establish(3000));
	Bytes rest;
	CHECK(harness::raw_closed_within(first.socket, 3000, rest));
	CHECK(bench.queue.pump_until([&] { return station.followers_now() == 1; }, 3000));
	RawFollower other(station.tcp_port);
	CHECK(!other.establish(2000));
	bool full = false;
	for (const auto& event : other.events) {
		if (const auto* closed = std::get_if<SessionClosed>(&event)) full = closed->reason == CloseReason::refused_full;
	}
	CHECK(full);
}

TEST(net_silent_connections_make_room_for_a_follower) {
	LIMIT(60);
	Bench bench;
	ServerConfig config = harness::server_config();
	config.most_followers = 1;
	config.timings.handshake_ms = 30000;
	Station station(bench.queue, bench.reactor, config);
	CHECK(station.open());
	std::vector<SOCKET> silent;
	for (int i = 0; i < 9; ++i) {
		const SOCKET one = harness::raw_connect(station.tcp_port);
		CHECK(one != INVALID_SOCKET);
		silent.push_back(one);
	}
	Sleep(1500);
	RawFollower follower(station.tcp_port);
	CHECK(follower.establish(3000));
	CHECK(bench.queue.pump_until([&] { return station.followers_now() == 1; }, 3000));
	std::size_t closed = 0;
	for (const SOCKET one : silent) {
		Bytes rest;
		if (harness::raw_closed_within(one, 200, rest)) ++closed;
		closesocket(one);
	}
	CHECK_EQ(closed, std::size_t{1});
}

TEST(net_two_running_followers_with_one_identity_leave_the_first_alone) {
	LIMIT(60);
	Bench bench;
	ServerConfig config = harness::server_config();
	config.timings.probe_ms = stretched(300);
	Station station(bench.queue, bench.reactor, config);
	CHECK(station.open());
	const ClientConfig shared = harness::client_config("One identity");
	Follower first(bench.queue, bench.reactor, shared);
	Follower second(bench.queue, bench.reactor, shared);
	first.connect(station.tcp_port);
	CHECK(bench.queue.pump_until([&] { return first.established == 1; }, 5000));
	for (std::size_t attempt = 1; attempt <= 4; ++attempt) {
		second.connect(station.tcp_port);
		CHECK(bench.queue.pump_until([&] { return second.ended.size() == attempt; }, 5000));
		bench.queue.pump_for(stretched(400));
	}
	CHECK_EQ(second.established, 0);
	for (const ClientEnded& ended : second.ended) CHECK(ended.reason == CloseReason::refused_same_identity && ended.was_reached && !ended.was_established);
	CHECK_EQ(first.established, 1);
	CHECK(first.ended.empty());
	CHECK_EQ(station.followers_now(), std::size_t{1});
	first.disconnect();
	CHECK(bench.queue.pump_until([&] { return station.followers_now() == 0; }, 5000));
	second.connect(station.tcp_port);
	CHECK(bench.queue.pump_until([&] { return second.established == 1; }, 5000));
}

TEST(net_a_follower_whose_old_connection_died_gets_its_place_back_in_a_full_leader) {
	LIMIT(60);
	Bench bench;
	ServerConfig config = harness::server_config();
	config.most_followers = 1;
	config.timings.probe_ms = stretched(300);
	Station station(bench.queue, bench.reactor, config);
	CHECK(station.open());
	const ClientConfig same = harness::client_config("The only follower");
	RawFollower dead(station.tcp_port, {}, nullptr, same.identity.id);
	CHECK(dead.establish(3000));
	CHECK(bench.queue.pump_until([&] { return station.followers_now() == 1; }, 3000));
	Follower back(bench.queue, bench.reactor, same);
	back.connect(station.tcp_port);
	CHECK(bench.queue.pump_until([&] { return !back.ended.empty(); }, 5000));
	if (!back.ended.empty()) CHECK(back.ended.front().reason == CloseReason::refused_same_identity);
	bench.queue.pump_for(stretched(400));
	back.connect(station.tcp_port);
	CHECK(bench.queue.pump_until([&] { return back.established == 1; }, 5000));
	CHECK(bench.queue.pump_until([&] { return station.followers_now() == 1; }, 3000));
	Follower other(bench.queue, bench.reactor, harness::client_config("Another"));
	other.connect(station.tcp_port);
	CHECK(bench.queue.pump_until([&] { return !other.ended.empty(); }, 5000));
	if (!other.ended.empty()) CHECK(other.ended.front().reason == CloseReason::refused_full);
}

TEST(net_playlists_asked_for_together_are_all_sent_without_waiting) {
	LIMIT(60);
	Bench bench;
	Station station(bench.queue, bench.reactor, harness::server_config());
	std::vector<Id> ids;
	for (std::uint32_t i = 0; i < 4; ++i) ids.push_back(station.add("Playlist " + std::to_string(i), support::sample_entries(50, i + 1)));
	station.publish();
	CHECK(station.open());
	RawFollower follower(station.tcp_port);
	CHECK(follower.establish(3000));
	Bytes requests;
	for (const Id& id : ids) CHECK(encode_frame(Get{id}, requests));
	CHECK(harness::raw_send(follower.socket, requests));
	FrameReader reader;
	std::set<Id> arrived;
	const std::uint64_t deadline = harness::now() + stretched(3000);
	while (arrived.size() < ids.size() && harness::now() < deadline) {
		bench.queue.pump();
		Bytes data;
		if (harness::raw_read(follower.socket, data, 20) > 0) reader.feed(data);
		std::uint8_t type = 0;
		Bytes payload;
		while (reader.next(type, payload) == FrameReader::Status::frame) {
			const auto message = decode_message(type, payload);
			const PlaylistPart* part = message ? std::get_if<PlaylistPart>(&*message) : nullptr;
			if (part && part->last) arrived.insert(part->id);
		}
	}
	CHECK_EQ(arrived.size(), ids.size());
}

TEST(net_typed_addresses_are_read_as_meant) {
	struct Case {
		const char* text;
		const char* wanted;
	};
	const Case cases[] = {
		{"192.168.1.10", "address 192.168.1.10:47816"},
		{"192.168.1.10:5000", "address 192.168.1.10:5000"},
		{"192.168.1.10:65535", "address 192.168.1.10:65535"},
		{"192.168.1.10:65536", "refused"},
		{"192.168.1.10:0", "refused"},
		{"192.168.1.10:", "refused"},
		{"192.168.1.10:x", "refused"},
		{"192.168.1.10:1:2", "refused"},
		{"192.168.1.10/24", "refused"},
		{"http://192.168.1.10", "refused"},
		{"192.168.1.300", "refused"},
		{"192.168.1", "refused"},
		{"192.168.1.10.", "refused"},
		{"10", "refused"},
		{"10:5000", "refused"},
		{"studio-pc", "name studio-pc:47816"},
		{"studio-pc:5000", "name studio-pc:5000"},
		{"studio-pc.lan.", "name studio-pc.lan.:47816"},
		{"3com", "name 3com:47816"},
		{"studio pc", "refused"},
		{"-pc", "refused"},
		{"pc-", "refused"},
		{".pc", "refused"},
		{":5000", "refused"},
		{"fe80::1", "refused"},
		{"[fe80::1]:5000", "refused"},
		{"", "refused"},
	};
	for (const Case& item : cases) {
		std::string read = "refused";
		if (const auto target = read_target(item.text, 47816)) read = target->address ? "address " + describe_address(*target->address) : "name " + target->host + ":" + std::to_string(target->port);
		CHECK_EQ(read, std::string(item.wanted));
	}
	CHECK(!read_target(std::string(254, 'a'), 47816).has_value());
}
