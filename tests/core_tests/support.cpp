#include "support.h"

#include "core/platform.h"
#include "host/platform_win.h"

#include <stdexcept>

namespace support {

unison::Bytes hex(const std::string& text) {
	unison::Bytes result(text.size() / 2);
	if (!unison::from_hex(text, result)) throw std::runtime_error("bad hex in a test");
	return result;
}

unison::Id id_of(std::uint8_t fill) {
	unison::Id id;
	id.bytes.fill(fill);
	return id;
}

unison::ContentHash hash_of(std::uint8_t fill) {
	unison::ContentHash hash;
	hash.bytes.fill(fill);
	return hash;
}

std::vector<unison::Entry> sample_entries(std::size_t count, std::uint64_t seed) {
	static const char* const artists[] = {"Boards of Canada", "Aphex Twin", "M83", "Quasimoto", "Sigur R\xC3\xB3s", "\xE6\xB5\x8B\xE8\xAF\x95 \xE4\xB9\x90\xE9\x98\x9F"};
	static const char* const albums[] = {"Music Has the Right to Children", "Selected Ambient Works 85-92", "Hurry Up, We're Dreaming", "The Unseen (Disc 1)", "( )", "\xE7\xAC\xAC\xE4\xB8\x80\xE5\xBC\xA0"};
	Random random(seed);
	std::vector<unison::Entry> entries;
	entries.reserve(count);
	std::uint32_t artist = 0;
	std::uint32_t track = 0;
	for (std::size_t i = 0; i < count; ++i) {
		if (random.below(8) == 0) {
			artist = random.below(6);
			track = 0;
		}
		++track;
		unison::Entry entry;
		entry.path = std::string("file://D:\\Music\\") + artists[artist] + "\\" + albums[artist] + "\\" + (track < 10 ? "0" : "") + std::to_string(track) + " - Track " + std::to_string(random.below(100000)) + ".flac";
		entry.subsong = random.below(20) == 0 ? random.below(30) : 0;
		entries.push_back(std::move(entry));
		if (random.below(40) == 0) entries.push_back(entries.back());
	}
	entries.resize(count);
	return entries;
}

std::shared_ptr<const unison::PlaylistContent> content_of(std::vector<unison::Entry> entries) {
	auto content = std::make_shared<unison::PlaylistContent>();
	content->hash = unison::content_hash(unison::windows_platform(), entries);
	content->entries = std::move(entries);
	return content;
}

std::vector<unison::Entry> merged(const std::vector<unison::Entry>& current, const std::vector<unison::Entry>& leader, unison::LocalChanges& local) {
	return unison::merge_with_leader(current, unison::entry_keys(current), leader, unison::entry_keys(leader), local, nullptr);
}

}
