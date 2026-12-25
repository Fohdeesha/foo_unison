#include "harness.h"
#include "test.h"

#include <stdexcept>
#include <thread>

using namespace unison;
using namespace unison::net;
using harness::Bench;
using harness::MainQueue;
using harness::stretched;

namespace {

struct Quiet : Source {
	void on_network(SOCKET, const WSANETWORKEVENTS&) override {}
	std::optional<std::uint64_t> deadline() const override { return std::nullopt; }
	void on_deadline(std::uint64_t) override {}
};

struct Alarm : Source {
	std::uint64_t due = 0;
	std::uint64_t rang_at = 0;
	DWORD rang_on = 0;
	int rings = 0;

	void on_network(SOCKET, const WSANETWORKEVENTS&) override {}
	std::optional<std::uint64_t> deadline() const override { return rings == 0 ? std::optional<std::uint64_t>(due) : std::nullopt; }
	void on_deadline(std::uint64_t now) override {
		if (rings != 0 || now < due) return;
		++rings;
		rang_at = now;
		rang_on = GetCurrentThreadId();
	}
};

}

TEST(reactor_runs_commands_in_order_on_its_own_thread) {
	LIMIT(30);
	Bench bench;
	CHECK(bench.started);
	auto seen = std::make_shared<std::vector<int>>();
	auto thread = std::make_shared<DWORD>(0);
	for (int i = 0; i < 2000; ++i) {
		bench.reactor.run([seen, thread, i] {
			seen->push_back(i);
			*thread = GetCurrentThreadId();
		});
	}
	CHECK(bench.reactor.run_and_wait([] {}, stretched(5000)));
	CHECK_EQ(seen->size(), std::size_t{2000});
	bool ordered = true;
	for (std::size_t i = 0; i < seen->size(); ++i) ordered = ordered && (*seen)[i] == static_cast<int>(i);
	CHECK(ordered);
	CHECK(*thread != 0);
	CHECK(*thread != GetCurrentThreadId());
	CHECK(bench.reactor.on_thread() == false);
	bool inside = false;
	CHECK(bench.reactor.run_and_wait([&] { inside = bench.reactor.on_thread(); }, stretched(5000)));
	CHECK(inside);
	CHECK(bench.reactor.stop(stretched(3000)));
	CHECK(!bench.reactor.running());
}

TEST(reactor_drops_a_command_given_while_it_is_stopped) {
	LIMIT(30);
	MainQueue queue;
	Reactor reactor(queue.poster());
	std::string error;
	CHECK(reactor.start(error));
	CHECK(reactor.stop(stretched(3000)));
	const auto held = std::make_shared<int>(0);
	reactor.run([held] { ++*held; });
	CHECK(held.use_count() == 1);
	CHECK(reactor.start(error));
	bool reached = false;
	CHECK(reactor.run_and_wait([&reached] { reached = true; }, stretched(3000)));
	CHECK(reached);
	CHECK_EQ(*held, 0);
	CHECK(reactor.stop(stretched(3000)));
	CHECK(held.use_count() == 1);
}

TEST(reactor_starts_and_stops_many_times) {
	LIMIT(120);
	MainQueue queue;
	Reactor reactor(queue.poster());
	std::uint64_t slowest = 0;
	int fired = 0;
	int ran = 0;
	const DWORD handles_before = harness::handle_count();
	for (int cycle = 0; cycle < 300; ++cycle) {
		std::string error;
		CHECK(reactor.start(error));
		CHECK(reactor.running());
		for (int i = 0; i < 20; ++i) reactor.run([&reactor, &ran] { reactor.to_main([&ran] { ++ran; }); });
		reactor.set_timer(1, 1000, [&fired] { ++fired; });
		reactor.set_timer(2, static_cast<std::uint64_t>(cycle % 3), [&fired] { ++fired; });
		if (cycle % 4 == 0) queue.pump_for(3);
		const std::uint64_t before = harness::now();
		CHECK(reactor.stop(stretched(3000)));
		slowest = (std::max)(slowest, harness::now() - before);
		CHECK(!reactor.running());
	}
	const int fired_before = fired;
	const int ran_before = ran;
	queue.pump_for(60);
	CHECK_EQ(fired, fired_before);
	CHECK_EQ(ran, ran_before);
	CHECK(slowest < stretched(500));
	const DWORD handles_after = harness::handle_count();
	CHECK(handles_after <= handles_before + 4);
	harness::note("300 starts and stops, slowest stop %llu ms, handles %lu before and %lu after", slowest, handles_before, handles_after);
}

