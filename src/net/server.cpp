#include "net/server.h"

#include "core/messages.h"

#include <algorithm>
#include <map>
#include <optional>

namespace unison::net {

namespace {

constexpr std::size_t kSpareConnections = 8;
constexpr std::uint64_t kLingerMs = 2000;
constexpr int kAcceptsPerEvent = 16;
constexpr std::uint64_t kGreetingGraceMs = 1000;
constexpr int kDatagramsPerEvent = 32;
constexpr int kAnswersPerSecond = 50;
constexpr int kAnswersPerSource = 4;
constexpr std::size_t kSourcesCounted = 256;
constexpr std::size_t kReadChunk = 65536;

void shut(SOCKET& socket) {
	if (socket != INVALID_SOCKET) closesocket(socket);
	socket = INVALID_SOCKET;
}

bool reads_nothing_more(CloseReason reason) {
	return reason == CloseReason::stalled || reason == CloseReason::flooded || reason == CloseReason::timeout;
}

std::uint16_t bound_port(SOCKET socket, std::uint16_t asked) {
	sockaddr_in address = {};
	int size = sizeof(address);
	if (getsockname(socket, reinterpret_cast<sockaddr*>(&address), &size) != 0) return asked;
	return ntohs(address.sin_port);
}

}

class Server::Core : public Source {
public:
	Core(Reactor& reactor, Platform& platform, ServerConfig config, ServerEvents events, Alive alive)
		: m_reactor(reactor), m_platform(platform), m_config(std::move(config)), m_events(std::move(events)), m_alive(std::move(alive)), m_buffer(kReadChunk) {}

	~Core() {
		if (m_reactor.on_thread()) {
			shutdown();
			return;
		}
		for (auto& item : m_peers) shut(item.second.socket);
		shut(m_listener);
		shut(m_datagram);
	}

	void open() {
		close_sockets();
		std::string error;
		const bool opened = m_reactor.ensure_sockets(error) && open_listener(error) && open_datagram(error);
		if (!opened) close_sockets();
		post([events = m_events, opened, error, tcp = m_tcp_port, udp = m_udp_port] {
			if (events.listening) events.listening(opened, error, tcp, udp);
		});
	}

	void shutdown() {
		for (auto& item : m_peers) {
			Peer& peer = item.second;
			if (peer.socket == INVALID_SOCKET) continue;
			if (!peer.session->closed()) peer.session->say_bye();
			send_some(peer);
			m_reactor.detach(peer.socket);
			shut(peer.socket);
		}
		m_peers.clear();
		close_sockets();
	}

	void offer_manifest(std::shared_ptr<const Manifest> manifest) {
		m_manifest = std::move(manifest);
		const std::uint64_t now = now_ms();
		std::vector<std::uint32_t> ids;
		for (const auto& item : m_peers) ids.push_back(item.first);
		for (std::uint32_t id : ids) {
			const auto found = m_peers.find(id);
			if (found == m_peers.end() || !found->second.session->accepted()) continue;
			found->second.session->tick(now);
			found->second.session->offer_manifest(m_manifest);
			service(id);
		}
	}

	void provide(std::uint32_t id, const Id& playlist, std::shared_ptr<const std::vector<Entry>> entries) {
		const auto found = m_peers.find(id);
		if (found == m_peers.end()) return;
		found->second.session->tick(now_ms());
		found->second.session->provide_shared_playlist(playlist, std::move(entries));
		service(id);
	}

	void missing(std::uint32_t id, const Id& playlist) {
		const auto found = m_peers.find(id);
		if (found == m_peers.end()) return;
		found->second.session->tick(now_ms());
		found->second.session->playlist_missing(playlist);
		service(id);
	}

	void on_network(SOCKET socket, const WSANETWORKEVENTS& events) override {
		if (socket == m_listener) {
			if (events.lNetworkEvents & FD_ACCEPT) accept_some();
			return;
		}
		if (socket == m_datagram) {
			if (events.lNetworkEvents & FD_READ) answer_queries();
			return;
		}
		const auto found = std::find_if(m_peers.begin(), m_peers.end(), [socket](const auto& item) { return item.second.socket == socket; });
		if (found == m_peers.end()) return;
		const std::uint32_t id = found->first;
		Peer& peer = found->second;
		if (events.lNetworkEvents & FD_WRITE) peer.blocked = false;
		if (events.lNetworkEvents & (FD_READ | FD_CLOSE)) {
			if (!receive_some(peer, (events.lNetworkEvents & FD_CLOSE) != 0)) {
				drop(id, peer.failure);
				return;
			}
		}
		service(id);
	}

