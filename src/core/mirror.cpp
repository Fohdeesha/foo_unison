#include "core/mirror.h"

#include <algorithm>
#include <unordered_map>

namespace unison {

namespace {

constexpr std::uint8_t kTagVersion = 1;
constexpr std::uint8_t kTagVersionLocal = 2;
constexpr std::uint8_t kTagVersionAnchored = 3;
constexpr std::uint8_t kKeptOutMerged = 1;
constexpr std::uint8_t kTagOwnOrder = 1;
constexpr std::uint8_t kTagHasShown = 2;
constexpr std::uint8_t kTagRefresh = 4;
constexpr std::uint8_t kTagReset = 8;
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
	const bool extended = !tag.local.empty() || tag.shown_hash.has_value() || tag.refresh || tag.reset;
	const bool anchored = std::any_of(tag.local.kept_out.begin(), tag.local.kept_out.end(), [](const KeptOut& item) { return item.after != 0 || item.merged; });
	writer.u8(anchored ? kTagVersionAnchored : extended ? kTagVersionLocal : kTagVersion);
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
	if (!extended) return writer.take();
	std::uint8_t more = 0;
	if (tag.local.own_order) more |= kTagOwnOrder;
	if (tag.shown_hash) more |= kTagHasShown;
	if (tag.refresh) more |= kTagRefresh;
	if (tag.reset) more |= kTagReset;
	writer.u8(more);
	if (tag.shown_hash) writer.raw(tag.shown_hash->view());
	writer.u32(static_cast<std::uint32_t>(tag.local.kept_out.size()));
	for (const KeptOut& item : tag.local.kept_out) {
		writer.u64(item.key);
		if (!anchored) continue;
		writer.u64(item.after);
		writer.u8(item.merged ? kKeptOutMerged : 0);
	}
	writer.u32(static_cast<std::uint32_t>(tag.local.kept_in.size()));
	for (const KeptIn& item : tag.local.kept_in) {
		writer.u64(item.key);
		writer.u64(item.after);
	}
	return writer.take();
}

std::optional<MirrorTag> decode_tag(ByteView data) {
	ByteReader reader(data);
	std::uint8_t version = 0;
	MirrorTag tag;
	std::uint16_t name_size = 0;
	std::uint8_t flags = 0;
	if (!reader.u8(version) || version < kTagVersion || version > kTagVersionAnchored) return std::nullopt;
	if (!reader.fill(tag.main_id.bytes) || !reader.fill(tag.playlist_id.bytes) || !reader.fill(tag.applied_hash.bytes)) return std::nullopt;
	if (!reader.u16(name_size) || name_size > kMaxNameBytes || !reader.text(name_size, tag.applied_name) || !reader.u8(flags)) return std::nullopt;
	if ((flags & ~(kTagNeedsContent | kTagHasSplit)) != 0) return std::nullopt;
	tag.needs_content = (flags & kTagNeedsContent) != 0;
	if (flags & kTagHasSplit) {
		ContentHash split;
		if (!reader.fill(split.bytes)) return std::nullopt;
		tag.split_hash = split;
	}
	if (version >= kTagVersionLocal) {
		const bool anchored = version == kTagVersionAnchored;
		std::uint8_t more = 0;
		if (!reader.u8(more) || (more & ~(kTagOwnOrder | kTagHasShown | kTagRefresh | kTagReset)) != 0) return std::nullopt;
		tag.local.own_order = (more & kTagOwnOrder) != 0;
		tag.refresh = (more & kTagRefresh) != 0;
		tag.reset = (more & kTagReset) != 0;
		if (more & kTagHasShown) {
			ContentHash shown;
			if (!reader.fill(shown.bytes)) return std::nullopt;
			tag.shown_hash = shown;
		}
		std::uint32_t out_count = 0;
		if (!reader.u32(out_count) || out_count > kMaxPlaylistEntries || out_count > reader.remaining() / (anchored ? 17 : 8)) return std::nullopt;
		tag.local.kept_out.resize(out_count);
		for (KeptOut& item : tag.local.kept_out) {
			if (!reader.u64(item.key)) return std::nullopt;
			if (!anchored) continue;
			std::uint8_t out_flags = 0;
			if (!reader.u64(item.after) || !reader.u8(out_flags) || (out_flags & ~kKeptOutMerged) != 0) return std::nullopt;
			item.merged = (out_flags & kKeptOutMerged) != 0;
		}
		std::uint32_t in_count = 0;
		if (!reader.u32(in_count) || in_count > kMaxPlaylistEntries || in_count > reader.remaining() / 16) return std::nullopt;
		tag.local.kept_in.resize(in_count);
		for (KeptIn& item : tag.local.kept_in) {
			if (!reader.u64(item.key) || !reader.u64(item.after)) return std::nullopt;
		}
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

TrackChange plan_change(std::span<const Entry> current, std::span<const std::uint64_t> current_keys, std::span<const Entry> wanted, std::span<const std::uint64_t> wanted_keys) {
	const std::size_t shortest = (std::min)(current.size(), wanted.size());
	std::size_t head = 0;
	while (head < shortest && current[head] == wanted[head]) ++head;
	std::size_t tail = 0;
	while (tail < shortest - head && current[current.size() - 1 - tail] == wanted[wanted.size() - 1 - tail]) ++tail;
	const std::size_t current_end = current.size() - tail;
	const std::size_t wanted_end = wanted.size() - tail;

	TrackChange change;
	std::vector<std::size_t> source(wanted_end - head, SIZE_MAX);
	std::vector<char> stays(current_end - head, 0);
	if (head < current_end && head < wanted_end) {
		std::unordered_map<std::uint64_t, std::size_t> first;
		std::vector<std::size_t> next(current_end - head, SIZE_MAX);
		first.reserve(current_end - head);
		for (std::size_t row = current_end; row > head; --row) {
			const auto [found, added] = first.try_emplace(current_keys[row - 1], row - 1);
			if (added) continue;
			next[row - 1 - head] = found->second;
			found->second = row - 1;
		}
		for (std::size_t place = head; place < wanted_end; ++place) {
			const auto found = first.find(wanted_keys[place]);
			if (found == first.end() || found->second == SIZE_MAX) continue;
			const std::size_t row = found->second;
			if (!(current[row] == wanted[place])) continue;
			found->second = next[row - head];
			source[place - head] = row;
			stays[row - head] = 1;
		}
	}
	std::vector<std::size_t> left_before(current_end - head, 0);
	std::size_t gone = 0;
	for (std::size_t row = head; row < current_end; ++row) {
		left_before[row - head] = row - gone;
		if (stays[row - head]) continue;
		change.removed.push_back(row);
		++gone;
	}
	bool moved = false;
	std::size_t last = 0;
	std::size_t runs = 0;
	for (std::size_t place = head; place < wanted_end; ++place) {
		const std::size_t row = source[place - head];
		if (row == SIZE_MAX) {
			if (change.inserted.empty() || change.inserted.back() + 1 != place) ++runs;
			change.inserted.push_back(place);
			continue;
		}
		if (row < last) moved = true;
		last = row;
	}
	if (!moved && runs <= kMostInsertedRuns) return change;
	const std::size_t rows = current.size() - gone;
	std::size_t added = 0;
	change.order.reserve(wanted.size());
	for (std::size_t place = 0; place < wanted.size(); ++place) {
		if (place < head) change.order.push_back(place);
		else if (place >= wanted_end) change.order.push_back(rows - (wanted.size() - place));
		else if (source[place - head] == SIZE_MAX) change.order.push_back(rows + added++);
		else change.order.push_back(left_before[source[place - head] - head]);
	}
	return change;
}

std::vector<TrackRun> inserted_runs(const TrackChange& change, std::size_t rows_before) {
	std::vector<TrackRun> runs;
	if (change.inserted.empty()) return runs;
	if (!change.order.empty()) {
		runs.push_back(TrackRun{rows_before - change.removed.size(), change.inserted.size()});
		return runs;
	}
	for (const std::size_t place : change.inserted) {
		if (!runs.empty() && runs.back().at + runs.back().count == place) ++runs.back().count;
		else runs.push_back(TrackRun{place, 1});
	}
	return runs;
}

bool deletions_need_a_question(std::size_t missing, std::size_t mirrors) {
	if (missing == 0) return false;
	return missing >= kDeletionCountThreshold || missing * 4 > mirrors;
}

}
