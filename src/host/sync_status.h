#pragma once

#include <cstddef>
#include <string>

namespace unison::sync_status {

struct Status {
	std::string word;
	std::string symbol;
	std::string sentence;
};

Status describe(std::size_t playlist);
bool symbols();
unsigned revision();
void changed();

}
