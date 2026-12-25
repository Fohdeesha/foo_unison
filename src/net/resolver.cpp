#include "net/resolver.h"

#include <cstring>
#include <string_view>

namespace unison::net {

namespace {

using CancelLookup = INT(WSAAPI*)(LPHANDLE);
using LookupResult = INT(WSAAPI*)(LPOVERLAPPED);

struct Api {
	CancelLookup cancel = nullptr;
	LookupResult result = nullptr;
};

const Api& api() {
	static const Api loaded = [] {
		Api found;
		const HMODULE module = GetModuleHandleW(L"ws2_32.dll");
		if (!module) return found;
		found.cancel = reinterpret_cast<CancelLookup>(reinterpret_cast<void*>(GetProcAddress(module, "GetAddrInfoExCancel")));
		found.result = reinterpret_cast<LookupResult>(reinterpret_cast<void*>(GetProcAddress(module, "GetAddrInfoExOverlappedResult")));
		return found;
	}();
	return loaded;
}

std::wstring widen(const std::string& text) {
	if (text.empty()) return std::wstring();
	const int size = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(), static_cast<int>(text.size()), nullptr, 0);
	if (size <= 0) return std::wstring();
	std::wstring wide(static_cast<std::size_t>(size), L'\0');
	MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(), static_cast<int>(text.size()), wide.data(), size);
	return wide;
}

std::string describe_lookup(int code) {
	switch (code) {
	case WSAHOST_NOT_FOUND: return "no PC of that name was found";
	case WSATRY_AGAIN: return "the name could not be looked up just now";
	case WSANO_DATA: return "that name has no IPv4 address";
	case WSAETIMEDOUT: return "looking the name up took too long";
	default: return describe_error(code);
	}
}

struct Pending {
	OVERLAPPED overlapped = {};
	HANDLE event = nullptr;
	HANDLE cancel = nullptr;
	ADDRINFOEXW* result = nullptr;

	~Pending() {
		if (result) FreeAddrInfoExW(result);
		if (event) CloseHandle(event);
	}
};

}

std::optional<Target> read_target(const std::string& text, std::uint16_t default_port) {
	const std::size_t colon = text.find(':');
	Target target{text.substr(0, colon), default_port, std::nullopt};
	if (colon != std::string::npos) {
		const std::string digits = text.substr(colon + 1);
		if (digits.empty() || digits.size() > 5 || digits.find_first_not_of("0123456789") != std::string::npos) return std::nullopt;
		const unsigned long port = std::stoul(digits);
		if (port < 1 || port > 65535) return std::nullopt;
		target.port = static_cast<std::uint16_t>(port);
	}
	sockaddr_in address = {};
	address.sin_family = AF_INET;
	address.sin_port = htons(target.port);
	if (inet_pton(AF_INET, target.host.c_str(), &address.sin_addr) == 1) {
		target.address = address;
		return target;
	}
	const std::string& host = target.host;
	if (host.size() > 253 || host.find_first_not_of("0123456789.") == std::string::npos) return std::nullopt;
	for (const char c : host) {
		const unsigned char byte = static_cast<unsigned char>(c);
		if (byte <= 0x20 || byte == 0x7F || std::string_view("/\\@,;\"'<>[]{}|").find(c) != std::string_view::npos) return std::nullopt;
	}
	if (host.front() == '.' || host.front() == '-' || host.back() == '-') return std::nullopt;
	return target;
}

bool names_supported() {
	return api().cancel != nullptr && api().result != nullptr;
}

class Resolver::Core {
public:
	Core(Reactor& reactor, Alive alive) : m_reactor(reactor), m_alive(std::move(alive)) {}

	~Core() { stop(); }

