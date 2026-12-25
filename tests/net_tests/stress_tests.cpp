#include "harness.h"
#include "host/platform_win.h"
#include "support.h"
#include "test.h"

#include <algorithm>
#include <cstdlib>
#include <thread>

using namespace unison;
using namespace unison::net;
using harness::Bench;
using harness::Follower;
using harness::Got;
using harness::Station;
using harness::stretched;

namespace {

SessionTimings brisk_timings() {
	SessionTimings timings;
	timings.handshake_ms = stretched(1500);
	timings.ping_after_ms = stretched(200);
	timings.silence_ms = stretched(2500);
	timings.stall_ms = stretched(2000);
	return timings;
}

struct Tally {
	int connects = 0;
	int asked = 0;
	int fetched = 0;
	int damaged = 0;
	int unknown = 0;
	int misrouted = 0;
	int disorder = 0;
	int restarts = 0;
	int restart_failures = 0;
	int abusers = 0;
	int publishes = 0;
	std::uint64_t slowest_close = 0;
};

void chaos(std::uint64_t seed, std::uint64_t run_ms, Tally& tally) {
	support::Random random(seed);
	Bench bench;
	CHECK(bench.started);
	ServerConfig server = harness::server_config();
	server.timings = brisk_timings();
	Station station(bench.queue, bench.reactor, server);
	std::vector<Id> ids;
	for (std::uint32_t i = 0; i < 12; ++i) ids.push_back(station.add("Playlist " + std::to_string(i), support::sample_entries(random.below(i < 10 ? 2000 : 60000), seed * 100 + i)));
	station.publish();
	CHECK(station.open());
	const std::uint16_t port = station.tcp_port;
	std::vector<std::unique_ptr<Follower>> slots(20);
	std::vector<std::set<Id>> asked(slots.size());
	const auto verify = [&station, &tally, &asked](std::size_t which, const Got& got) {
		++tally.fetched;
		if (content_hash(windows_platform(), got.entries) != got.hash) {
			++tally.damaged;
		} else if (station.ever_published.count(got.hash) == 0) {
			++tally.unknown;
		} else {
			const auto published = station.published_as.find(got.id);
			if (asked[which].count(got.id) == 0 || published == station.published_as.end() || published->second.count(got.hash) == 0) ++tally.misrouted;
		}
	};
	const auto retire = [&tally](std::unique_ptr<Follower>& slot) {
		if (!slot) return;
		if (!slot->order_is_sane()) ++tally.disorder;
		const std::uint64_t before = harness::now();
		slot.reset();
		tally.slowest_close = (std::max)(tally.slowest_close, harness::now() - before);
	};
	const std::uint64_t end = harness::now() + run_ms;
	while (harness::now() < end) {
		const std::size_t chosen = random.below(20);
		std::unique_ptr<Follower>& slot = slots[chosen];
		switch (random.below(15)) {
		case 0:
		case 1:
		case 2:
			if (!slot) {
				ClientConfig config = harness::client_config("Follower", random.below(10) == 0 ? "wrong key" : "");
				config.timings = brisk_timings();
				slot = std::make_unique<Follower>(bench.queue, bench.reactor, config);
				asked[chosen].clear();
				slot->on_playlist = [&verify, chosen](const Got& got) { verify(chosen, got); };
				slot->keep = false;
				slot->connect(port);
				++tally.connects;
			}
			break;
		case 3:
		case 4:
		case 5:
		case 6:
			if (slot && !slot->manifests.empty() && !slot->manifests.back().entries.empty()) {
				const auto& entries = slot->manifests.back().entries;
				const int burst = 1 + static_cast<int>(random.below(4));
				for (int i = 0; i < burst; ++i) {
					const Id wanted = entries[random.below(static_cast<std::uint32_t>(entries.size()))].id;
					asked[chosen].insert(wanted);
					slot->client->request(wanted);
				}
				tally.asked += burst;
			}
			break;
		case 7:
			if (slot) slot->disconnect();
			break;
		case 8:
			retire(slot);
			break;
		case 9:
			if (slot) {
				slot->connect(port);
				++tally.connects;
			}
			break;
		case 10:
			station.change(ids[random.below(static_cast<std::uint32_t>(ids.size()))], support::sample_entries(random.below(3000), random.next()));
			station.publish();
			++tally.publishes;
			break;
		case 11:
			if (random.below(3) == 0) {
				if (ids.size() > 4 && random.below(2) == 0) {
					const std::uint32_t index = random.below(static_cast<std::uint32_t>(ids.size()));
					station.playlists.erase(ids[index]);
					ids.erase(ids.begin() + index);
				} else if (ids.size() < 30) {
					ids.push_back(station.add("Added " + std::to_string(random.below(100000)), support::sample_entries(random.below(1500), random.next())));
				}
				station.publish();
				++tally.publishes;
			}
			break;
		case 12:
			if (random.below(8) == 0) {
				const std::uint64_t before = harness::now();
				station.close();
				tally.slowest_close = (std::max)(tally.slowest_close, harness::now() - before);
				if (random.below(2) == 0) bench.queue.pump_for(random.below(30));
				++tally.restarts;
				if (!station.open()) {
					++tally.restart_failures;
					harness::note("the main could not open again: %s", station.error.c_str());
					bench.queue.pump_for(200);
					station.open();
				}
			}
			break;
		case 13: {
			const SOCKET abuser = harness::raw_connect(port);
			if (abuser != INVALID_SOCKET) {
				++tally.abusers;
				if (random.below(3) != 0) {
					const Bytes junk = random.bytes(1 + random.below(3000));
					harness::raw_send(abuser, junk);
				}
				if (random.below(2) == 0) harness::raw_abort(abuser);
				else closesocket(abuser);
			}
			break;
		}
		default:
			Sleep(random.below(12));
			break;
		}
		if (random.below(3) == 0) bench.queue.pump();
	}
	for (auto& slot : slots) retire(slot);
	if (!station.server) CHECK(station.open());
	bench.queue.pump_for(100);
	Follower last(bench.queue, bench.reactor, harness::client_config("Last"));
	last.connect(port);
	CHECK(bench.queue.pump_until([&] { return !last.manifests.empty(); }, 8000));
	if (!last.manifests.empty()) {
		CHECK(last.manifests.back() == *station.current);
		for (const ManifestEntry& entry : station.current->entries) last.client->request(entry.id);
		CHECK(bench.queue.pump_until([&] { return last.playlists.size() == station.current->entries.size(); }, 60000));
		for (const Got& got : last.playlists) {
			const auto found = station.playlists.find(got.id);
			CHECK(found != station.playlists.end());
			if (found != station.playlists.end()) CHECK(got.entries == found->second.entries);
		}
	}
	CHECK(last.ended.empty());
	CHECK(last.order_is_sane());
	const std::uint64_t before = harness::now();
	last.destroy();
	station.close();
	CHECK(bench.reactor.stop(stretched(3000)));
	const std::uint64_t stop_took = harness::now() - before;
	CHECK(stop_took < stretched(1500));
	tally.slowest_close = (std::max)(tally.slowest_close, stop_took);
}

}

