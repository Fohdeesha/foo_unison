#pragma once

#include <string>

namespace unison::autosave {

void start();
void stop();
void settings_changed();
void note_change();
void keep_settings();
void save_soon();

bool applies_to_this_foobar2000();
std::string status_text();

}
