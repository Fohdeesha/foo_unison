#include "test.h"

#include "core/mirror.h"
#include "host/platform_win.h"
#include "support.h"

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

std::vector<Entry> patched(std::vector<Entry> current, const std::vector<Entry>& wanted) {
	const ContentDifference d = difference(current, wanted);
	current.erase(current.begin() + static_cast<std::ptrdiff_t>(d.first), current.begin() + static_cast<std::ptrdiff_t>(d.first + d.removed));
	current.insert(current.begin() + static_cast<std::ptrdiff_t>(d.first), wanted.begin() + static_cast<std::ptrdiff_t>(d.first), wanted.begin() + static_cast<std::ptrdiff_t>(d.first + d.inserted));
	return current;
}

}

TEST(mirror_tag_round_trip_in_every_state) {
	MirrorTag tag = sample_tag();
	CHECK(decode_tag(encode_tag(tag)) == std::optional<MirrorTag>(tag));
	tag.needs_content = true;
	CHECK(decode_tag(encode_tag(tag)) == std::optional<MirrorTag>(tag));
	tag.split_hash = support::hash_of(9);
	CHECK(decode_tag(encode_tag(tag)) == std::optional<MirrorTag>(tag));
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

TEST(difference_keeps_the_common_head_and_tail) {
	const auto check = [](std::string_view from, std::string_view to, std::size_t first, std::size_t removed, std::size_t inserted) {
		const auto current = letters(from);
		const auto wanted = letters(to);
		const ContentDifference d = difference(current, wanted);
		CHECK_EQ(d.first, first);
		CHECK_EQ(d.removed, removed);
		CHECK_EQ(d.inserted, inserted);
		CHECK(patched(current, wanted) == wanted);
	};
	check("", "", 0, 0, 0);
	check("abc", "abc", 3, 0, 0);
	check("", "abc", 0, 0, 3);
	check("abc", "", 0, 3, 0);
	check("abc", "abcde", 3, 0, 2);
	check("abc", "xabc", 0, 0, 1);
	check("abcd", "abxd", 2, 1, 1);
	check("abcd", "ad", 1, 2, 0);
	check("abcd", "dcba", 0, 4, 4);
	check("aaaa", "aa", 2, 2, 0);
	check("aa", "aaaa", 2, 0, 2);
	check("abab", "ab", 2, 2, 0);
	check("abcabc", "abc", 3, 3, 0);
}

TEST(difference_always_patches_to_the_wanted_list) {
	support::Random random(17);
	for (int round = 0; round < 3000; ++round) {
		std::string from;
		std::string to;
		for (std::uint32_t i = random.below(12); i > 0; --i) from += static_cast<char>('a' + random.below(3));
		for (std::uint32_t i = random.below(12); i > 0; --i) to += static_cast<char>('a' + random.below(3));
		const auto current = letters(from);
		const auto wanted = letters(to);
		const ContentDifference d = difference(current, wanted);
		CHECK(d.first + d.removed <= current.size());
		CHECK(d.first + d.inserted <= wanted.size());
		CHECK(patched(current, wanted) == wanted);
	}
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