	std::optional<std::uint64_t> deadline() const override {
		std::optional<std::uint64_t> earliest;
		for (const auto& item : m_peers) {
			const Peer& peer = item.second;
			std::optional<std::uint64_t> one = peer.session->closed() ? std::optional<std::uint64_t>(peer.closing_since + kLingerMs) : peer.session->next_deadline();
			if (one && (!earliest || *one < *earliest)) earliest = one;
		}
		return earliest;
	}

	void on_deadline(std::uint64_t now) override {
		std::vector<std::uint32_t> ids;
		for (const auto& item : m_peers) ids.push_back(item.first);
		for (std::uint32_t id : ids) {
			const auto found = m_peers.find(id);
			if (found == m_peers.end()) continue;
			Peer& peer = found->second;
			if (peer.session->closed()) {
				if (now >= peer.closing_since + kLingerMs) drop(id, std::string());
				continue;
			}
			peer.session->tick(now);
			service(id);
		}
	}

private:
	struct Peer {
		SOCKET socket = INVALID_SOCKET;
		std::unique_ptr<MainSession> session;
		std::uint32_t ip = 0;
		std::string address;
		std::string name;
		std::string failure;
		bool blocked = false;
		bool joined = false;
		bool reported = false;
		std::uint64_t connected_at = 0;
		std::uint64_t closing_since = 0;
		CloseReason reason = CloseReason::none;
		std::string detail;
	};

	void post(Task task) {
		const Alive alive = m_alive;
		m_reactor.to_main([alive, task = std::move(task)] {
			if (alive->load()) task();
		});
	}

	bool open_listener(std::string& error) {
		m_listener = make_socket(SOCK_STREAM, IPPROTO_TCP);
		if (m_listener == INVALID_SOCKET) {
			error = "no socket: " + describe_error(WSAGetLastError());
			return false;
		}
		sockaddr_in address = {};
		address.sin_family = AF_INET;
		address.sin_addr.s_addr = htonl(INADDR_ANY);
		address.sin_port = htons(m_config.tcp_port);
		if (bind(m_listener, reinterpret_cast<const sockaddr*>(&address), sizeof(address)) != 0) {
			error = "TCP port " + std::to_string(m_config.tcp_port) + " could not be opened: " + describe_error(WSAGetLastError());
			return false;
		}
		if (!m_reactor.attach(m_listener, FD_ACCEPT, this, error)) return false;
		if (listen(m_listener, 16) != 0) {
			error = "TCP port " + std::to_string(m_config.tcp_port) + " could not be listened on: " + describe_error(WSAGetLastError());
			return false;
		}
		m_tcp_port = bound_port(m_listener, m_config.tcp_port);
		return true;
	}

	bool open_datagram(std::string& error) {
		m_datagram = make_socket(SOCK_DGRAM, IPPROTO_UDP);
		if (m_datagram == INVALID_SOCKET) {
			error = "no socket: " + describe_error(WSAGetLastError());
			return false;
		}
		const BOOL on = TRUE;
		setsockopt(m_datagram, SOL_SOCKET, SO_REUSEADDR, reinterpret_cast<const char*>(&on), sizeof(on));
		sockaddr_in address = {};
		address.sin_family = AF_INET;
		address.sin_addr.s_addr = htonl(INADDR_ANY);
		address.sin_port = htons(m_config.udp_port);
		if (bind(m_datagram, reinterpret_cast<const sockaddr*>(&address), sizeof(address)) != 0) {
			error = "UDP port " + std::to_string(m_config.udp_port) + " could not be opened: " + describe_error(WSAGetLastError());
			return false;
		}
		m_udp_port = bound_port(m_datagram, m_config.udp_port);
		return m_reactor.attach(m_datagram, FD_READ, this, error);
	}

