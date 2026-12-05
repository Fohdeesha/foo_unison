#include "net/finder.h"

#include "core/messages.h"

#include <iphlpapi.h>

#include <algorithm>

namespace unison::net {

namespace {

constexpr int kDatagramsPerEvent = 64;
constexpr std::size_t kMostFound = 64;

std::vector<in_addr> broadcast_addresses() {
	std::vector<in_addr> result;
	in_addr limited;
	limited.s_addr = htonl(INADDR_BROADCAST);
	result.push_back(limited);
	ULONG size = 0;
	if (GetIpAddrTable(nullptr, &size, FALSE) != ERROR_INSUFFICIENT_BUFFER || size == 0) return result;
	std::vector<std::uint8_t> buffer;
	MIB_IPADDRTABLE* table = nullptr;
	for (int attempt = 0; attempt < 4; ++attempt) {
		buffer.assign(size + 4 * sizeof(MIB_IPADDRROW), 0);
		size = static_cast<ULONG>(buffer.size());
		table = reinterpret_cast<MIB_IPADDRTABLE*>(buffer.data());
		const DWORD read = GetIpAddrTable(table, &size, FALSE);
		if (read == NO_ERROR) break;
		table = nullptr;
		if (read != ERROR_INSUFFICIENT_BUFFER) break;
	}
	if (!table) return result;
	for (DWORD i = 0; i < table->dwNumEntries; ++i) {
		const DWORD address = table->table[i].dwAddr;
		const DWORD mask = table->table[i].dwMask;
		if (address == 0 || mask == 0 || mask == 0xFFFFFFFF || address == htonl(INADDR_LOOPBACK)) continue;
		in_addr directed;
		directed.s_addr = address | ~mask;
		const bool known = std::any_of(result.begin(), result.end(), [&directed](const in_addr& other) { return other.s_addr == directed.s_addr; });
		if (!known) result.push_back(directed);
	}
	return result;
}

}

class Finder::Core : public Source {
public:
	Core(Reactor& reactor, Platform& platform, Alive alive) : m_reactor(reactor), m_platform(platform), m_alive(std::move(alive)) {}

	~Core() {
		if (m_socket == INVALID_SOCKET) return;
		if (m_reactor.on_thread()) m_reactor.detach(m_socket);
		closesocket(m_socket);
	}

	void query(std::uint16_t udp_port, Done done, std::uint64_t collect_ms, const std::vector<std::string>& extra_targets) {
		m_waiting.push_back(std::move(done));
		if (m_socket != INVALID_SOCKET) return;
		m_found.clear();
		std::string error;
		if (!m_reactor.ensure_sockets(error)) {
			finish(error);
			return;
		}
		m_socket = make_socket(SOCK_DGRAM, IPPROTO_UDP);
		if (m_socket == INVALID_SOCKET) {
			finish("no socket: " + describe_error(WSAGetLastError()));
			return;
		}
		const BOOL on = TRUE;
		setsockopt(m_socket, SOL_SOCKET, SO_BROADCAST, reinterpret_cast<const char*>(&on), sizeof(on));
		if (!m_reactor.attach(m_socket, FD_READ, this, error)) {
			finish(error);
			return;
		}
		m_platform.random(m_nonce);
		DiscoveryQuery message;
		message.nonce = m_nonce;
		const Bytes datagram = encode_discovery(message);
		std::vector<in_addr> targets = broadcast_addresses();
		for (const std::string& text : extra_targets) {
			in_addr extra;
			if (inet_pton(AF_INET, text.c_str(), &extra) == 1) targets.push_back(extra);
		}
		int sent = 0;
		int last_error = 0;
		for (const in_addr& target : targets) {
			sockaddr_in to = {};
			to.sin_family = AF_INET;
			to.sin_addr = target;
			to.sin_port = htons(udp_port);
			if (sendto(m_socket, reinterpret_cast<const char*>(datagram.data()), static_cast<int>(datagram.size()), 0, reinterpret_cast<const sockaddr*>(&to), sizeof(to)) != SOCKET_ERROR) ++sent;
			else last_error = WSAGetLastError();
		}
		if (sent == 0) {
			finish("the query could not be sent: " + describe_error(last_error));
			return;
		}
		m_until = now_ms() + collect_ms;
	}