TEST(reactor_timers_fire_once_on_the_main_thread_and_not_early) {
	LIMIT(30);
	Bench bench;
	struct Fired {
		std::uint64_t at = 0;
		bool on_main = false;
	};
	std::map<int, std::vector<Fired>> fired;
	const std::uint64_t delays[] = {0, 15, 40, 120, 300};
	const std::uint64_t start = harness::now();
	for (int i = 0; i < 5; ++i) {
		bench.reactor.set_timer(static_cast<std::uint64_t>(100 + i), delays[i], [&fired, &bench, start, i] { fired[i].push_back({harness::now() - start, bench.queue.on_main()}); });
	}
	bench.queue.pump_for(800);
	std::uint64_t latest = 0;
	for (int i = 0; i < 5; ++i) {
		CHECK_EQ(fired[i].size(), std::size_t{1});
		if (fired[i].size() != 1) continue;
		CHECK(fired[i][0].on_main);
		CHECK(fired[i][0].at >= delays[i]);
		CHECK(fired[i][0].at <= delays[i] + stretched(250));
		latest = (std::max)(latest, fired[i][0].at - delays[i]);
	}
	harness::note("the latest of five timers fired %llu ms after its time", latest);
}

TEST(reactor_timer_can_be_replaced_cancelled_and_set_again_from_its_own_callback) {
	LIMIT(30);
	Bench bench;
	const std::uint64_t start = harness::now();
	std::vector<std::pair<std::string, std::uint64_t>> log;
	bench.reactor.set_timer(1, 30, [&] { log.push_back({"first", harness::now() - start}); });
	bench.reactor.set_timer(1, 150, [&] { log.push_back({"second", harness::now() - start}); });
	bench.reactor.set_timer(2, 30, [&] { log.push_back({"cancelled", harness::now() - start}); });
	bench.reactor.cancel_timer(2);
	bench.reactor.cancel_timer(77);
	int rounds = 0;
	std::function<void()> again = [&] {
		++rounds;
		if (rounds < 5) bench.reactor.set_timer(3, 10, again);
	};
	bench.reactor.set_timer(3, 10, again);
	bench.reactor.set_timer(4, 20, [&] { bench.reactor.cancel_timer(5); });
	bench.reactor.set_timer(5, 80, [&] { log.push_back({"cancelled by another timer", harness::now() - start}); });
	bench.queue.pump_for(500);
	CHECK_EQ(log.size(), std::size_t{1});
	if (log.size() == 1) {
		CHECK(log[0].first == "second");
		CHECK(log[0].second >= 150);
	}
	CHECK_EQ(rounds, 5);
}

TEST(reactor_timer_cancelled_after_it_was_handed_over_does_not_run) {
	LIMIT(30);
	for (int round = 0; round < 50; ++round) {
		Bench bench;
		int ran = 0;
		bench.reactor.set_timer(1, 0, [&ran] { ++ran; });
		bench.reactor.set_timer(2, 0, [&ran] { ++ran; });
		if (round % 2 == 0) CHECK(bench.queue.wait_for_waiting(2, 3000));
		else Sleep(static_cast<DWORD>(round % 10));
		bench.reactor.cancel_timer(1);
		bench.reactor.set_timer(2, 100000, [&ran] { ran += 100; });
		bench.queue.pump_for(30);
		CHECK_EQ(ran, 0);
	}
}

TEST(reactor_hands_nothing_to_the_main_thread_after_stop) {
	LIMIT(60);
	for (int round = 0; round < 200; ++round) {
		MainQueue queue;
		Reactor reactor(queue.poster());
		std::string error;
		CHECK(reactor.start(error));
		int ran = 0;
		for (std::uint64_t i = 0; i < 10; ++i) reactor.set_timer(i, 0, [&ran] { ++ran; });
		for (int i = 0; i < 10; ++i) reactor.run([&reactor, &ran] { reactor.to_main([&ran] { ++ran; }); });
		if (round % 2 == 1) Sleep(static_cast<DWORD>(round % 5));
		CHECK(reactor.stop(stretched(3000)));
		queue.pump_for(4);
		CHECK_EQ(ran, 0);
	}
}