	void close_sockets() {
		if (m_listener != INVALID_SOCKET) m_reactor.detach(m_listener);
		shut(m_listener);
		if (m_datagram != INVALID_SOCKET) m_reactor.detach(m_datagram);
		shut(m_datagram);
	}

	struct Pause {
		std::uint64_t until = 0;
		std::uint64_t length = 0;
	};

	bool turned_away(std::uint32_t ip) {
		const auto paused = m_pauses.find(ip);
		if (paused != m_pauses.end() && now_ms() < paused->second.until) return true;
		const std::size_t from_there = static_cast<std::size_t>(std::count_if(m_peers.begin(), m_peers.end(), [ip](const auto& item) { return item.second.ip == ip; }));
		return from_there >= m_config.connections_per_address;
	}

	void pause(std::uint32_t ip) {
		const std::uint64_t now = now_ms();
		if (m_pauses.size() >= m_config.most_paused_addresses) {
			for (auto it = m_pauses.begin(); it != m_pauses.end();) it = now >= it->second.until ? m_pauses.erase(it) : std::next(it);
		}
		if (m_pauses.size() >= m_config.most_paused_addresses && m_pauses.find(ip) == m_pauses.end()) return;
		Pause& entry = m_pauses[ip];
		entry.length = entry.length == 0 ? m_config.first_key_pause_ms : (std::min)(entry.length * 2, m_config.longest_key_pause_ms);
		entry.until = now + entry.length;
	}

	bool make_room() {
		const std::uint64_t now = now_ms();
		std::optional<std::uint32_t> oldest;
		std::uint64_t oldest_at = 0;
		for (const auto& item : m_peers) {
			const Peer& peer = item.second;
			if (peer.session->accepted() || now - peer.connected_at < kGreetingGraceMs) continue;
			if (!oldest || peer.connected_at < oldest_at) {
				oldest = item.first;
				oldest_at = peer.connected_at;
			}
		}
		if (!oldest) return false;
		drop(*oldest, "made room for a new connection");
		return true;
	}

	std::size_t followers() const {
		return static_cast<std::size_t>(std::count_if(m_peers.begin(), m_peers.end(), [](const auto& item) { return item.second.session->accepted(); }));
	}

	std::size_t followers_heard_lately() const {
		const std::uint64_t now = now_ms();
		const std::uint64_t lately = m_config.timings.ping_after_ms + m_config.timings.ping_after_ms / 6;
		return static_cast<std::size_t>(std::count_if(m_peers.begin(), m_peers.end(), [now, lately](const auto& item) {
			const MainSession& session = *item.second.session;
			return session.accepted() && now - session.last_received() <= lately;
		}));
	}

	void accept_some() {
		for (int i = 0; i < kAcceptsPerEvent && m_listener != INVALID_SOCKET; ++i) {
			sockaddr_in from = {};
			int size = sizeof(from);
			SOCKET accepted = accept(m_listener, reinterpret_cast<sockaddr*>(&from), &size);
			if (accepted == INVALID_SOCKET) {
				if (WSAGetLastError() == WSAEWOULDBLOCK) return;
				continue;
			}
			keep_private(accepted);
			if (turned_away(from.sin_addr.s_addr) || (m_peers.size() >= m_config.most_followers + kSpareConnections && !make_room())) {
				shut(accepted);
				continue;
			}
			const BOOL on = TRUE;
			setsockopt(accepted, IPPROTO_TCP, TCP_NODELAY, reinterpret_cast<const char*>(&on), sizeof(on));
			std::string error;
			if (!m_reactor.attach(accepted, FD_READ | FD_WRITE | FD_CLOSE, this, error)) {
				shut(accepted);
				continue;
			}
			const std::uint32_t id = ++m_last_peer;
			Peer peer;
			peer.socket = accepted;
			peer.ip = from.sin_addr.s_addr;
			peer.address = describe_address(from);
			peer.connected_at = now_ms();
			const auto admission = followers_heard_lately() >= m_config.most_followers ? MainSession::Admission::full : MainSession::Admission::welcome;
			peer.session = std::make_unique<MainSession>(m_platform, m_config.identity, admission, now_ms(), m_config.timings);
			m_peers.emplace(id, std::move(peer));
			service(id);
		}
	}