	void shutdown() {
		m_waiting.clear();
		close_socket();
	}

	void on_network(SOCKET socket, const WSANETWORKEVENTS& events) override {
		if (socket != m_socket || !(events.lNetworkEvents & FD_READ)) return;
		for (int i = 0; i < kDatagramsPerEvent; ++i) {
			std::uint8_t buffer[2048];
			sockaddr_in from = {};
			int size = sizeof(from);
			const int received = recvfrom(m_socket, reinterpret_cast<char*>(buffer), sizeof(buffer), 0, reinterpret_cast<sockaddr*>(&from), &size);
			if (received == SOCKET_ERROR) {
				if (WSAGetLastError() == WSAEWOULDBLOCK) return;
				continue;
			}
			const auto announce = decode_discovery_announce(ByteView(buffer, static_cast<std::size_t>(received)));
			if (!announce || announce->major != kProtocolMajor || announce->nonce != m_nonce) continue;
			FoundMain entry;
			entry.id = announce->main_id;
			entry.name = announce->name;
			entry.endpoint = from;
			entry.endpoint.sin_port = htons(announce->tcp_port);
			entry.address = describe_address(entry.endpoint);
			entry.key_required = (announce->flags & kFlagKeyRequired) != 0;
			const bool known = std::any_of(m_found.begin(), m_found.end(), [&entry](const FoundMain& other) { return other.id == entry.id && other.address == entry.address; });
			if (!known && m_found.size() < kMostFound) m_found.push_back(std::move(entry));
		}
	}

	std::optional<std::uint64_t> deadline() const override {
		if (m_socket == INVALID_SOCKET) return std::nullopt;
		return m_until;
	}

	void on_deadline(std::uint64_t now) override {
		if (m_socket != INVALID_SOCKET && now >= m_until) finish(std::string());
	}

private:
	void close_socket() {
		if (m_socket == INVALID_SOCKET) return;
		m_reactor.detach(m_socket);
		closesocket(m_socket);
		m_socket = INVALID_SOCKET;
	}

	void finish(const std::string& error) {
		close_socket();
		auto found = std::make_shared<std::vector<FoundMain>>(std::move(m_found));
		m_found.clear();
		std::vector<Done> waiting;
		waiting.swap(m_waiting);
		const Alive alive = m_alive;
		for (Done& done : waiting) {
			m_reactor.to_main([alive, done = std::move(done), found, error] {
				if (alive->load() && done) done(*found, error);
			});
		}
	}

	Reactor& m_reactor;
	Platform& m_platform;
	Alive m_alive;
	SOCKET m_socket = INVALID_SOCKET;
	DiscoveryNonce m_nonce{};
	std::uint64_t m_until = 0;
	std::vector<FoundMain> m_found;
	std::vector<Done> m_waiting;
};

Finder::Finder(Reactor& reactor, Platform& platform) : m_reactor(reactor), m_core(std::make_shared<Core>(reactor, platform, m_alive)) {}

Finder::~Finder() {
	m_alive->store(false);
	std::shared_ptr<Core> core = std::move(m_core);
	if (!m_reactor.running()) return;
	m_reactor.run_and_wait([core] { core->shutdown(); }, 2000);
	m_reactor.run([core]() mutable { core.reset(); });
}

void Finder::query(std::uint16_t udp_port, Done done, std::uint64_t collect_ms, std::vector<std::string> extra_targets) {
	auto shared = std::make_shared<Done>(std::move(done));
	m_reactor.run([core = m_core, udp_port, shared, collect_ms, extra_targets = std::move(extra_targets)] { core->query(udp_port, std::move(*shared), collect_ms, extra_targets); });
}

}
