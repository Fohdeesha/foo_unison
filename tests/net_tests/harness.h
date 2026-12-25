#pragma once

#include "net/client.h"
#include "net/finder.h"
#include "net/reactor.h"
#include "net/resolver.h"
#include "net/server.h"

#include "core/messages.h"
#include "core/platform.h"
#include "core/session.h"

#include <atomic>
#include <functional>
#include <map>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <vector>

namespace harness {

std::uint64_t now();
std::uint32_t stretched(std::uint32_t limit);
void note(const char* format, ...);
DWORD handle_count();
void violation();
int violations();

class Limit {
public:
	Limit(const char* name, unsigned seconds);
	~Limit();
	Limit(const Limit&) = delete;
	Limit& operator=(const Limit&) = delete;
};

class MainQueue {
public:
	MainQueue();
	unison::net::Poster poster() const;
	std::size_t pump();
	bool pump_until(const std::function<bool()>& done, std::uint64_t timeout_ms);
	void pump_for(std::uint64_t ms);
	bool wait_for_waiting(std::size_t count, std::uint64_t timeout_ms) const;
	bool on_main() const { return GetCurrentThreadId() == m_thread; }

private:
	bool pump_to(std::uint64_t deadline, const std::function<bool()>& done);

	struct State;
	std::shared_ptr<State> m_state;
	DWORD m_thread;
};

struct Bench {
	MainQueue queue;
	unison::net::Reactor reactor;
	bool started = false;

	Bench();
};

struct Playlist {
	std::string name;
	std::vector<unison::Entry> entries;
};

struct Joined {
	std::uint32_t peer = 0;
	std::string name;
	std::string address;
};

struct Station {
	MainQueue& queue;
	unison::net::Reactor& reactor;
	unison::net::ServerConfig config;
	std::unique_ptr<unison::net::Server> server;
	std::shared_ptr<bool> retired;
	int listening_events = 0;
	bool listening = false;
	std::string error;
	std::uint16_t tcp_port = 0;
	std::uint16_t udp_port = 0;
	std::vector<Joined> joined;
	std::vector<unison::net::PeerLeft> left;
	std::map<unison::Id, Playlist> playlists;
	std::set<unison::ContentHash> ever_published;
	std::map<unison::Id, std::set<unison::ContentHash>> published_as;
	std::uint64_t generation = 0;
	std::shared_ptr<const unison::Manifest> current;
	int requests = 0;
	bool answer_requests = true;
	std::function<void()> on_joined;

	Station(MainQueue& queue, unison::net::Reactor& reactor, unison::net::ServerConfig config = {});
	~Station();
	bool open(std::uint64_t timeout_ms = 5000);
	void close();
	unison::Id add(const std::string& name, std::vector<unison::Entry> entries);
	void change(const unison::Id& id, std::vector<unison::Entry> entries);
	void publish();
	std::size_t followers_now() const;
	std::size_t followers_left() const;
};

struct Got {
	unison::Id id;
	unison::ContentHash hash;
	std::vector<unison::Entry> entries;
};

struct Follower {
	MainQueue& queue;
	unison::net::Reactor& reactor;
	std::unique_ptr<unison::net::Client> client;
	std::shared_ptr<bool> retired;
	int established = 0;
	unison::Id main_id;
	std::string main_name;
	std::vector<unison::Manifest> manifests;
	std::vector<Got> playlists;
	std::size_t received = 0;
	bool keep = true;
	std::vector<unison::Id> gone;
	std::vector<unison::net::ClientEnded> ended;
	std::string order;
	std::function<void()> on_established;
	std::function<void(const Got&)> on_playlist;

	Follower(MainQueue& queue, unison::net::Reactor& reactor, unison::net::ClientConfig config = {});
	~Follower();
	void connect(std::uint16_t port, std::optional<unison::Id> expected = std::nullopt);
	void connect_to(const char* address, std::uint16_t port);
	void disconnect();
	void destroy();
	bool order_is_sane() const;
	const Got* find(const unison::Id& id) const;
};

void warm_up();
sockaddr_in loopback(std::uint16_t port);
void start_sockets();
std::uint16_t closed_tcp_port();
SOCKET raw_connect(std::uint16_t port);
SOCKET raw_connect_from(std::uint16_t port, const char* source);
void raw_abort(SOCKET socket);
bool raw_send(SOCKET socket, unison::ByteView data);
int raw_read(SOCKET socket, unison::Bytes& into, int timeout_ms);
bool raw_closed_within(SOCKET socket, int timeout_ms, unison::Bytes& received);

struct RawFollower {
	SOCKET socket = INVALID_SOCKET;
	unison::FollowerSession session;
	std::vector<unison::FollowerEvent> events;
	bool closed_by_peer = false;

	RawFollower(std::uint16_t port, const std::string& key = {}, const char* source = nullptr, std::optional<unison::Id> id = std::nullopt);
	~RawFollower();
	RawFollower(const RawFollower&) = delete;
	RawFollower& operator=(const RawFollower&) = delete;
	bool flush();
	bool pump(int timeout_ms);
	bool establish(int timeout_ms);
	void drain(int ms);
};

unison::net::ClientConfig client_config(const std::string& name, const std::string& key = {});
unison::net::ServerConfig server_config(const std::string& key = {});

}

#define LIMIT(seconds) ::harness::Limit limit_guard(__FUNCTION__, seconds)
