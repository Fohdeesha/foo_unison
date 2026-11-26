#pragma once

#include <string>

namespace unison::main_role {

void start();
void stop();
bool running();
std::string status_text();

}
