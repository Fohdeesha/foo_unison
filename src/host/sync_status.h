#pragma once

#include <cstddef>
#include <string>

namespace unison::sync_status {

struct Status {
	std::string word;
	std::string sentence;
};

Status describe(std::size_t playlist);
unsigned revision();
void changed();

}
