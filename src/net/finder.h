#pragma once

#include "core/model.h"
#include "core/platform.h"
#include "net/reactor.h"

#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace unison::net {

struct FoundMain {
	Id id;
	std::string name;
	std::string address;
	sockaddr_in endpoint = {};
	bool key_required = false;
};

std::vector<std::string> local_addresses();

class Finder {
public:
	using Done = std::function<void(std::vector<FoundMain> found, std::string error)>;

	Finder(Reactor& reactor, Platform& platform);
	~Finder();
	Finder(const Finder&) = delete;
	Finder& operator=(const Finder&) = delete;

	void query(std::uint16_t udp_port, Done done, std::uint64_t collect_ms = 1500, std::vector<std::string> extra_targets = {});

private:
	class Core;

	Reactor& m_reactor;
	Alive m_alive = make_alive();
	std::shared_ptr<Core> m_core;
};

}
