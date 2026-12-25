#pragma once

#include <string>

namespace unison {

bool ask(HWND parent, const std::string& question);
void set_text(HWND dialog, int control, const std::string& text);

}
