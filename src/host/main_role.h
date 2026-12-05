#pragma once

#include "core/main_engine.h"

#include <cstddef>
#include <optional>
#include <string>

namespace unison::main_role {

void start();
void stop();
bool running();
std::string status_text();
std::optional<ShareStatus> share_status(std::size_t index);
std::string serving_problem();

}
