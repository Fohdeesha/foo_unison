#pragma once

#include "net/reactor.h"

#include <cstdint>
#include <functional>
#include <utility>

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
	status = 10,
};

bool start();
void stop();
bool running();
net::Reactor& reactor();

void set_timer(Timer id, std::uint64_t delay_ms, std::function<void()> on_main);
void cancel_timer(Timer id);
void later(const net::Alive& alive, std::function<void()> on_main);
void in_background(std::function<void()> work);
double precise_ms();

class Stepper {
public:
	Stepper(Timer timer, std::function<bool()> step) : m_timer(timer), m_step(std::move(step)) {}
	~Stepper();
	Stepper(const Stepper&) = delete;
	Stepper& operator=(const Stepper&) = delete;

	void wake();

private:
	void wake_in(std::uint64_t delay_ms);
	void run();

	const Timer m_timer;
	const std::function<bool()> m_step;
	net::Alive m_alive = net::make_alive();
	bool m_awake = false;
	bool m_running = false;
	int m_failures = 0;
};

}