TEST(reactor_takes_commands_from_many_threads_without_losing_one) {
	LIMIT(60);
	Bench bench;
	auto on_worker = std::make_shared<long long>(0);
	std::atomic<int> wrong_thread{0};
	long long on_main = 0;
	const DWORD main_thread = GetCurrentThreadId();
	std::vector<std::thread> threads;
	for (int t = 0; t < 8; ++t) {
		threads.emplace_back([&bench, &wrong_thread, &on_main, on_worker, main_thread] {
			for (int i = 0; i < 5000; ++i) {
				bench.reactor.run([&bench, &wrong_thread, &on_main, on_worker, main_thread] {
					++*on_worker;
					bench.reactor.to_main([&wrong_thread, &on_main, main_thread] {
						if (GetCurrentThreadId() != main_thread) ++wrong_thread;
						++on_main;
					});
				});
			}
		});
	}
	for (std::thread& thread : threads) thread.join();
	CHECK(bench.reactor.run_and_wait([] {}, stretched(10000)));
	CHECK(bench.queue.pump_until([&on_main] { return on_main == 40000; }, 10000));
	CHECK_EQ(*on_worker, 40000ll);
	CHECK_EQ(on_main, 40000ll);
	CHECK_EQ(wrong_thread.load(), 0);
	CHECK(bench.reactor.stop(stretched(3000)));
}

TEST(reactor_stops_cleanly_while_other_threads_keep_posting) {
	LIMIT(120);
	MainQueue queue;
	Reactor reactor(queue.poster());
	std::atomic<bool> finish{false};
	std::atomic<long long> posted{0};
	std::atomic<long long> ran{0};
	std::vector<std::thread> threads;
	for (int t = 0; t < 4; ++t) {
		threads.emplace_back([&reactor, &finish, &posted, &ran] {
			while (!finish) {
				reactor.run([&ran] { ++ran; });
				++posted;
				SwitchToThread();
			}
		});
	}
	std::uint64_t slowest = 0;
	for (int cycle = 0; cycle < 150; ++cycle) {
		std::string error;
		CHECK(reactor.start(error));
		Sleep(static_cast<DWORD>(cycle % 4));
		const std::uint64_t before = harness::now();
		CHECK(reactor.stop(stretched(3000)));
		slowest = (std::max)(slowest, harness::now() - before);
		queue.pump();
	}
	finish = true;
	for (std::thread& thread : threads) thread.join();
	CHECK(ran.load() <= posted.load());
	CHECK(ran.load() > 0);
	CHECK(slowest < stretched(500));
	harness::note("150 stops under fire: %lld commands posted from 4 threads, %lld ran, slowest stop %llu ms", posted.load(), ran.load(), slowest);
}

TEST(reactor_reports_a_worker_that_does_not_stop_in_time) {
	LIMIT(30);
	Bench bench;
	bench.reactor.run([] { Sleep(1200); });
	Sleep(50);
	CHECK(!bench.reactor.run_and_wait([] {}, 100));
	const std::uint64_t before = harness::now();
	CHECK(!bench.reactor.stop(200));
	const std::uint64_t took = harness::now() - before;
	CHECK(took >= 180);
	CHECK(took < stretched(700));
	CHECK(bench.reactor.running());
	std::string error;
	CHECK(!bench.reactor.start(error));
	CHECK(!error.empty());
	CHECK(bench.reactor.stop(stretched(5000)));
	CHECK(!bench.reactor.running());
	CHECK(bench.reactor.start(error));
	bool ran = false;
	CHECK(bench.reactor.run_and_wait([&ran] { ran = true; }, stretched(3000)));
	CHECK(ran);
}

TEST(reactor_survives_a_command_that_throws) {
	LIMIT(30);
	Bench bench;
	bench.reactor.run([] { throw std::runtime_error("thrown inside a command"); });
	bool ran = false;
	CHECK(bench.reactor.run_and_wait([&ran] { ran = true; }, stretched(3000)));
	CHECK(ran);
	const std::uint64_t before = harness::now();
	CHECK(bench.reactor.run_and_wait([] { throw 7; }, stretched(3000)));
	CHECK(harness::now() - before < stretched(1000));
	ran = false;
	CHECK(bench.reactor.run_and_wait([&ran] { ran = true; }, stretched(3000)));
	CHECK(ran);
}

