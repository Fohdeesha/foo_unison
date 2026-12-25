#pragma once

#include <cstddef>
#include <functional>
#include <string>

namespace unison::sync_status {

struct Status {
	std::string word;
	std::string sentence;
	bool ordinary = true;
};

Status describe(std::size_t playlist);
void changed();

class Listener {
public:
	explicit Listener(std::function<void()> on_change);
	~Listener();
	Listener(const Listener&) = delete;
	Listener& operator=(const Listener&) = delete;

	void tell() const { m_on_change(); }

private:
	const std::function<void()> m_on_change;
};

}