	void answer_queries() {
		for (int i = 0; i < kDatagramsPerEvent && m_datagram != INVALID_SOCKET; ++i) {
			std::uint8_t buffer[2048];
			sockaddr_in from = {};
			int size = sizeof(from);
			const int received = recvfrom(m_datagram, reinterpret_cast<char*>(buffer), sizeof(buffer), 0, reinterpret_cast<sockaddr*>(&from), &size);
			if (received == SOCKET_ERROR) {
				if (WSAGetLastError() == WSAEWOULDBLOCK) return;
				continue;
			}
			const auto query = decode_discovery_query(ByteView(buffer, static_cast<std::size_t>(received)));
			if (!query || query->major != kProtocolMajor || m_listener == INVALID_SOCKET) continue;
			const std::uint64_t second = now_ms() / 1000;
			if (second != m_answer_second) {
				m_answer_second = second;
				m_answers = 0;
				m_answers_by_source.clear();
			}
			const auto source = m_answers_by_source.find(from.sin_addr.s_addr);
			if (source != m_answers_by_source.end()) {
				if (++source->second > kAnswersPerSource) continue;
			} else if (m_answers_by_source.size() < kSourcesCounted) {
				m_answers_by_source.emplace(from.sin_addr.s_addr, 1);
			}
			if (++m_answers > kAnswersPerSecond) continue;
			DiscoveryAnnounce announce;
			announce.nonce = query->nonce;
			announce.main_id = m_config.identity.id;
			announce.tcp_port = m_tcp_port;
			announce.flags = m_config.identity.key.empty() ? std::uint8_t{0} : kFlagKeyRequired;
			announce.name = m_config.identity.name;
			const Bytes datagram = encode_discovery(announce);
			sendto(m_datagram, reinterpret_cast<const char*>(datagram.data()), static_cast<int>(datagram.size()), 0, reinterpret_cast<const sockaddr*>(&from), sizeof(from));
		}
	}

	bool receive_some(Peer& peer, bool to_the_end) {
		if (!peer.session->accepted()) peer.session->set_room(followers_heard_lately() < m_config.most_followers);
		for (std::size_t round = 0; to_the_end || round < (std::max)(m_config.reads_per_event, std::size_t{1}); ++round) {
			const int received = recv(peer.socket, m_buffer.data(), static_cast<int>(m_buffer.size()), 0);
			if (received > 0) {
				peer.session->receive(ByteView(reinterpret_cast<const std::uint8_t*>(m_buffer.data()), static_cast<std::size_t>(received)), now_ms());
				if (peer.session->closed()) return true;
				continue;
			}
			if (received == 0) {
				peer.failure = "the other side closed the connection";
				return false;
			}
			const int code = WSAGetLastError();
			if (code == WSAEWOULDBLOCK) return true;
			peer.failure = describe_error(code);
			return false;
		}
		return true;
	}

	bool send_some(Peer& peer) {
		while (!peer.blocked) {
			const ByteView output = peer.session->output();
			if (output.empty()) return true;
			const int sent = send(peer.socket, reinterpret_cast<const char*>(output.data()), static_cast<int>((std::min)(output.size(), kReadChunk)), 0);
			if (sent == SOCKET_ERROR) {
				const int code = WSAGetLastError();
				if (code == WSAEWOULDBLOCK) {
					peer.blocked = true;
					return true;
				}
				peer.failure = describe_error(code);
				return false;
			}
			peer.session->consumed(static_cast<std::size_t>(sent));
		}
		return true;
	}

