#include "test.h"

#include "core/mirror.h"
#include "host/platform_win.h"
#include "support.h"

#include <algorithm>

using namespace unison;

namespace {

MirrorTag sample_tag() {
	MirrorTag tag;
	tag.main_id = support::id_of(1);
	tag.playlist_id = support::id_of(2);
	tag.applied_hash = support::hash_of(3);
	tag.applied_name = "Rock \xE2\x99\xAB";
	return tag;
}

std::vector<Entry> letters(std::string_view text) {
	std::vector<Entry> entries;
	for (char c : text) entries.push_back({std::string("file://") + c, 0});
	return entries;
}

TrackChange planned(const std::vector<Entry>& current, const std::vector<Entry>& wanted) {
	return plan_change(current, entry_keys(current), wanted, entry_keys(wanted));
}

std::vector<Entry> patched(std::vector<Entry> current, const std::vector<Entry>& wanted) {
	const TrackChange change = planned(current, wanted);
	const std::size_t rows = current.size();
	for (std::size_t i = change.removed.size(); i > 0; --i) current.erase(current.begin() + static_cast<std::ptrdiff_t>(change.removed[i - 1]));
	std::size_t next = 0;
	for (const TrackRun& run : inserted_runs(change, rows)) {
		for (std::size_t i = 0; i < run.count; ++i) current.insert(current.begin() + static_cast<std::ptrdiff_t>(run.at + i), wanted[change.inserted[next++]]);
	}
	if (change.order.empty()) return current;
	std::vector<Entry> ordered;
	for (const std::size_t row : change.order) ordered.push_back(current.at(row));
	return ordered;
}

}

TEST(mirror_tag_round_trip_in_every_state) {
	MirrorTag tag = sample_tag();
	CHECK(decode_tag(encode_tag(tag)) == std::optional<MirrorTag>(tag));
	tag.needs_content = true;
	CHECK(decode_tag(encode_tag(tag)) == std::optional<MirrorTag>(tag));
	tag.split_hash = support::hash_of(9);
	CHECK(decode_tag(encode_tag(tag)) == std::optional<MirrorTag>(tag));
	tag.reset = true;
	CHECK(decode_tag(encode_tag(tag)) == std::optional<MirrorTag>(tag));
	tag.reset = false;
	tag.needs_content = false;
	tag.applied_name.clear();
	CHECK(decode_tag(encode_tag(tag)) == std::optional<MirrorTag>(tag));
}

TEST(mirror_tag_refuses_what_it_does_not_know) {
	const Bytes good = encode_tag(sample_tag());
	for (std::size_t keep = 0; keep < good.size(); ++keep) CHECK(!decode_tag(ByteView(good.data(), keep)).has_value());
	Bytes extra = good;
	extra.push_back(0);
	CHECK(!decode_tag(extra).has_value());
	Bytes version = good;
	version[0] = 2;
	CHECK(!decode_tag(version).has_value());
	Bytes flags = good;
	flags.back() = 4;
	CHECK(!decode_tag(flags).has_value());
	MirrorTag no_main = sample_tag();
	no_main.main_id = Id();
	CHECK(!decode_tag(encode_tag(no_main)).has_value());
	MirrorTag no_playlist = sample_tag();
	no_playlist.playlist_id = Id();
	CHECK(!decode_tag(encode_tag(no_playlist)).has_value());
	support::Random random(8);
	for (int round = 0; round < 20000; ++round) {
		Bytes data = random.bytes(random.below(90));
		if (!data.empty() && random.below(2) == 0) data[0] = 1;
		const auto tag = decode_tag(data);
		if (tag) CHECK(decode_tag(encode_tag(*tag)) == tag);
	}
}

TEST(ignore_list_compares_without_regard_to_case) {
	Platform& platform = windows_platform();
	const IgnoreList list(platform, {"Selection", "  Library Viewer Selection  ", "", "\xC3\x9C" "ber"});
	CHECK(list.contains(platform, "Selection"));
	CHECK(list.contains(platform, "selection"));
	CHECK(list.contains(platform, "SELECTION"));
	CHECK(list.contains(platform, "library viewer selection"));
	CHECK(list.contains(platform, "\xC3\xBC" "BER"));
	CHECK(!list.contains(platform, "Selection 2"));
	CHECK(!list.contains(platform, "Select"));
	CHECK(!list.contains(platform, ""));
	const IgnoreList none;
	CHECK(none.empty());
	CHECK(!none.contains(platform, "Selection"));
}

TEST(ignore_list_text_is_split_into_names) {
	const auto names = split_lines("Selection\r\nLibrary Viewer Selection\n\n  Filter Results \r\n");
	CHECK_EQ(names.size(), std::size_t{3});
	if (names.size() == 3) {
		CHECK_EQ(names[0], std::string("Selection"));
		CHECK_EQ(names[1], std::string("Library Viewer Selection"));
		CHECK_EQ(names[2], std::string("Filter Results"));
	}
	CHECK(split_lines("").empty());
	CHECK(split_lines("\r\n\r\n").empty());
}

