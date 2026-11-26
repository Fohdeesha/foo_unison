#include "host/pch.h"

#include "host/log.h"
#include "host/settings.h"

namespace unison::log {

void line(const std::string& text) {
	console::print(("Unison: " + text).c_str());
}

bool detail_enabled() {
	return settings::verbose_log();
}

void detail(const std::string& text) {
	if (detail_enabled()) line(text);
}

}