TEST(net_survives_random_followers_restarts_and_abuse) {
	LIMIT(300);
	std::vector<std::uint64_t> seeds = {1, 2, 3};
	char* given = nullptr;
	std::size_t length = 0;
	if (_dupenv_s(&given, &length, "UNISON_NET_SEED") == 0 && given) {
		seeds = {std::strtoull(given, nullptr, 10)};
		std::free(given);
	} else {
		seeds.push_back(GetTickCount64() ^ (static_cast<std::uint64_t>(GetCurrentProcessId()) << 20));
	}
	harness::warm_up();
	const DWORD handles_before = harness::handle_count();
	for (std::uint64_t seed : seeds) {
		Tally tally;
		chaos(seed, 8000, tally);
		CHECK_EQ(tally.damaged, 0);
		CHECK_EQ(tally.unknown, 0);
		CHECK_EQ(tally.misrouted, 0);
		CHECK_EQ(tally.disorder, 0);
		CHECK_EQ(tally.restart_failures, 0);
		CHECK(tally.fetched > 0);
		CHECK(tally.slowest_close < stretched(1500));
		harness::note("seed %llu: %d connections, %d playlists asked for, %d arrived intact, %d list changes, %d main restarts, %d abusive connections, slowest close %llu ms", seed, tally.connects, tally.asked, tally.fetched, tally.publishes, tally.restarts, tally.abusers, tally.slowest_close);
	}
	const DWORD handles_after = harness::handle_count();
	CHECK(handles_after <= handles_before + 12);
	harness::note("handles %lu before and %lu after", handles_before, handles_after);
}

