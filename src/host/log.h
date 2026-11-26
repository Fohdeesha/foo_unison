#pragma once

#include <string>

namespace unison::log {

void line(const std::string& text);
void detail(const std::string& text);
bool detail_enabled();

}
