#pragma once

#include <string>

namespace unison::roles {

void start();
void stop();
void settings_changed();
void followed_main_learned();
std::string status_text();

}
