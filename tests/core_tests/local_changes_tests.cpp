#include "test.h"

#include "core/local_changes.h"
#include "core/mirror.h"

#include <string>
#include <vector>

using namespace unison;

namespace {

Entry track(const std::string& name) {
	return Entry{"file://D:\\Music\\" + name + ".flac", 0};
}

std::vector<Entry> tracks(std::initializer_list<const char*> names) {
	std::vector<Entry> result;
	for (const char* name : names) result.push_back(track(name));
	return result;
}

std::uint64_t key(const char* name) {
	return entry_key(track(name));
}

std::vector<std::uint64_t> keys(std::initializer_list<const char*> names) {
	return entry_keys(tracks(names));
}

std::string spelled(const std::vector<Entry>& entries) {
	std::string text;
	for (const Entry& entry : entries) {
		const std::size_t start = entry.path.rfind('\\') + 1;
		text += (text.empty() ? "" : " ") + entry.path.substr(start, entry.path.size() - start - 5);
	}
	return text;
}

LocalChanges after_edit(std::initializer_list<const char*> shown, std::initializer_list<const char*> now) {
	LocalChanges local;
	absorb(local, compare_with_shown(keys(shown), keys(now)), keys(now));
	return local;
}

}

TEST(entry_keys_tell_tracks_and_subsongs_apart) {
	CHECK(entry_key(track("a")) == entry_key(track("a")));
	CHECK(entry_key(track("a")) != entry_key(track("b")));
	CHECK(entry_key(Entry{"file://x.cue", 1}) != entry_key(Entry{"file://x.cue", 2}));
	CHECK(entry_key(Entry{"", 0}) != 0);
}

TEST(a_local_edit_is_seen_as_a_reorder_a_removal_or_an_addition) {
	const LocalEdit same = compare_with_shown(keys({"a", "b", "c"}), keys({"a", "b", "c"}));
	CHECK(!same.any());
	const LocalEdit moved = compare_with_shown(keys({"a", "b", "c"}), keys({"c", "a", "b"}));
	CHECK(moved.reordered);
	CHECK(moved.removed.empty() && moved.added.empty());
	const LocalEdit removed = compare_with_shown(keys({"a", "b", "c"}), keys({"a", "c"}));
	CHECK(!removed.reordered);
	CHECK(removed.removed == std::vector<std::uint64_t>{key("b")});
	CHECK(removed.added.empty());
	const LocalEdit added = compare_with_shown(keys({"a", "b"}), keys({"a", "x", "b"}));
	CHECK(!added.reordered);
	CHECK(added.added == std::vector<std::uint64_t>{key("x")});
	const LocalEdit both = compare_with_shown(keys({"a", "b", "c"}), keys({"x", "a", "c"}));
	CHECK(!both.reordered);
	CHECK(both.removed.size() == 1 && both.added.size() == 1);
	const LocalEdit all = compare_with_shown(keys({"a", "b", "c"}), keys({"c", "x", "a"}));
	CHECK(all.reordered);
	const LocalEdit doubled = compare_with_shown(keys({"a", "b"}), keys({"a", "b", "a"}));
	CHECK(!doubled.reordered);
	CHECK(doubled.added == std::vector<std::uint64_t>{key("a")});
}

TEST(the_rules_decide_which_local_edits_are_kept) {
	LocalEdit moved;
	moved.reordered = true;
	LocalEdit removed;
	removed.removed = {1};
	LocalEdit added;
	added.added = {1};
	CHECK(allowed(moved, LocalRules{true, false, false}));
	CHECK(!allowed(moved, LocalRules{false, true, true}));
	CHECK(allowed(removed, LocalRules{false, true, false}));
	CHECK(!allowed(removed, LocalRules{true, false, true}));
	CHECK(allowed(added, LocalRules{false, false, true}));
	CHECK(!allowed(added, LocalRules{true, true, false}));
	LocalEdit mixed = removed;
	mixed.added = {2};
	CHECK(!allowed(mixed, LocalRules{true, true, false}));
	CHECK(allowed(mixed, LocalRules{false, true, true}));
}

TEST(absorbing_an_edit_records_what_stays_out_and_in) {
	const LocalChanges removed = after_edit({"a", "b", "c"}, {"a", "c"});
	CHECK(!removed.own_order);
	CHECK(removed.kept_out == std::vector<std::uint64_t>{key("b")});
	CHECK(removed.kept_in.empty());
	const LocalChanges added = after_edit({"a", "b"}, {"a", "x", "y", "b"});
	const std::vector<KeptIn> placed = {KeptIn{key("x"), key("a")}, KeptIn{key("y"), key("a")}};
	CHECK(added.kept_in == placed);
	const LocalChanges first = after_edit({"a", "b"}, {"x", "a", "b"});
	const std::vector<KeptIn> at_top = {KeptIn{key("x"), 0}};
	CHECK(first.kept_in == at_top);
	const LocalChanges moved = after_edit({"a", "b", "c"}, {"b", "a", "c"});
	CHECK(moved.own_order);
	LocalChanges local = after_edit({"a", "b", "c"}, {"a", "c"});
	absorb(local, compare_with_shown(keys({"a", "c"}), keys({"a", "b", "c"})), keys({"a", "b", "c"}));
	CHECK(local.empty());
	LocalChanges own = after_edit({"a", "b"}, {"a", "x", "b"});
	absorb(own, compare_with_shown(keys({"a", "x", "b"}), keys({"a", "b"})), keys({"a", "b"}));
	CHECK(own.empty());
}