TEST(net_two_mains_and_their_followers_share_one_thread) {
	LIMIT(120);
	Bench bench;
	Station first(bench.queue, bench.reactor, harness::server_config());
	Station second(bench.queue, bench.reactor, harness::server_config("orange"));
	const Id first_id = first.add("First", support::sample_entries(30000, 11));
	const Id second_id = second.add("Second", support::sample_entries(30000, 12));
	first.publish();
	second.publish();
	CHECK(first.open());
	CHECK(second.open());
	std::vector<std::unique_ptr<Follower>> followers;
	for (int i = 0; i < 12; ++i) {
		const bool to_first = i % 2 == 0;
		followers.push_back(std::make_unique<Follower>(bench.queue, bench.reactor, harness::client_config("Follower " + std::to_string(i), to_first ? "" : "orange")));
		followers.back()->connect(to_first ? first.tcp_port : second.tcp_port, to_first ? first.config.identity.id : second.config.identity.id);
	}
	CHECK(bench.queue.pump_until([&] { return std::all_of(followers.begin(), followers.end(), [](const auto& follower) { return !follower->manifests.empty(); }); }, 10000));
	for (std::size_t i = 0; i < followers.size(); ++i) {
		for (int round = 0; round < 3; ++round) followers[i]->client->request(i % 2 == 0 ? first_id : second_id);
	}
	CHECK(bench.queue.pump_until([&] { return std::all_of(followers.begin(), followers.end(), [](const auto& follower) { return follower->received >= 2; }); }, 60000));
	for (std::size_t i = 0; i < followers.size(); ++i) {
		if (followers[i]->playlists.empty()) continue;
		const Station& station = i % 2 == 0 ? first : second;
		const Id& id = i % 2 == 0 ? first_id : second_id;
		CHECK(followers[i]->playlists[0].entries == station.playlists.at(id).entries);
		CHECK(followers[i]->ended.empty());
	}
}

TEST(net_main_thread_calls_race_the_network_thread_without_harm) {
	LIMIT(120);
	Bench bench;
	Station station(bench.queue, bench.reactor, harness::server_config());
	std::vector<Id> ids;
	for (std::uint32_t i = 0; i < 6; ++i) ids.push_back(station.add("Playlist " + std::to_string(i), support::sample_entries(4000, i + 1)));
	station.publish();
	CHECK(station.open());
	std::vector<std::unique_ptr<Follower>> followers;
	for (int i = 0; i < 8; ++i) {
		followers.push_back(std::make_unique<Follower>(bench.queue, bench.reactor, harness::client_config("Follower " + std::to_string(i))));
		followers.back()->connect(station.tcp_port);
	}
	CHECK(bench.queue.pump_until([&] { return std::all_of(followers.begin(), followers.end(), [](const auto& follower) { return !follower->manifests.empty(); }); }, 10000));
	support::Random random(99);
	int damaged = 0;
	for (auto& follower : followers) {
		follower->keep = false;
		follower->on_playlist = [&damaged](const Got& got) {
			if (content_hash(windows_platform(), got.entries) != got.hash) ++damaged;
		};
	}
	const std::uint64_t end = harness::now() + 6000;
	long long calls = 0;
	while (harness::now() < end) {
		for (int burst = 0; burst < 200; ++burst) {
			Follower& follower = *followers[random.below(8)];
			follower.client->request(ids[random.below(6)]);
			if (random.below(40) == 0) {
				station.change(ids[random.below(6)], support::sample_entries(random.below(4000), random.next()));
				station.publish();
			}
			++calls;
		}
		bench.queue.pump();
	}
	CHECK(bench.queue.pump_until([&] { return station.followers_now() == 8; }, 3000));
	bench.queue.pump_for(500);
	CHECK_EQ(damaged, 0);
	std::size_t arrived = 0;
	for (auto& follower : followers) {
		CHECK(follower->ended.empty());
		CHECK(follower->order_is_sane());
		arrived += follower->received;
	}
	CHECK(arrived > 0);
	harness::note("%lld requests fired from the main thread without waiting, %zu playlists arrived intact, nobody was dropped", calls, arrived);
}
