#pragma once

#include <string>

namespace unison::log {

std::string printable(const std::string& text);
void line(const std::string& text);
void detail(const std::string& text);
bool detail_enabled();

}