	void service(std::uint32_t id) {
		const auto found = m_peers.find(id);
		if (found == m_peers.end()) return;
		Peer& peer = found->second;
		peer.session->tick(now_ms());
		for (auto& event : peer.session->take_events()) {
			if (const auto* wanted = std::get_if<PlaylistWanted>(&event)) {
				post([events = m_events, id, playlist = wanted->id] {
					if (events.playlist_wanted) events.playlist_wanted(id, playlist);
				});
			} else if (const auto* accepted = std::get_if<FollowerAccepted>(&event)) {
				m_pauses.erase(peer.ip);
				peer.joined = true;
				peer.name = accepted->name;
				std::vector<std::uint32_t> older;
				for (const auto& other : m_peers) {
					if (other.first != id && other.second.session->accepted() && other.second.session->follower_id() == peer.session->follower_id()) older.push_back(other.first);
				}
				for (const std::uint32_t old : older) drop(old, "the same follower connected again");
				post([events = m_events, id, name = peer.name, address = peer.address] {
					if (events.follower_joined) events.follower_joined(id, name, address);
				});
				if (m_manifest) peer.session->offer_manifest(m_manifest);
			} else if (const auto* closed = std::get_if<SessionClosed>(&event)) {
				peer.closing_since = now_ms();
				peer.reason = closed->reason;
				peer.detail = closed->detail;
				const bool refused = closed->reason == CloseReason::refused_key || closed->reason == CloseReason::refused_version || closed->reason == CloseReason::refused_full;
				if (refused && m_config.pause_after_wrong_key) pause(peer.ip);
			}
		}
		if (!send_some(peer)) {
			drop(id, peer.failure);
			return;
		}
		if (peer.session->closed() && (!peer.session->has_output() || reads_nothing_more(peer.reason))) drop(id, std::string());
	}

	void drop(std::uint32_t id, const std::string& failure) {
		const auto found = m_peers.find(id);
		if (found == m_peers.end()) return;
		Peer& peer = found->second;
		PeerLeft left;
		left.peer = id;
		left.name = peer.name;
		left.address = peer.address;
		left.was_follower = peer.joined;
		left.reason = peer.reason;
		if (peer.reason != CloseReason::none) left.why = std::string(describe(peer.reason)) + (peer.detail.empty() ? "" : " (" + peer.detail + ")");
		else left.why = failure;
		m_reactor.detach(peer.socket);
		shut(peer.socket);
		m_peers.erase(found);
		post([events = m_events, left] {
			if (events.peer_left) events.peer_left(left);
		});
	}

	Reactor& m_reactor;
	Platform& m_platform;
	ServerConfig m_config;
	ServerEvents m_events;
	Alive m_alive;
	std::vector<char> m_buffer;
	SOCKET m_listener = INVALID_SOCKET;
	SOCKET m_datagram = INVALID_SOCKET;
	std::uint16_t m_tcp_port = 0;
	std::uint16_t m_udp_port = 0;
	std::map<std::uint32_t, Peer> m_peers;
	std::map<std::uint32_t, Pause> m_pauses;
	std::uint32_t m_last_peer = 0;
	std::shared_ptr<const Manifest> m_manifest;
	std::uint64_t m_answer_second = 0;
	int m_answers = 0;
	std::map<std::uint32_t, int> m_answers_by_source;
};

Server::Server(Reactor& reactor, Platform& platform, ServerConfig config, ServerEvents events)
	: m_reactor(reactor), m_core(std::make_shared<Core>(reactor, platform, std::move(config), std::move(events), m_alive)) {}

Server::~Server() {
	m_alive->store(false);
	std::shared_ptr<Core> core = std::move(m_core);
	if (!m_reactor.running()) return;
	m_reactor.run_and_wait([core] { core->shutdown(); }, 2000);
	m_reactor.run([core]() mutable { core.reset(); });
}

void Server::open() {
	m_reactor.run([core = m_core] { core->open(); });
}

void Server::offer_manifest(std::shared_ptr<const Manifest> manifest) {
	m_reactor.run([core = m_core, manifest = std::move(manifest)] { core->offer_manifest(manifest); });
}

void Server::provide(std::uint32_t peer, const Id& playlist, std::vector<Entry> entries) {
	provide_shared(peer, playlist, std::make_shared<const std::vector<Entry>>(std::move(entries)));
}

void Server::provide_shared(std::uint32_t peer, const Id& playlist, std::shared_ptr<const std::vector<Entry>> entries) {
	m_reactor.run([core = m_core, peer, playlist, entries = std::move(entries)] { core->provide(peer, playlist, entries); });
}

void Server::missing(std::uint32_t peer, const Id& playlist) {
	m_reactor.run([core = m_core, peer, playlist] { core->missing(peer, playlist); });
}

}
