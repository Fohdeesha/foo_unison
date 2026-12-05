#pragma once

#include "core/model.h"
#include "core/platform.h"
#include "core/session.h"
#include "net/reactor.h"

#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace unison::net {

struct ServerConfig {
	std::uint16_t tcp_port = kDefaultPort;
	std::uint16_t udp_port = kDefaultPort;
	Identity identity;
	SessionTimings timings;
	std::size_t most_followers = kMaxFollowers;
	std::size_t reads_per_event = 16;
	std::size_t connections_per_address = 4;
	bool pause_after_wrong_key = true;
	std::uint64_t first_key_pause_ms = 1000;
	std::uint64_t longest_key_pause_ms = 60000;
	std::size_t most_paused_addresses = 1024;
};

struct PeerLeft {
	std::uint32_t peer = 0;
	std::string name;
	std::string address;
	std::string why;
	CloseReason reason = CloseReason::none;
	bool was_follower = false;
};

struct ServerEvents {
	std::function<void(bool listening, std::string error, std::uint16_t tcp_port, std::uint16_t udp_port)> listening;
	std::function<void(std::uint32_t peer, std::string name, std::string address)> follower_joined;
	std::function<void(std::uint32_t peer, Id playlist)> playlist_wanted;
	std::function<void(PeerLeft left)> peer_left;
};

class Server {
public:
	Server(Reactor& reactor, Platform& platform, ServerConfig config, ServerEvents events);
	~Server();
	Server(const Server&) = delete;
	Server& operator=(const Server&) = delete;

	void open();
	void offer_manifest(std::shared_ptr<const Manifest> manifest);
	void provide(std::uint32_t peer, const Id& playlist, std::vector<Entry> entries);
	void provide_shared(std::uint32_t peer, const Id& playlist, std::shared_ptr<const std::vector<Entry>> entries);
	void missing(std::uint32_t peer, const Id& playlist);

private:
	class Core;

	Reactor& m_reactor;
	Alive m_alive = make_alive();
	std::shared_ptr<Core> m_core;
};

}
