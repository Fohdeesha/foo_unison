#include "net/client.h"

#include <algorithm>
#include <deque>

namespace unison::net {

namespace {

constexpr std::size_t kReadChunk = 65536;
constexpr std::size_t kReadsPerEvent = 16;

}

class Client::Core : public Source {
public:
	Core(Reactor& reactor, Platform& platform, ClientConfig config, ClientEvents events, Alive alive, std::shared_ptr<std::atomic<std::uint64_t>> current)
		: m_reactor(reactor), m_platform(platform), m_config(std::move(config)), m_events(std::move(events)), m_alive(std::move(alive)), m_current(std::move(current)), m_buffer(kReadChunk) {}

	~Core() {
		if (m_socket == INVALID_SOCKET) return;
		if (m_reactor.on_thread()) m_reactor.detach(m_socket);
		closesocket(m_socket);
	}

	void connect(std::uint64_t attempt, const sockaddr_in& address, std::optional<Id> expected) {
		close_quietly();
		m_attempt = attempt;
		m_expected = expected;
		m_address = describe_address(address);
		std::string startup;
		if (!m_reactor.ensure_sockets(startup)) {
			fail(CloseReason::none, startup);
			return;
		}
		m_socket = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
		if (m_socket == INVALID_SOCKET) {
			fail(CloseReason::none, "no socket: " + describe_error(WSAGetLastError()));
			return;
		}
		const BOOL on = TRUE;
		setsockopt(m_socket, IPPROTO_TCP, TCP_NODELAY, reinterpret_cast<const char*>(&on), sizeof(on));
		std::string error;
		if (!m_reactor.attach(m_socket, FD_CONNECT | FD_READ | FD_WRITE | FD_CLOSE, this, error)) {
			fail(CloseReason::none, error);
			return;
		}
		m_connect_started = now_ms();
		m_connecting = true;
		if (::connect(m_socket, reinterpret_cast<const sockaddr*>(&address), sizeof(address)) != 0 && WSAGetLastError() != WSAEWOULDBLOCK) {
			fail(CloseReason::none, describe_error(WSAGetLastError()));
		}
	}

	void request(std::uint64_t attempt, const Id& playlist) {
		if (attempt != m_attempt || !m_session || !m_session->established()) return;
		const bool queued = std::find(m_wanted.begin(), m_wanted.end(), playlist) != m_wanted.end();
		if (!queued && m_wanted.size() < kMaxManifestEntries) m_wanted.push_back(playlist);
		service();
	}

	void disconnect() {
		if (m_session && !m_session->closed() && m_socket != INVALID_SOCKET) {
			m_session->say_bye();
			send_some();
		}
		close_quietly();
	}

	void on_network(SOCKET socket, const WSANETWORKEVENTS& events) override {
		if (socket != m_socket) return;
		if (m_connecting) {
			if (!(events.lNetworkEvents & FD_CONNECT)) return;
			const int code = events.iErrorCode[FD_CONNECT_BIT];
			if (code != 0) {
				fail(CloseReason::none, describe_error(code));
				return;
			}
			m_connecting = false;
			m_blocked = false;
			m_session = std::make_unique<FollowerSession>(m_platform, m_config.identity, m_expected, now_ms(), m_config.timings);
		}
		if (!m_session) return;
		if (events.lNetworkEvents & FD_WRITE) m_blocked = false;
		if (events.lNetworkEvents & (FD_READ | FD_CLOSE)) {
			if (!receive_some((events.lNetworkEvents & FD_CLOSE) != 0)) return;
		}
		service();
	}

	std::optional<std::uint64_t> deadline() const override {
		if (m_socket == INVALID_SOCKET) return std::nullopt;
		if (m_connecting) return m_connect_started + m_config.connect_timeout_ms;
		if (m_session) return m_session->next_deadline();
		return std::nullopt;
	}

	void on_deadline(std::uint64_t now) override {
		if (m_socket == INVALID_SOCKET) return;
		if (m_connecting) {
			if (now >= m_connect_started + m_config.connect_timeout_ms) fail(CloseReason::none, "no answer from " + m_address);
			return;
		}
		if (!m_session) return;
		m_session->tick(now);
		service();
	}

private:
	void post(Task task) {
		const Alive alive = m_alive;
		const auto current = m_current;
		const std::uint64_t attempt = m_attempt;
		m_reactor.to_main([alive, current, attempt, task = std::move(task)] {
			if (alive->load() && current->load() == attempt) task();
		});
	}

	void close_quietly() {
		if (m_socket != INVALID_SOCKET) {
			m_reactor.detach(m_socket);
			closesocket(m_socket);
			m_socket = INVALID_SOCKET;
		}
		m_session.reset();
		m_wanted.clear();
		m_connecting = false;
		m_blocked = false;
		m_was_established = false;
	}

	void fail(CloseReason reason, const std::string& why) {
		ClientEnded ended;
		ended.reason = reason;
		ended.why = why;
		ended.was_established = m_was_established;
		post([events = m_events, ended] {
			if (events.ended) events.ended(ended);
		});
		close_quietly();
	}

