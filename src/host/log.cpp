#include "host/pch.h"

#include "host/log.h"
#include "host/settings.h"

namespace unison::log {

std::string printable(const std::string& text) {
	std::string result;
	result.reserve(text.size());
	for (const char c : text) {
		const unsigned char byte = static_cast<unsigned char>(c);
		result += byte < 0x20 || byte == 0x7F ? ' ' : c;
	}
	return result;
}

void line(const std::string& text) {
	console::print(("Unison: " + printable(text)).c_str());
}

bool detail_enabled() {
	return settings::verbose_log();
}

void detail(const std::string& text) {
	if (detail_enabled()) line(text);
}

}