TEST(without_local_changes_the_leader_is_copied_exactly) {
	LocalChanges local;
	const std::vector<Entry> result = merge_with_leader(tracks({"a", "b"}), tracks({"c", "a", "d"}), local);
	CHECK_EQ(spelled(result), std::string("c a d"));
	CHECK(local.empty());
}

TEST(a_removed_track_stays_out_while_the_leader_changes) {
	LocalChanges local = after_edit({"a", "b", "c"}, {"a", "c"});
	const std::vector<Entry> result = merge_with_leader(tracks({"a", "c"}), tracks({"a", "b", "c", "d"}), local);
	CHECK_EQ(spelled(result), std::string("a c d"));
	CHECK(local.kept_out == std::vector<std::uint64_t>{key("b")});
	const std::vector<Entry> later = merge_with_leader(result, tracks({"a", "c", "d"}), local);
	CHECK_EQ(spelled(later), std::string("a c d"));
	CHECK(local.kept_out.empty());
	const std::vector<Entry> back = merge_with_leader(later, tracks({"a", "b", "c", "d"}), local);
	CHECK_EQ(spelled(back), std::string("a b c d"));
}

TEST(an_added_track_stays_next_to_its_neighbour_in_the_leaders_order) {
	LocalChanges local = after_edit({"a", "b", "c"}, {"a", "x", "b", "c"});
	const std::vector<Entry> result = merge_with_leader(tracks({"a", "x", "b", "c"}), tracks({"c", "b", "a", "d"}), local);
	CHECK_EQ(spelled(result), std::string("c b a x d"));
	const std::vector<Entry> anchor_gone = merge_with_leader(result, tracks({"c", "b", "d"}), local);
	CHECK_EQ(spelled(anchor_gone), std::string("c b d x"));
	LocalChanges top = after_edit({"a", "b"}, {"x", "a", "b"});
	const std::vector<Entry> first = merge_with_leader(tracks({"x", "a", "b"}), tracks({"z", "a", "b"}), top);
	CHECK_EQ(spelled(first), std::string("x z a b"));
}

TEST(a_track_added_here_and_on_the_leader_is_there_once) {
	LocalChanges local = after_edit({"a", "b"}, {"a", "x", "b"});
	const std::vector<Entry> result = merge_with_leader(tracks({"a", "x", "b"}), tracks({"a", "b", "x"}), local);
	CHECK_EQ(spelled(result), std::string("a b x"));
	CHECK(local.kept_in.empty());
}

TEST(an_own_order_is_kept_while_tracks_come_and_go) {
	LocalChanges local = after_edit({"a", "b", "c", "d"}, {"d", "c", "b", "a"});
	CHECK(local.own_order);
	const std::vector<Entry> reordered_on_leader = merge_with_leader(tracks({"d", "c", "b", "a"}), tracks({"b", "a", "d", "c"}), local);
	CHECK_EQ(spelled(reordered_on_leader), std::string("d c b a"));
	const std::vector<Entry> added_on_leader = merge_with_leader(tracks({"d", "c", "b", "a"}), tracks({"a", "b", "n", "c", "d"}), local);
	CHECK_EQ(spelled(added_on_leader), std::string("d c b n a"));
	const std::vector<Entry> first_on_leader = merge_with_leader(tracks({"d", "c", "b", "a"}), tracks({"f", "a", "b", "c", "d"}), local);
	CHECK_EQ(spelled(first_on_leader), std::string("f d c b a"));
	const std::vector<Entry> removed_on_leader = merge_with_leader(tracks({"d", "c", "b", "a"}), tracks({"a", "c", "d"}), local);
	CHECK_EQ(spelled(removed_on_leader), std::string("d c a"));
}

TEST(an_own_order_with_removed_and_added_tracks_survives_a_leader_update) {
	LocalChanges local = after_edit({"a", "b", "c", "d"}, {"x", "d", "a", "c"});
	CHECK(local.own_order);
	CHECK(local.kept_out == std::vector<std::uint64_t>{key("b")});
	CHECK(local.kept_in.size() == 1);
	const std::vector<Entry> result = merge_with_leader(tracks({"x", "d", "a", "c"}), tracks({"a", "b", "c", "d", "e"}), local);
	CHECK_EQ(spelled(result), std::string("x d e a c"));
}

TEST(tags_carry_local_changes_and_plain_mirrors_keep_the_old_format) {
	MirrorTag plain;
	plain.main_id.bytes[0] = 1;
	plain.playlist_id.bytes[0] = 2;
	plain.applied_name = "Rock";
	const Bytes old_format = encode_tag(plain);
	CHECK_EQ(static_cast<int>(old_format[0]), 1);
	CHECK(decode_tag(old_format) == plain);
	MirrorTag local = plain;
	local.local = after_edit({"a", "b", "c"}, {"x", "c", "a"});
	local.shown_hash = ContentHash();
	local.shown_hash->bytes[3] = 9;
	local.refresh = true;
	const Bytes new_format = encode_tag(local);
	CHECK_EQ(static_cast<int>(new_format[0]), 2);
	const auto back = decode_tag(new_format);
	CHECK(back.has_value());
	if (back) CHECK(*back == local);
	Bytes cut = new_format;
	cut.pop_back();
	CHECK(!decode_tag(cut).has_value());
	Bytes extra = new_format;
	extra.push_back(0);
	CHECK(!decode_tag(extra).has_value());
}
