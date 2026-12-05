#pragma once

#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>

#include <atomic>
#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <vector>

namespace unison::net {

using Task = std::function<void()>;
using Poster = std::function<void(Task)>;

class Lock {
public:
	Lock() = default;
	Lock(const Lock&) = delete;
	Lock& operator=(const Lock&) = delete;
	void enter() { AcquireSRWLockExclusive(&m_lock); }
	void leave() { ReleaseSRWLockExclusive(&m_lock); }

private:
	SRWLOCK m_lock = SRWLOCK_INIT;
};

class Hold {
public:
	explicit Hold(Lock& lock) : m_lock(lock) { m_lock.enter(); }
	~Hold() { m_lock.leave(); }
	Hold(const Hold&) = delete;
	Hold& operator=(const Hold&) = delete;

private:
	Lock& m_lock;
};

using Alive = std::shared_ptr<std::atomic<bool>>;

inline Alive make_alive() {
	return std::make_shared<std::atomic<bool>>(true);
}

std::uint64_t now_ms();
std::string describe_error(int code);
std::string describe_address(const sockaddr_in& address);
bool parse_address(const std::string& text, std::uint16_t default_port, sockaddr_in& address);
bool split_host(const std::string& text, std::uint16_t default_port, std::string& host, std::uint16_t& port);
SOCKET make_socket(int type, int protocol);
void keep_private(SOCKET socket);

class Source {
public:
	virtual void on_network(SOCKET socket, const WSANETWORKEVENTS& events) = 0;
	virtual std::optional<std::uint64_t> deadline() const = 0;
	virtual void on_deadline(std::uint64_t now) = 0;

protected:
	~Source() = default;
};

class Reactor {
public:
	explicit Reactor(Poster post_to_main);
	~Reactor();
	Reactor(const Reactor&) = delete;
	Reactor& operator=(const Reactor&) = delete;

	bool start(std::string& error);
	bool stop(std::uint32_t wait_ms = 3000);
	bool running() const { return m_thread != nullptr; }
	bool on_thread() const { return GetCurrentThreadId() == m_thread_id.load(); }

	void run(Task task);
	bool run_and_wait(Task task, std::uint32_t wait_ms);
	void to_main(Task task);

	void set_timer(std::uint64_t key, std::uint64_t delay_ms, Task on_main);
	void cancel_timer(std::uint64_t key);

	bool ensure_sockets(std::string& error);
	bool attach(SOCKET socket, long events, Source* source, std::string& error);
	void detach(SOCKET socket);
	std::size_t attached() const { return m_watched.size(); }
	bool watch_handle(HANDLE handle, Task signaled, std::string& error);
	void unwatch_handle(HANDLE handle);
	std::size_t watched_handles() const { return m_handles.size(); }

private:
	struct Watched {
		SOCKET socket = INVALID_SOCKET;
		WSAEVENT event = nullptr;
		Source* source = nullptr;
	};

	struct Timer {
		std::uint64_t due = 0;
		std::uint64_t generation = 0;
	};

	static unsigned __stdcall thread_entry(void* self);
	void loop();
	void run_commands();
	void accept_commands(bool accept);
	void fire_timers(std::uint64_t now);
	void fire_deadlines(std::uint64_t now);
	DWORD wait_time(std::uint64_t now) const;
	void timer_fired(std::uint64_t key, std::uint64_t generation);

	const Poster m_post;
	const HANDLE m_wake;
	Alive m_alive = make_alive();
	HANDLE m_thread = nullptr;
	std::atomic<DWORD> m_thread_id{0};
	std::atomic<bool> m_quit{false};
	std::atomic<bool> m_winsock{false};

	Lock m_lock;
	std::vector<Task> m_commands;
	bool m_accepting = false;

	std::vector<Watched> m_watched;
	std::vector<std::pair<HANDLE, Task>> m_handles;
	std::map<std::uint64_t, Timer> m_due;

	std::map<std::uint64_t, std::pair<std::uint64_t, Task>> m_timers;
	std::uint64_t m_generation = 0;
};

}
