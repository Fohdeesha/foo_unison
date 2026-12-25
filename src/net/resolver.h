#pragma once

#include "net/reactor.h"

#include <cstdint>
#include <functional>
#include <memory>
#include <optional>
#include <string>

namespace unison::net {

inline constexpr std::uint32_t kLookupTimeoutMs = 10000;

struct Target {
	std::string host;
	std::uint16_t port = 0;
	std::optional<sockaddr_in> address;
};

std::optional<Target> read_target(const std::string& text, std::uint16_t default_port);
bool names_supported();

class Resolver {
public:
	using Done = std::function<void(std::optional<sockaddr_in> address, std::string error)>;

	explicit Resolver(Reactor& reactor);
	~Resolver();
	Resolver(const Resolver&) = delete;
	Resolver& operator=(const Resolver&) = delete;

	void lookup(const std::string& host, std::uint16_t port, Done done);
	void cancel();

private:
	class Core;

	Reactor& m_reactor;
	Alive m_alive = make_alive();
	std::shared_ptr<Core> m_core;
};

}
