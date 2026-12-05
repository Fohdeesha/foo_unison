#include "net/reactor.h"

#include <process.h>

#include <algorithm>
#include <string_view>

namespace unison::net {

namespace {

constexpr std::size_t kMostWatched = WSA_MAXIMUM_WAIT_EVENTS - 1;
constexpr DWORD kNoInherit = 0x80;

}

std::uint64_t now_ms() {
	return GetTickCount64();
}

std::string describe_error(int code) {
	const char* meaning = nullptr;
	switch (code) {
	case WSAEADDRINUSE: meaning = "the port is in use by another program"; break;
	case WSAEACCES: meaning = "Windows did not allow it"; break;
	case WSAECONNREFUSED: meaning = "nothing is listening there"; break;
	case WSAETIMEDOUT: meaning = "no answer"; break;
	case WSAENETUNREACH: meaning = "the network cannot be reached"; break;
	case WSAEHOSTUNREACH: meaning = "the PC cannot be reached"; break;
	case WSAECONNRESET: meaning = "the other side dropped the connection"; break;
	case WSAECONNABORTED: meaning = "the connection was dropped"; break;
	case WSAENETDOWN: meaning = "the network is down"; break;
	case WSAEADDRNOTAVAIL: meaning = "the address is not available on this PC"; break;
	default: break;
	}
	std::string text = "error " + std::to_string(code);
	if (meaning) text += std::string(" (") + meaning + ")";
	return text;
}

std::string describe_address(const sockaddr_in& address) {
	char text[64] = {};
	if (!inet_ntop(AF_INET, &address.sin_addr, text, sizeof(text))) return "?";
	return std::string(text) + ":" + std::to_string(ntohs(address.sin_port));
}

bool parse_address(const std::string& text, std::uint16_t default_port, sockaddr_in& address) {
	const std::size_t colon = text.rfind(':');
	const std::string host = colon == std::string::npos ? text : text.substr(0, colon);
	unsigned long port = default_port;
	if (colon != std::string::npos) {
		const std::string digits = text.substr(colon + 1);
		if (digits.empty() || digits.size() > 5 || digits.find_first_not_of("0123456789") != std::string::npos) return false;
		port = std::stoul(digits);
		if (port < 1 || port > 65535) return false;
	}
	address = {};
	address.sin_family = AF_INET;
	address.sin_port = htons(static_cast<u_short>(port));
	return inet_pton(AF_INET, host.c_str(), &address.sin_addr) == 1;
}

void keep_private(SOCKET socket) {
	if (socket != INVALID_SOCKET) SetHandleInformation(reinterpret_cast<HANDLE>(socket), HANDLE_FLAG_INHERIT, 0);
}

SOCKET make_socket(int type, int protocol) {
	SOCKET made = WSASocketW(AF_INET, type, protocol, nullptr, 0, WSA_FLAG_OVERLAPPED | kNoInherit);
	if (made != INVALID_SOCKET) return made;
	made = WSASocketW(AF_INET, type, protocol, nullptr, 0, WSA_FLAG_OVERLAPPED);
	keep_private(made);
	return made;
}

bool split_host(const std::string& text, std::uint16_t default_port, std::string& host, std::uint16_t& port) {
	const std::size_t colon = text.find(':');
	if (colon != text.rfind(':')) return false;
	host = colon == std::string::npos ? text : text.substr(0, colon);
	unsigned long number = default_port;
	if (colon != std::string::npos) {
		const std::string digits = text.substr(colon + 1);
		if (digits.empty() || digits.size() > 5 || digits.find_first_not_of("0123456789") != std::string::npos) return false;
		number = std::stoul(digits);
		if (number < 1 || number > 65535) return false;
	}
	if (host.empty() || host.size() > 253) return false;
	for (const char c : host) {
		const unsigned char byte = static_cast<unsigned char>(c);
		if (byte <= 0x20 || byte == 0x7F || std::string_view("/\\@,;\"'<>[]{}|").find(c) != std::string_view::npos) return false;
	}
	if (host.front() == '.' || host.front() == '-' || host.back() == '-') return false;
	port = static_cast<std::uint16_t>(number);
	return true;
}

Reactor::Reactor(Poster post_to_main) : m_post(std::move(post_to_main)), m_wake(CreateEventW(nullptr, TRUE, FALSE, nullptr)) {}

Reactor::~Reactor() {
	stop(INFINITE);
	if (m_wake) CloseHandle(m_wake);
}

bool Reactor::start(std::string& error) {
	if (m_thread) {
		if (!m_quit) return true;
		error = "the network thread is still stopping";
		return false;
	}
	if (!m_wake) {
		error = "no event, error " + std::to_string(GetLastError());
		return false;
	}
	m_quit = false;
	m_alive = make_alive();
	accept_commands(true);
	unsigned id = 0;
	m_thread = reinterpret_cast<HANDLE>(_beginthreadex(nullptr, 0, &Reactor::thread_entry, this, 0, &id));
	if (!m_thread) {
		accept_commands(false);
		error = "the network thread could not be started";
		return false;
	}
	return true;
}

bool Reactor::stop(std::uint32_t wait_ms) {
	m_alive->store(false);
	m_timers.clear();
	if (!m_thread) return true;
	m_quit = true;
	SetEvent(m_wake);
	const bool ended = WaitForSingleObject(m_thread, wait_ms) == WAIT_OBJECT_0;
	if (!ended) return false;
	CloseHandle(m_thread);
	m_thread = nullptr;
	m_thread_id = 0;
	accept_commands(false);
	m_due.clear();
	if (m_winsock.exchange(false)) WSACleanup();
	return true;
}

void Reactor::accept_commands(bool accept) {
	std::vector<Task> unused;
	{
		Hold hold(m_lock);
		m_accepting = accept;
		unused.swap(m_commands);
	}
}

void Reactor::run(Task task) {
	{
		Hold hold(m_lock);
		if (!m_accepting) return;
		m_commands.push_back(std::move(task));
	}
	SetEvent(m_wake);
}

bool Reactor::run_and_wait(Task task, std::uint32_t wait_ms) {
	if (!m_thread) return false;
	if (on_thread()) {
		task();
		return true;
	}
	struct Done {
		HANDLE event = CreateEventW(nullptr, TRUE, FALSE, nullptr);
		~Done() {
			if (event) CloseHandle(event);
		}
	};
	const auto done = std::make_shared<Done>();
	if (!done->event) return false;
	run([task = std::move(task), done]() mutable {
		try {
			task();
		} catch (...) {
		}
		task = nullptr;
		SetEvent(done->event);
	});
	return WaitForSingleObject(done->event, wait_ms) == WAIT_OBJECT_0;
}

void Reactor::to_main(Task task) {
	const Alive alive = m_alive;
	try {
		m_post([alive, task = std::move(task)] {
			if (alive->load()) task();
		});
	} catch (...) {
	}
}

void Reactor::set_timer(std::uint64_t key, std::uint64_t delay_ms, Task on_main) {
	const std::uint64_t generation = ++m_generation;
	m_timers[key] = {generation, std::move(on_main)};
	const std::uint64_t due = now_ms() + delay_ms;
	run([this, key, generation, due] { m_due[key] = Timer{due, generation}; });
}

void Reactor::cancel_timer(std::uint64_t key) {
	if (m_timers.erase(key) == 0) return;
	run([this, key] { m_due.erase(key); });
}

void Reactor::timer_fired(std::uint64_t key, std::uint64_t generation) {
	const auto found = m_timers.find(key);
	if (found == m_timers.end() || found->second.first != generation) return;
	const Task task = std::move(found->second.second);
	m_timers.erase(found);
	if (task) task();
}

bool Reactor::ensure_sockets(std::string& error) {
	if (m_winsock) return true;
	WSADATA data;
	const int result = WSAStartup(MAKEWORD(2, 2), &data);
	if (result != 0) {
		error = "Windows sockets could not be started: " + describe_error(result);
		return false;
	}
	m_winsock = true;
	return true;
}

bool Reactor::attach(SOCKET socket, long events, Source* source, std::string& error) {
	for (Watched& watched : m_watched) {
		if (watched.socket != socket) continue;
		if (WSAEventSelect(socket, watched.event, events) != 0) {
			error = "the socket could not be watched: " + describe_error(WSAGetLastError());
			return false;
		}
		watched.source = source;
		return true;
	}
	if (m_watched.size() + m_handles.size() >= kMostWatched) {
		error = "too many sockets are open";
		return false;
	}
	const WSAEVENT event = WSACreateEvent();
	if (event == WSA_INVALID_EVENT) {
		error = "no event: " + describe_error(WSAGetLastError());
		return false;
	}
	if (WSAEventSelect(socket, event, events) != 0) {
		error = "the socket could not be watched: " + describe_error(WSAGetLastError());
		WSACloseEvent(event);
		return false;
	}
	m_watched.push_back(Watched{socket, event, source});
	return true;
}

void Reactor::detach(SOCKET socket) {
	for (auto watched = m_watched.begin(); watched != m_watched.end(); ++watched) {
		if (watched->socket != socket) continue;
		WSAEventSelect(socket, nullptr, 0);
		WSACloseEvent(watched->event);
		m_watched.erase(watched);
		return;
	}
}

bool Reactor::watch_handle(HANDLE handle, Task signaled, std::string& error) {
	for (auto& watched : m_handles) {
		if (watched.first != handle) continue;
		watched.second = std::move(signaled);
		return true;
	}
	if (m_watched.size() + m_handles.size() >= kMostWatched) {
		error = "too many sockets are open";
		return false;
	}
	m_handles.emplace_back(handle, std::move(signaled));
	return true;
}

void Reactor::unwatch_handle(HANDLE handle) {
	m_handles.erase(std::remove_if(m_handles.begin(), m_handles.end(), [handle](const auto& watched) { return watched.first == handle; }), m_handles.end());
}

unsigned __stdcall Reactor::thread_entry(void* self) {
	static_cast<Reactor*>(self)->loop();
	return 0;
}

void Reactor::run_commands() {
	std::vector<Task> commands;
	{
		Hold hold(m_lock);
		commands.swap(m_commands);
	}
	for (Task& command : commands) {
		try {
			if (command) command();
		} catch (...) {
		}
		command = nullptr;
	}
}

DWORD Reactor::wait_time(std::uint64_t now) const {
	std::optional<std::uint64_t> earliest;
	for (const auto& timer : m_due) {
		if (!earliest || timer.second.due < *earliest) earliest = timer.second.due;
	}
	const Source* previous = nullptr;
	for (const Watched& watched : m_watched) {
		if (watched.source == previous) continue;
		previous = watched.source;
		const auto deadline = watched.source->deadline();
		if (deadline && (!earliest || *deadline < *earliest)) earliest = deadline;
	}
	if (!earliest) return INFINITE;
	if (*earliest <= now) return 0;
	return static_cast<DWORD>((std::min)(*earliest - now, std::uint64_t{0x7FFFFFFF}));
}

void Reactor::fire_timers(std::uint64_t now) {
	for (auto timer = m_due.begin(); timer != m_due.end();) {
		if (timer->second.due > now) {
			++timer;
			continue;
		}
		const std::uint64_t key = timer->first;
		const std::uint64_t generation = timer->second.generation;
		timer = m_due.erase(timer);
		to_main([this, key, generation] { timer_fired(key, generation); });
	}
}

void Reactor::fire_deadlines(std::uint64_t now) {
	std::vector<Source*> sources;
	for (const Watched& watched : m_watched) {
		if (std::find(sources.begin(), sources.end(), watched.source) == sources.end()) sources.push_back(watched.source);
	}
	for (Source* source : sources) {
		const bool still_there = std::any_of(m_watched.begin(), m_watched.end(), [source](const Watched& watched) { return watched.source == source; });
		if (!still_there) continue;
		const auto deadline = source->deadline();
		if (!deadline || *deadline > now) continue;
		try {
			source->on_deadline(now);
		} catch (...) {
		}
	}
}

void Reactor::loop() {
	m_thread_id = GetCurrentThreadId();
	std::vector<HANDLE> events;
	std::vector<SOCKET> sockets;
	while (!m_quit) {
		run_commands();
		if (m_quit) break;
		events.clear();
		sockets.clear();
		events.push_back(m_wake);
		for (const Watched& watched : m_watched) {
			events.push_back(watched.event);
			sockets.push_back(watched.socket);
		}
		std::vector<HANDLE> handles;
		for (const auto& watched : m_handles) {
			events.push_back(watched.first);
			handles.push_back(watched.first);
		}
		const DWORD result = WaitForMultipleObjects(static_cast<DWORD>(events.size()), events.data(), FALSE, wait_time(now_ms()));
		if (result == WAIT_FAILED) {
			Sleep(10);
			continue;
		}
		ResetEvent(m_wake);
		if (result != WAIT_TIMEOUT) {
			for (HANDLE handle : handles) {
				if (WaitForSingleObject(handle, 0) != WAIT_OBJECT_0) continue;
				const auto watched = std::find_if(m_handles.begin(), m_handles.end(), [handle](const auto& item) { return item.first == handle; });
				if (watched == m_handles.end()) continue;
				const Task signaled = watched->second;
				try {
					if (signaled) signaled();
				} catch (...) {
				}
			}
			for (SOCKET socket : sockets) {
				const auto watched = std::find_if(m_watched.begin(), m_watched.end(), [socket](const Watched& item) { return item.socket == socket; });
				if (watched == m_watched.end()) continue;
				WSANETWORKEVENTS found = {};
				if (WSAEnumNetworkEvents(socket, watched->event, &found) != 0 || found.lNetworkEvents == 0) continue;
				Source* source = watched->source;
				try {
					source->on_network(socket, found);
				} catch (...) {
				}
			}
		}
		const std::uint64_t now = now_ms();
		fire_timers(now);
		fire_deadlines(now);
	}
	run_commands();
	for (const Watched& watched : m_watched) {
		WSAEventSelect(watched.socket, nullptr, 0);
		WSACloseEvent(watched.event);
	}
	m_watched.clear();
	m_handles.clear();
}

}