	void lookup(const std::string& host, std::uint16_t port, Done done) {
		stop();
		m_done = std::move(done);
		m_port = port;
		if (!names_supported()) {
			finish(std::nullopt, "this Windows cannot look names up in the background, so type the leader's IP address");
			return;
		}
		std::string error;
		if (!m_reactor.ensure_sockets(error)) {
			finish(std::nullopt, error);
			return;
		}
		const std::wstring name = widen(host);
		if (name.empty()) {
			finish(std::nullopt, "that is not a name that can be looked up");
			return;
		}
		auto pending = std::make_unique<Pending>();
		pending->event = CreateEventW(nullptr, TRUE, FALSE, nullptr);
		if (!pending->event) {
			finish(std::nullopt, "no event, error " + std::to_string(GetLastError()));
			return;
		}
		pending->overlapped.hEvent = pending->event;
		ADDRINFOEXW hints = {};
		hints.ai_family = AF_INET;
		hints.ai_socktype = SOCK_STREAM;
		hints.ai_protocol = IPPROTO_TCP;
		timeval timeout = {static_cast<long>(kLookupTimeoutMs / 1000), 0};
		const INT started = GetAddrInfoExW(name.c_str(), nullptr, NS_ALL, nullptr, &hints, &pending->result, &timeout, &pending->overlapped, nullptr, &pending->cancel);
		if (started != WSA_IO_PENDING) {
			complete(*pending, started);
			return;
		}
		const HANDLE event = pending->event;
		m_pending = std::move(pending);
		if (!m_reactor.watch_handle(event, [this] { signaled(); }, error)) {
			cancel_pending();
			finish(std::nullopt, error);
		}
	}

	void stop() {
		m_done = nullptr;
		cancel_pending();
	}

private:
	void signaled() {
		if (!m_pending) return;
		m_reactor.unwatch_handle(m_pending->event);
		std::unique_ptr<Pending> pending = std::move(m_pending);
		complete(*pending, api().result(&pending->overlapped));
	}

	void cancel_pending() {
		if (!m_pending) return;
		m_reactor.unwatch_handle(m_pending->event);
		api().cancel(&m_pending->cancel);
		if (WaitForSingleObject(m_pending->event, 5000) != WAIT_OBJECT_0) {
			static_cast<void>(m_pending.release());
			return;
		}
		m_pending.reset();
	}

	void complete(Pending& pending, INT code) {
		std::optional<sockaddr_in> found;
		if (code == NO_ERROR) {
			for (const ADDRINFOEXW* item = pending.result; item; item = item->ai_next) {
				if (item->ai_family != AF_INET || !item->ai_addr || item->ai_addrlen < sizeof(sockaddr_in)) continue;
				sockaddr_in address;
				std::memcpy(&address, item->ai_addr, sizeof(address));
				address.sin_port = htons(m_port);
				found = address;
				break;
			}
		}
		if (found) finish(found, std::string());
		else finish(std::nullopt, describe_lookup(code == NO_ERROR ? WSANO_DATA : code));
	}

	void finish(std::optional<sockaddr_in> address, std::string error) {
		Done done = std::move(m_done);
		m_done = nullptr;
		if (!done) return;
		const Alive alive = m_alive;
		m_reactor.to_main([alive, done = std::move(done), address, error = std::move(error)] {
			if (alive->load()) done(address, error);
		});
	}

	Reactor& m_reactor;
	Alive m_alive;
	Done m_done;
	std::uint16_t m_port = 0;
	std::unique_ptr<Pending> m_pending;
};

Resolver::Resolver(Reactor& reactor) : m_reactor(reactor), m_core(std::make_shared<Core>(reactor, m_alive)) {}

Resolver::~Resolver() {
	m_alive->store(false);
	std::shared_ptr<Core> core = std::move(m_core);
	if (!m_reactor.running()) return;
	m_reactor.run_and_wait([core] { core->stop(); }, 6000);
	m_reactor.run([core]() mutable { core.reset(); });
}

void Resolver::lookup(const std::string& host, std::uint16_t port, Done done) {
	auto shared = std::make_shared<Done>(std::move(done));
	m_reactor.run([core = m_core, host, port, shared] { core->lookup(host, port, std::move(*shared)); });
}

void Resolver::cancel() {
	m_reactor.run([core = m_core] { core->stop(); });
}

}
