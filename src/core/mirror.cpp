#include "core/mirror.h"

#include <algorithm>

namespace unison {

namespace {

constexpr std::uint8_t kTagVersion = 1;
constexpr std::uint8_t kTagNeedsContent = 1;
constexpr std::uint8_t kTagHasSplit = 2;
constexpr std::size_t kDeletionCountThreshold = 5;

std::string_view trimmed(std::string_view text) {
	const auto blank = [](char c) { return c == ' ' || c == '\t' || c == '\r' || c == '\n'; };
	while (!text.empty() && blank(text.front())) text.remove_prefix(1);
	while (!text.empty() && blank(text.back())) text.remove_suffix(1);
	return text;
}

}

Bytes encode_tag(const MirrorTag& tag) {
	ByteWriter writer;
	writer.u8(kTagVersion);
	writer.raw(tag.main_id.view());
	writer.raw(tag.playlist_id.view());
	writer.raw(tag.applied_hash.view());
	const std::string_view name = std::string_view(tag.applied_name).substr(0, kMaxNameBytes);
	writer.u16(static_cast<std::uint16_t>(name.size()));
	writer.text(name);
	std::uint8_t flags = 0;
	if (tag.needs_content) flags |= kTagNeedsContent;
	if (tag.split_hash) flags |= kTagHasSplit;
	writer.u8(flags);
	if (tag.split_hash) writer.raw(tag.split_hash->view());
	return writer.take();
}

std::optional<MirrorTag> decode_tag(ByteView data) {
	ByteReader reader(data);
	std::uint8_t version = 0;
	MirrorTag tag;
	std::uint16_t name_size = 0;
	std::uint8_t flags = 0;
	if (!reader.u8(version) || version != kTagVersion) return std::nullopt;
	if (!reader.fill(tag.main_id.bytes) || !reader.fill(tag.playlist_id.bytes) || !reader.fill(tag.applied_hash.bytes)) return std::nullopt;
	if (!reader.u16(name_size) || name_size > kMaxNameBytes || !reader.text(name_size, tag.applied_name) || !reader.u8(flags)) return std::nullopt;
	if ((flags & ~(kTagNeedsContent | kTagHasSplit)) != 0) return std::nullopt;
	tag.needs_content = (flags & kTagNeedsContent) != 0;
	if (flags & kTagHasSplit) {
		ContentHash split;
		if (!reader.fill(split.bytes)) return std::nullopt;
		tag.split_hash = split;
	}
	if (!reader.at_end() || tag.main_id.is_zero() || tag.playlist_id.is_zero()) return std::nullopt;
	return tag;
}

IgnoreList::IgnoreList(Platform& platform, const std::vector<std::string>& names) {
	for (const std::string& name : names) {
		const std::string_view clean = trimmed(name);
		if (!clean.empty()) m_folded.push_back(platform.fold_case(clean));
	}
	std::sort(m_folded.begin(), m_folded.end());
	m_folded.erase(std::unique(m_folded.begin(), m_folded.end()), m_folded.end());
}

bool IgnoreList::contains(Platform& platform, std::string_view name) const {
	if (m_folded.empty()) return false;
	return std::binary_search(m_folded.begin(), m_folded.end(), platform.fold_case(trimmed(name)));
}

std::vector<std::string> split_lines(std::string_view text) {
	std::vector<std::string> lines;
	std::size_t position = 0;
	while (position <= text.size()) {
		std::size_t end = text.find('\n', position);
		if (end == std::string_view::npos) end = text.size();
		const std::string_view line = trimmed(text.substr(position, end - position));
		if (!line.empty()) lines.emplace_back(line);
		position = end + 1;
	}
	return lines;
}

std::string local_copy_name(std::string_view base, const std::vector<std::string>& taken) {
	const auto is_taken = [&taken](const std::string& name) { return std::find(taken.begin(), taken.end(), name) != taken.end(); };
	std::string candidate = std::string(base) + " (local)";
	for (std::size_t number = 2; is_taken(candidate); ++number) {
		candidate = std::string(base) + " (local " + std::to_string(number) + ")";
	}
	return candidate;
}

ContentDifference difference(std::span<const Entry> current, std::span<const Entry> wanted) {
	const std::size_t shortest = (std::min)(current.size(), wanted.size());
	std::size_t head = 0;
	while (head < shortest && current[head] == wanted[head]) ++head;
	std::size_t tail = 0;
	while (tail < shortest - head && current[current.size() - 1 - tail] == wanted[wanted.size() - 1 - tail]) ++tail;
	ContentDifference result;
	result.first = head;
	result.removed = current.size() - head - tail;
	result.inserted = wanted.size() - head - tail;
	return result;
}

bool deletions_need_a_question(std::size_t missing, std::size_t mirrors) {
	if (missing == 0) return false;
	return missing >= kDeletionCountThreshold || missing * 4 > mirrors;
}

}
