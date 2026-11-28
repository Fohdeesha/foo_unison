#pragma once

#include "core/model.h"
#include "core/platform.h"
#include "core/session.h"
#include "net/reactor.h"

#include <functional>
#include <memory>
#include <optional>
#include <string>
#include <vector>

namespace unison::net {

inline constexpr const char* kNoAnswer = "no answer";

struct ClientEnded {
	CloseReason reason = CloseReason::none;
	std::string why;
	bool was_established = false;
};

struct ClientEvents {
	std::function<void(Id main_id, std::string name, bool key_required, std::string address)> established;
	std::function<void(Manifest manifest)> manifest;
	std::function<void(Id playlist, ContentHash hash, std::vector<Entry> entries)> playlist;
	std::function<void(Id playlist)> gone;
	std::function<void(ClientEnded ended)> ended;
};

struct ClientConfig {
	Identity identity;
	SessionTimings timings;
	std::uint64_t connect_timeout_ms = 5000;
	std::size_t reads_per_event = 16;
};

class Client {
public:
	Client(Reactor& reactor, Platform& platform, ClientConfig config, ClientEvents events);
	~Client();
	Client(const Client&) = delete;
	Client& operator=(const Client&) = delete;

	void connect(const sockaddr_in& address, std::optional<Id> expected_main);
	void request(const Id& playlist);
	void disconnect();

private:
	class Core;

	Reactor& m_reactor;
	Alive m_alive = make_alive();
	std::shared_ptr<std::atomic<std::uint64_t>> m_attempt = std::make_shared<std::atomic<std::uint64_t>>(0);
	std::shared_ptr<Core> m_core;
};

}
