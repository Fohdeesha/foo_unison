#include "host/pch.h"

#include "host/log.h"
#include "host/runtime.h"

namespace unison::runtime {

namespace {

constexpr std::uint32_t kStopWaitMs = 3000;
constexpr double kSliceMs = 8;
constexpr std::uint64_t kBreathMs = 1;
constexpr int kFailuresBeforeWaiting = 10;
constexpr std::uint64_t kWaitAfterFailuresMs = 30000;

void report(const char* what) noexcept {
	try {
		log::line(std::string("a step failed and was skipped: ") + what);
	} catch (...) {
	}
}

class Call : public main_thread_callback {
public:
	explicit Call(net::Task task) : m_task(std::move(task)) {}

	void callback_run() noexcept override {
		try {
			if (m_task) m_task();
		} catch (const std::exception& error) {
			report(error.what());
		} catch (...) {
			report("unknown error");
		}
		m_task = nullptr;
	}

private:
	net::Task m_task;
};

std::unique_ptr<net::Reactor> g_reactor;
bool g_running = false;

net::Poster make_poster() {
	const main_thread_callback_manager::ptr manager = main_thread_callback_manager::get();
	return [manager](net::Task task) { manager->add_callback(fb2k::service_new<Call>(std::move(task))); };
}

}

bool start() {
	if (g_running) return true;
	if (!g_reactor) g_reactor = std::make_unique<net::Reactor>(make_poster());
	std::string error;
	if (!g_reactor->start(error)) {
		log::line("the background thread could not be started: " + error);
		return false;
	}
	g_running = true;
	return true;
}

void stop() {
	if (!g_reactor) return;
	g_running = false;
	const std::uint64_t before = GetTickCount64();
	const bool stopped = g_reactor->stop(kStopWaitMs);
	(void)g_reactor.release();
	HMODULE self = nullptr;
	GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_PIN | GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS, reinterpret_cast<LPCWSTR>(&stop), &self);
	if (stopped) log::detail("the background thread stopped in " + std::to_string(GetTickCount64() - before) + " ms");
	else log::line("the background thread did not stop within 3 seconds and was left behind");
}

bool running() {
	return g_running;
}

net::Reactor& reactor() {
	if (!g_reactor) g_reactor = std::make_unique<net::Reactor>(make_poster());
	return *g_reactor;
}

void set_timer(Timer id, std::uint64_t delay_ms, std::function<void()> on_main) {
	if (!g_running) return;
	g_reactor->set_timer(static_cast<std::uint64_t>(id), delay_ms, std::move(on_main));
}

void cancel_timer(Timer id) {
	if (!g_reactor) return;
	g_reactor->cancel_timer(static_cast<std::uint64_t>(id));
}

double precise_ms() {
	LARGE_INTEGER frequency;
	LARGE_INTEGER counter;
	QueryPerformanceFrequency(&frequency);
	QueryPerformanceCounter(&counter);
	return static_cast<double>(counter.QuadPart) * 1000.0 / static_cast<double>(frequency.QuadPart);
}

void later(const net::Alive& alive, std::function<void()> on_main) {
	if (!g_running) return;
	g_reactor->to_main([alive, task = std::move(on_main)] {
		if (alive->load()) task();
	});
}

void in_background(std::function<void()> work) {
	fb2k::splitTask([work = std::move(work)]() mutable {
		work();
		work = nullptr;
	});
}

Stepper::~Stepper() {
	m_alive->store(false);
	cancel_timer(m_timer);
}

void Stepper::wake() {
	if (m_awake) return;
	m_awake = true;
	later(m_alive, [this] { run(); });
}

void Stepper::wake_in(std::uint64_t delay_ms) {
	m_awake = true;
	set_timer(m_timer, delay_ms, [this] { run(); });
}

void Stepper::run() {
	if (m_running) {
		wake_in(kBreathMs);
		return;
	}
	const net::Alive alive = m_alive;
	m_awake = false;
	m_running = true;
	const double started = precise_ms();
	try {
		bool more = true;
		while (more && precise_ms() - started < kSliceMs) {
			more = m_step();
			if (!alive->load()) return;
			m_failures = 0;
		}
		m_running = false;
		if (more) wake_in(kBreathMs);
	} catch (...) {
		if (!alive->load()) throw;
		m_running = false;
		wake_in(++m_failures < kFailuresBeforeWaiting ? kBreathMs : kWaitAfterFailuresMs);
		throw;
	}
}

}