TEST(local_copy_names_count_up) {
	CHECK_EQ(local_copy_name("Rock", {}), std::string("Rock (local)"));
	CHECK_EQ(local_copy_name("Rock", {"Rock", "Jazz (local)"}), std::string("Rock (local)"));
	CHECK_EQ(local_copy_name("Rock", {"Rock (local)"}), std::string("Rock (local 2)"));
	CHECK_EQ(local_copy_name("Rock", {"Rock (local)", "Rock (local 2)", "Rock (local 3)"}), std::string("Rock (local 4)"));
	CHECK_EQ(local_copy_name("Rock", {"Rock (local 2)"}), std::string("Rock (local)"));
	CHECK_EQ(local_copy_name("", {}), std::string(" (local)"));
}

TEST(change_touches_only_what_differs) {
	const auto check = [](std::string_view from, std::string_view to, std::vector<std::size_t> removed, std::vector<std::size_t> inserted, bool ordered) {
		const auto current = letters(from);
		const auto wanted = letters(to);
		const TrackChange change = planned(current, wanted);
		CHECK(change.removed == removed);
		CHECK(change.inserted == inserted);
		CHECK_EQ(!change.order.empty(), ordered);
		CHECK_EQ(change.none(), from == to);
		CHECK(patched(current, wanted) == wanted);
	};
	check("", "", {}, {}, false);
	check("abc", "abc", {}, {}, false);
	check("", "abc", {}, {0, 1, 2}, false);
	check("abc", "", {0, 1, 2}, {}, false);
	check("abc", "abcde", {}, {3, 4}, false);
	check("abc", "xabc", {}, {0}, false);
	check("abcd", "abxd", {2}, {2}, false);
	check("abcd", "ad", {1, 2}, {}, false);
	check("abcd", "dcba", {}, {}, true);
	check("abcd", "bcda", {}, {}, true);
	check("aaaa", "aa", {2, 3}, {}, false);
	check("aa", "aaaa", {}, {2, 3}, false);
	check("abcdef", "xbcdey", {0, 5}, {0, 5}, false);
	check("abcdef", "abxcdeyf", {}, {2, 6}, false);
	check("abcdef", "facxe", {1, 3}, {3}, true);
}

TEST(change_keeps_every_row_that_stays) {
	support::Random random(17);
	int ordered = 0;
	int many_runs = 0;
	for (int round = 0; round < 6000; ++round) {
		std::string from;
		std::string to;
		const std::uint32_t letters_used = 2 + random.below(24);
		for (std::uint32_t i = random.below(40); i > 0; --i) from += static_cast<char>('a' + random.below(letters_used));
		for (std::uint32_t i = random.below(40); i > 0; --i) to += static_cast<char>('a' + random.below(letters_used));
		const auto current = letters(from);
		const auto wanted = letters(to);
		const TrackChange change = planned(current, wanted);
		CHECK(patched(current, wanted) == wanted);
		std::size_t common = 0;
		for (char letter = 'a'; letter <= 'z'; ++letter) common += static_cast<std::size_t>((std::min)(std::count(from.begin(), from.end(), letter), std::count(to.begin(), to.end(), letter)));
		CHECK_EQ(change.removed.size(), current.size() - common);
		CHECK_EQ(change.inserted.size(), wanted.size() - common);
		if (!change.order.empty()) ++ordered;
		if (change.order.empty() && inserted_runs(change, current.size()).size() > 1) ++many_runs;
	}
	CHECK(ordered > 1000);
	CHECK(many_runs > 20);
}

TEST(change_puts_many_scattered_tracks_in_with_one_insertion) {
	std::vector<Entry> current;
	std::vector<Entry> wanted;
	for (int i = 0; i < 200; ++i) {
		const Entry entry{"file://kept " + std::to_string(i), 0};
		current.push_back(entry);
		wanted.push_back(entry);
		if (i % 10 == 0) wanted.push_back(Entry{"file://new " + std::to_string(i), 0});
	}
	const TrackChange change = planned(current, wanted);
	CHECK(change.removed.empty());
	CHECK_EQ(change.inserted.size(), std::size_t{20});
	CHECK_EQ(inserted_runs(change, current.size()).size(), std::size_t{1});
	CHECK(patched(current, wanted) == wanted);
}

TEST(deletion_question_at_its_edges) {
	CHECK(!deletions_need_a_question(0, 0));
	CHECK(!deletions_need_a_question(0, 100));
	CHECK(!deletions_need_a_question(4, 100));
	CHECK(deletions_need_a_question(5, 100));
	CHECK(deletions_need_a_question(5, 1000000));
	CHECK(!deletions_need_a_question(4, 16));
	CHECK(deletions_need_a_question(4, 15));
	CHECK(!deletions_need_a_question(1, 4));
	CHECK(deletions_need_a_question(1, 3));
	CHECK(!deletions_need_a_question(2, 8));
	CHECK(deletions_need_a_question(2, 7));
	CHECK(!deletions_need_a_question(3, 12));
	CHECK(deletions_need_a_question(3, 11));
	CHECK(deletions_need_a_question(1, 1));
	CHECK(deletions_need_a_question(28, 112));
}