	bool receive_some(bool to_the_end) {
		for (std::size_t round = 0; to_the_end || round < kReadsPerEvent; ++round) {
			const int received = recv(m_socket, m_buffer.data(), static_cast<int>(m_buffer.size()), 0);
			if (received > 0) {
				m_session->receive(ByteView(reinterpret_cast<const std::uint8_t*>(m_buffer.data()), static_cast<std::size_t>(received)), now_ms());
				if (m_session->closed()) return true;
				continue;
			}
			if (received == 0) {
				deliver();
				if (m_socket != INVALID_SOCKET) fail(CloseReason::none, "the other side closed the connection");
				return false;
			}
			const int code = WSAGetLastError();
			if (code == WSAEWOULDBLOCK) return true;
			deliver();
			if (m_socket != INVALID_SOCKET) fail(CloseReason::none, describe_error(code));
			return false;
		}
		return true;
	}

	bool send_some() {
		while (!m_blocked && m_session) {
			const ByteView output = m_session->output();
			if (output.empty()) return true;
			const int sent = send(m_socket, reinterpret_cast<const char*>(output.data()), static_cast<int>((std::min)(output.size(), kReadChunk)), 0);
			if (sent == SOCKET_ERROR) {
				const int code = WSAGetLastError();
				if (code == WSAEWOULDBLOCK) {
					m_blocked = true;
					return true;
				}
				fail(CloseReason::none, describe_error(code));
				return false;
			}
			m_session->consumed(static_cast<std::size_t>(sent));
		}
		return true;
	}

	void deliver() {
		if (!m_session) return;
		for (auto& event : m_session->take_events()) {
			if (const auto* established = std::get_if<Established>(&event)) {
				m_was_established = true;
				post([events = m_events, id = established->main_id, name = established->main_name, key = established->key_required, address = m_address] {
					if (events.established) events.established(id, name, key, address);
				});
			} else if (auto* manifest = std::get_if<ManifestReceived>(&event)) {
				auto shared = std::make_shared<Manifest>(std::move(manifest->manifest));
				post([events = m_events, shared] {
					if (events.manifest) events.manifest(std::move(*shared));
				});
			} else if (auto* playlist = std::get_if<PlaylistReceived>(&event)) {
				auto shared = std::make_shared<std::vector<Entry>>(std::move(playlist->entries));
				post([events = m_events, id = playlist->id, hash = playlist->hash, shared] {
					if (events.playlist) events.playlist(id, hash, std::move(*shared));
				});
			} else if (const auto* gone = std::get_if<PlaylistGone>(&event)) {
				post([events = m_events, id = gone->id] {
					if (events.gone) events.gone(id);
				});
			} else if (const auto* closed = std::get_if<SessionClosed>(&event)) {
				if (send_some()) fail(closed->reason, closed->reason == CloseReason::none ? closed->detail : std::string(describe(closed->reason)) + (closed->detail.empty() ? "" : " (" + closed->detail + ")"));
				return;
			}
		}
	}

	void service() {
		if (!m_session) return;
		m_session->tick(now_ms());
		deliver();
		if (!m_session) return;
		while (m_session->established() && !m_session->busy() && !m_wanted.empty()) {
			const Id next = m_wanted.front();
			m_wanted.pop_front();
			m_session->request(next, now_ms());
		}
		deliver();
		if (!m_session) return;
		send_some();
	}

	Reactor& m_reactor;
	Platform& m_platform;
	ClientConfig m_config;
	ClientEvents m_events;
	Alive m_alive;
	std::shared_ptr<std::atomic<std::uint64_t>> m_current;
	std::vector<char> m_buffer;
	SOCKET m_socket = INVALID_SOCKET;
	std::unique_ptr<FollowerSession> m_session;
	std::deque<Id> m_wanted;
	std::optional<Id> m_expected;
	std::string m_address;
	std::uint64_t m_attempt = 0;
	std::uint64_t m_connect_started = 0;
	bool m_connecting = false;
	bool m_blocked = false;
	bool m_was_established = false;
};

Client::Client(Reactor& reactor, Platform& platform, ClientConfig config, ClientEvents events)
	: m_reactor(reactor), m_core(std::make_shared<Core>(reactor, platform, std::move(config), std::move(events), m_alive, m_attempt)) {}

Client::~Client() {
	m_alive->store(false);
	std::shared_ptr<Core> core = std::move(m_core);
	if (!m_reactor.running()) return;
	m_reactor.run_and_wait([core] { core->disconnect(); }, 2000);
	m_reactor.run([core]() mutable { core.reset(); });
}

void Client::connect(const sockaddr_in& address, std::optional<Id> expected_main) {
	const std::uint64_t attempt = m_attempt->fetch_add(1) + 1;
	m_reactor.run([core = m_core, attempt, address, expected_main] { core->connect(attempt, address, expected_main); });
}

void Client::request(const Id& playlist) {
	const std::uint64_t attempt = m_attempt->load();
	m_reactor.run([core = m_core, attempt, playlist] { core->request(attempt, playlist); });
}

void Client::disconnect() {
	m_attempt->fetch_add(1);
	m_reactor.run([core = m_core] { core->disconnect(); });
}

}
