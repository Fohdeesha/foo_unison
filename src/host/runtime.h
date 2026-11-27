#pragma once

#include "net/reactor.h"

#include <cstdint>
#include <functional>

namespace unison::runtime {

enum class Timer : std::uint64_t {
	autosave = 1,
	main_scan = 2,
	main_retry = 3,
	follower_edit = 4,
	follower_retry = 5,
	follower_connect = 6,
	follower_step = 7,
	main_step = 8,
	main_rescan = 9,
};

bool start();
void stop();
bool running();
net::Reactor& reactor();

void set_timer(Timer id, std::uint64_t delay_ms, std::function<void()> on_main);
void cancel_timer(Timer id);
void later(const net::Alive& alive, std::function<void()> on_main);
double precise_ms();

}