TEST(reactor_refuses_more_sockets_than_one_thread_can_watch) {
	LIMIT(30);
	Bench bench;
	Quiet quiet;
	std::vector<SOCKET> sockets;
	int attached = 0;
	std::string refusal;
	std::size_t watched = 0;
	CHECK(bench.reactor.run_and_wait([&] {
		std::string error;
		if (!bench.reactor.ensure_sockets(error)) return;
		for (int i = 0; i < 70; ++i) {
			const SOCKET made = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
			sockets.push_back(made);
			if (bench.reactor.attach(made, FD_READ, &quiet, error)) ++attached;
			else refusal = error;
		}
		watched = bench.reactor.attached();
	}, stretched(5000)));
	CHECK_EQ(attached, 63);
	CHECK_EQ(watched, std::size_t{63});
	CHECK(refusal == "too many sockets are open");
	CHECK(bench.reactor.run_and_wait([&] {
		for (SOCKET made : sockets) {
			bench.reactor.detach(made);
			closesocket(made);
		}
		watched = bench.reactor.attached();
	}, stretched(5000)));
	CHECK_EQ(watched, std::size_t{0});
}

TEST(reactor_wakes_for_a_deadline_of_something_it_watches) {
	LIMIT(30);
	Bench bench;
	Alarm alarm;
	SOCKET made = INVALID_SOCKET;
	bool attached = false;
	const std::uint64_t start = harness::now();
	alarm.due = start + 120;
	CHECK(bench.reactor.run_and_wait([&] {
		std::string error;
		if (!bench.reactor.ensure_sockets(error)) return;
		made = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
		attached = bench.reactor.attach(made, FD_READ, &alarm, error);
	}, stretched(5000)));
	CHECK(attached);
	Sleep(500);
	int rings = 0;
	std::uint64_t rang_at = 0;
	DWORD rang_on = 0;
	CHECK(bench.reactor.run_and_wait([&] {
		rings = alarm.rings;
		rang_at = alarm.rang_at;
		rang_on = alarm.rang_on;
		bench.reactor.detach(made);
		closesocket(made);
	}, stretched(5000)));
	CHECK_EQ(rings, 1);
	CHECK(rang_at >= start + 120);
	CHECK(rang_at <= start + 120 + stretched(250));
	CHECK(rang_on != GetCurrentThreadId());
}

TEST(reactor_is_idle_when_nothing_is_due) {
	LIMIT(30);
	Bench bench;
	CHECK(bench.reactor.run_and_wait([] {}, stretched(3000)));
	FILETIME created;
	FILETIME exited;
	FILETIME kernel_before;
	FILETIME user_before;
	FILETIME kernel_after;
	FILETIME user_after;
	GetProcessTimes(GetCurrentProcess(), &created, &exited, &kernel_before, &user_before);
	bench.reactor.set_timer(9, 600000, [] {});
	Sleep(2000);
	GetProcessTimes(GetCurrentProcess(), &created, &exited, &kernel_after, &user_after);
	const auto ticks = [](const FILETIME& time) { return (static_cast<std::uint64_t>(time.dwHighDateTime) << 32) | time.dwLowDateTime; };
	const std::uint64_t used = (ticks(kernel_after) - ticks(kernel_before)) + (ticks(user_after) - ticks(user_before));
	CHECK(used < stretched(500000));
	harness::note("two idle seconds with a far timer cost %llu microseconds of processor time", used / 10);
}

TEST(reactor_sockets_are_not_inherited_by_child_processes) {
	LIMIT(30);
	harness::start_sockets();
	for (const int type : {SOCK_STREAM, SOCK_DGRAM}) {
		const SOCKET made = make_socket(type, type == SOCK_STREAM ? IPPROTO_TCP : IPPROTO_UDP);
		CHECK(made != INVALID_SOCKET);
		if (made == INVALID_SOCKET) continue;
		DWORD flags = 0;
		CHECK(GetHandleInformation(reinterpret_cast<HANDLE>(made), &flags) != FALSE);
		CHECK((flags & HANDLE_FLAG_INHERIT) == 0);
		closesocket(made);
	}
}
