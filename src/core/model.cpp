#include "core/model.h"

namespace unison {

std::string to_hex(ByteView bytes) {
	static const char digits[] = "0123456789abcdef";
	std::string text;
	text.reserve(bytes.size() * 2);
	for (std::uint8_t byte : bytes) {
		text += digits[byte >> 4];
		text += digits[byte & 15];
	}
	return text;
}

bool store_as_saved(std::span<Entry> entries) {
	bool changed = false;
	for (Entry& entry : entries) {
		for (char& c : entry.path) {
			if (static_cast<unsigned char>(c) >= 0x20) continue;
			c = '_';
			changed = true;
		}
	}
	return changed;
}

namespace {

int hex_value(char c) {
	if (c >= '0' && c <= '9') return c - '0';
	if (c >= 'a' && c <= 'f') return c - 'a' + 10;
	if (c >= 'A' && c <= 'F') return c - 'A' + 10;
	return -1;
}

}

bool from_hex(std::string_view text, std::span<std::uint8_t> out) {
	if (text.size() != out.size() * 2) return false;
	for (std::size_t i = 0; i < out.size(); ++i) {
		const int high = hex_value(text[2 * i]);
		const int low = hex_value(text[2 * i + 1]);
		if (high < 0 || low < 0) return false;
		out[i] = static_cast<std::uint8_t>(high * 16 + low);
	}
	return true;
}

}
