#include "test.h"

#include "core/local_changes.h"
#include "core/mirror.h"
#include "support.h"

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <set>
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

void edit(LocalChanges& local, std::initializer_list<const char*> shown, std::initializer_list<const char*> now) {
	absorb(local, compare_with_shown(keys(shown), keys(now), local), keys(shown), keys(now));
}

LocalChanges after_edit(std::initializer_list<const char*> shown, std::initializer_list<const char*> now) {
	LocalChanges local;
	edit(local, shown, now);
	return local;
}

class PersonAndLeader {
public:
	explicit PersonAndLeader(std::uint64_t seed) : m_random(seed) {
		for (std::uint32_t i = m_random.below(7); i > 0; --i) m_leader.push_back(new_name());
		for (const std::string& name : m_leader) m_rows.push_back(Row{name, false, {}});
	}

	bool turn() {
		switch (m_random.below(7)) {
		case 0: return person_adds(new_name());
		case 1: case 2: return m_rows.empty() || person_adds(m_rows[place(m_rows.size())].name);
		case 3: case 4: return m_rows.empty() || person_removes(place(m_rows.size()));
		case 5: return m_rows.empty() || m_random.below(8) != 0 || person_moves();
		default: return m_moved || leader_changes();
		}
	}

	std::string story() const { return m_story; }
	bool moved() const { return m_moved; }
	int copies() const { return m_copies; }
	int originals_removed() const { return m_originals_removed; }

private:
	struct Row {
		std::string name;
		bool own = false;
		std::string after;
	};

	std::string rows() const {
		std::string text;
		for (const Row& row : m_rows) text += (text.empty() ? "" : " ") + row.name + (row.own ? "(" + row.after + ")" : "");
		return text;
	}

	std::size_t place(std::size_t size) { return m_random.below(static_cast<std::uint32_t>(size)); }
	std::string new_name() { return "t" + std::to_string(++m_serial); }

	static std::vector<Entry> list(const std::vector<Row>& rows) {
		std::vector<Entry> entries;
		for (const Row& row : rows) entries.push_back(track(row.name));
		return entries;
	}

	static std::vector<Entry> list(const std::vector<std::string>& names) {
		std::vector<Entry> entries;
		for (const std::string& name : names) entries.push_back(track(name));
		return entries;
	}

	bool person_adds(std::string name) {
		if (!m_moved && m_out.count(name) > 0) return true;
		std::size_t at = place(m_rows.size() + 1);
		while (at < m_rows.size() && m_rows[at].name == name) ++at;
		std::vector<Row> before = m_rows;
		m_rows.insert(m_rows.begin() + static_cast<std::ptrdiff_t>(at), Row{name, true, {}});
		++m_copies;
		return edited(before, "adds " + name);
	}

	bool person_removes(std::size_t at) {
		const std::string name = m_rows[at].name;
		while (at + 1 < m_rows.size() && m_rows[at + 1].name == name) ++at;
		std::size_t row = at;
		while (row > 0 && !m_rows[row].own && m_rows[row - 1].name == name) --row;
		if (!m_rows[row].own) row = at;
		if (!m_rows[row].own) {
			m_out.insert(name);
			++m_originals_removed;
		}
		std::vector<Row> before = m_rows;
		m_rows.erase(m_rows.begin() + static_cast<std::ptrdiff_t>(row));
		return edited(before, "removes " + name);
	}

	bool person_moves() {
		std::vector<Row> before = m_rows;
		const std::size_t from = place(m_rows.size());
		const Row row = m_rows[from];
		m_rows.erase(m_rows.begin() + static_cast<std::ptrdiff_t>(from));
		m_rows.insert(m_rows.begin() + static_cast<std::ptrdiff_t>(place(m_rows.size() + 1)), row);
		if (list(before) == list(m_rows)) {
			m_rows = std::move(before);
			return true;
		}
		m_moved = true;
		return edited(before, "moves " + row.name);
	}

	bool edited(const std::vector<Row>& before, const std::string& what) {
		std::string anchor;
		for (Row& row : m_rows) {
			if (row.own) row.after = anchor;
			else anchor = row.name;
		}
		const std::vector<std::uint64_t> shown = entry_keys(list(before));
		const std::vector<std::uint64_t> now = entry_keys(list(m_rows));
		const LocalEdit edit = compare_with_shown(shown, now, m_local);
		absorb(m_local, edit, shown, now);
		m_story += "\nperson " + what + ": " + rows();
		if (!m_moved && m_local.own_order) {
			m_story += "\n  taken for a move";
			return false;
		}
		LocalChanges local = m_local;
		return same(support::merged(list(m_rows), list(m_leader), local), "the leader sent the same list again");
	}

	bool leader_changes() {
		const std::uint32_t kind = m_random.below(3);
		if (kind == 0 || m_leader.empty()) {
			m_leader.insert(m_leader.begin() + static_cast<std::ptrdiff_t>(place(m_leader.size() + 1)), new_name());
		} else {
			const std::size_t from = place(m_leader.size());
			const std::string name = m_leader[from];
			m_leader.erase(m_leader.begin() + static_cast<std::ptrdiff_t>(from));
			if (kind == 1) m_out.erase(name);
			else m_leader.insert(m_leader.begin() + static_cast<std::ptrdiff_t>(place(m_leader.size() + 1)), name);
		}
		const std::vector<Entry> current = list(m_rows);
		std::vector<Row> wanted;
		const auto add_own = [&](const std::string& after) {
			for (const Row& row : m_rows) if (row.own && row.after == after) wanted.push_back(row);
		};
		add_own({});
		std::set<std::string> there;
		for (const std::string& name : m_leader) if (m_out.count(name) == 0) there.insert(name);
		const auto last = std::find_if(m_leader.rbegin(), m_leader.rend(), [&](const std::string& name) { return there.count(name) > 0; });
		for (const std::string& name : m_leader) {
			if (there.count(name) == 0) continue;
			wanted.push_back(Row{name, false, {}});
			if (last == m_leader.rend() || name != *last) {
				add_own(name);
				continue;
			}
			for (const Row& row : m_rows) if (row.own && !row.after.empty() && (row.after == name || there.count(row.after) == 0)) wanted.push_back(row);
		}
		if (there.empty()) for (const Row& row : m_rows) if (row.own && !row.after.empty()) wanted.push_back(row);
		m_rows = std::move(wanted);
		m_story += "\nleader " + spelled(list(m_leader)) + ": " + rows();
		return same(support::merged(current, list(m_leader), m_local), "it became");
	}

	bool same(const std::vector<Entry>& result, const std::string& what) {
		if (result == list(m_rows)) return true;
		m_story += "\n" + what + "\n  wanted " + spelled(list(m_rows)) + "\n  got    " + spelled(result);
		return false;
	}

	support::Random m_random;
	std::vector<std::string> m_leader;
	std::vector<Row> m_rows;
	std::set<std::string> m_out;
	LocalChanges m_local;
	bool m_moved = false;
	int m_serial = 0;
	int m_copies = 0;
	int m_originals_removed = 0;
	std::string m_story;
};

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
	CHECK((removed.kept_out == std::vector<KeptOut>{KeptOut{key("b"), key("a"), false}}));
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
	edit(local, {"a", "c"}, {"a", "b", "c"});
	CHECK(local.empty());
	LocalChanges own = after_edit({"a", "b"}, {"a", "x", "b"});
	edit(own, {"a", "x", "b"}, {"a", "b"});
	CHECK(own.empty());
}

TEST(without_local_changes_the_leader_is_copied_exactly) {
	LocalChanges local;
	const std::vector<Entry> result = support::merged(tracks({"a", "b"}), tracks({"c", "a", "d"}), local);
	CHECK_EQ(spelled(result), std::string("c a d"));
	CHECK(local.empty());
}

TEST(a_removed_track_stays_out_while_the_leader_changes) {
	LocalChanges local = after_edit({"a", "b", "c"}, {"a", "c"});
	const std::vector<Entry> result = support::merged(tracks({"a", "c"}), tracks({"a", "b", "c", "d"}), local);
	CHECK_EQ(spelled(result), std::string("a c d"));
	CHECK((local.kept_out == std::vector<KeptOut>{KeptOut{key("b"), key("a"), false}}));
	const std::vector<Entry> later = support::merged(result, tracks({"a", "c", "d"}), local);
	CHECK_EQ(spelled(later), std::string("a c d"));
	CHECK(local.kept_out.empty());
	const std::vector<Entry> back = support::merged(later, tracks({"a", "b", "c", "d"}), local);
	CHECK_EQ(spelled(back), std::string("a b c d"));
}

TEST(an_added_track_stays_next_to_its_neighbour_in_the_leaders_order) {
	LocalChanges local = after_edit({"a", "b", "c"}, {"a", "x", "b", "c"});
	const std::vector<Entry> result = support::merged(tracks({"a", "x", "b", "c"}), tracks({"c", "b", "a", "d"}), local);
	CHECK_EQ(spelled(result), std::string("c b a x d"));
	const std::vector<Entry> anchor_gone = support::merged(result, tracks({"c", "b", "d"}), local);
	CHECK_EQ(spelled(anchor_gone), std::string("c b d x"));
	LocalChanges top = after_edit({"a", "b"}, {"x", "a", "b"});
	const std::vector<Entry> first = support::merged(tracks({"x", "a", "b"}), tracks({"z", "a", "b"}), top);
	CHECK_EQ(spelled(first), std::string("x z a b"));
}

TEST(a_track_added_here_and_on_the_leader_is_there_once_and_stays_when_the_leader_drops_it) {
	LocalChanges local = after_edit({"a", "b"}, {"a", "x", "b"});
	const std::vector<Entry> result = support::merged(tracks({"a", "x", "b"}), tracks({"a", "b", "x"}), local);
	CHECK_EQ(spelled(result), std::string("a x b"));
	CHECK(local.kept_in.size() == 1);
	CHECK((local.kept_out == std::vector<KeptOut>{KeptOut{key("x"), 0, true}}));
	const std::vector<Entry> steady = support::merged(result, tracks({"a", "b", "x"}), local);
	CHECK_EQ(spelled(steady), std::string("a x b"));
	const std::vector<Entry> dropped = support::merged(steady, tracks({"a", "b"}), local);
	CHECK_EQ(spelled(dropped), std::string("a x b"));
	CHECK(local.kept_out.empty());
	CHECK(local.kept_in.size() == 1);
	edit(local, {"a", "x", "b"}, {"a", "b"});
	CHECK(local.empty());
}

TEST(removing_a_track_added_here_that_also_came_from_the_leader_keeps_it_out) {
	LocalChanges local = after_edit({"a", "b"}, {"a", "x", "b"});
	const std::vector<Entry> result = support::merged(tracks({"a", "x", "b"}), tracks({"a", "b", "x"}), local);
	CHECK_EQ(spelled(result), std::string("a x b"));
	edit(local, {"a", "x", "b"}, {"a", "b"});
	CHECK(local.kept_in.empty());
	CHECK(local.kept_out.size() == 1);
	CHECK_EQ(count_changes(local).removed, std::size_t{1});
	CHECK(count_changes(local).any());
	const std::vector<Entry> later = support::merged(tracks({"a", "b"}), tracks({"a", "b", "x", "c"}), local);
	CHECK_EQ(spelled(later), std::string("a b c"));
}

TEST(the_later_of_two_equal_tracks_stays_out_where_it_was_removed) {
	LocalChanges local = after_edit({"a", "b", "a"}, {"a", "b"});
	CHECK((local.kept_out == std::vector<KeptOut>{KeptOut{key("a"), key("b"), false}}));
	const std::vector<Entry> result = support::merged(tracks({"a", "b"}), tracks({"a", "b", "a", "c"}), local);
	CHECK_EQ(spelled(result), std::string("a b c"));
	LocalChanges first = after_edit({"a", "b", "a"}, {"b", "a"});
	const std::vector<Entry> other = support::merged(tracks({"b", "a"}), tracks({"a", "b", "a", "c"}), first);
	CHECK_EQ(spelled(other), std::string("b a c"));
}

TEST(a_track_removed_and_added_back_elsewhere_is_a_move) {
	LocalChanges local = after_edit({"a", "b", "c"}, {"a", "c"});
	const LocalEdit moved = compare_with_shown(keys({"a", "c"}), keys({"a", "c", "b"}), local);
	CHECK(moved.moves());
	CHECK(!allowed(moved, LocalRules{false, true, true}));
	edit(local, {"a", "c"}, {"a", "c", "b"});
	CHECK(local.own_order);
	CHECK(local.kept_out.empty() && local.kept_in.empty());
	const std::vector<Entry> result = support::merged(tracks({"a", "c", "b"}), tracks({"a", "b", "c", "d"}), local);
	CHECK_EQ(spelled(result), std::string("a c d b"));
	LocalChanges undone = after_edit({"a", "b", "c"}, {"a", "c"});
	const LocalEdit back = compare_with_shown(keys({"a", "c"}), keys({"a", "b", "c"}), undone);
	CHECK(!back.moves());
	edit(undone, {"a", "c"}, {"a", "b", "c"});
	CHECK(undone.empty());
}

TEST(a_track_copied_elsewhere_whose_original_goes_stays_where_it_was_put) {
	LocalChanges local = after_edit({"a", "b", "c"}, {"a", "b", "c", "a"});
	edit(local, {"a", "b", "c", "a"}, {"b", "c", "a"});
	CHECK(!local.empty());
	CHECK(count_changes(local).any());
	const std::vector<Entry> result = support::merged(tracks({"b", "c", "a"}), tracks({"a", "b", "c", "d"}), local);
	CHECK_EQ(spelled(result), std::string("b c a d"));
	LocalChanges to_top = after_edit({"a", "b", "c"}, {"c", "a", "b", "c"});
	const std::vector<Entry> twice = support::merged(tracks({"c", "a", "b", "c"}), tracks({"a", "b", "c", "d"}), to_top);
	CHECK_EQ(spelled(twice), std::string("c a b c d"));
	edit(to_top, {"c", "a", "b", "c", "d"}, {"c", "a", "b", "d"});
	CHECK(count_changes(to_top).any());
	const std::vector<Entry> once = support::merged(tracks({"c", "a", "b", "d"}), tracks({"a", "b", "e", "c", "d"}), to_top);
	CHECK_EQ(spelled(once), std::string("c a b e d"));
}

TEST(of_two_equal_tracks_side_by_side_the_one_added_here_goes_first) {
	LocalChanges local = after_edit({"b", "a"}, {"a", "b", "a"});
	const std::vector<Entry> beside = support::merged(tracks({"a", "b", "a"}), tracks({"a", "b"}), local);
	CHECK_EQ(spelled(beside), std::string("a a b"));
	edit(local, {"a", "a", "b"}, {"a", "b"});
	CHECK(local.empty());
}

TEST(what_a_person_copies_and_removes_stays_in_place_whatever_the_leader_does) {
	int moved = 0;
	int copies = 0;
	int originals = 0;
	for (std::uint64_t seed = 1; seed <= 4000ull * test::effort(); ++seed) {
		PersonAndLeader both(seed);
		for (int turn = 0; turn < 12; ++turn) {
			if (both.turn()) continue;
			std::printf("    seed %llu%s\n", static_cast<unsigned long long>(seed), both.story().c_str());
			CHECK(false);
			return;
		}
		moved += both.moved() ? 1 : 0;
		copies += both.copies();
		originals += both.originals_removed();
	}
	CHECK(moved > 200);
	CHECK(copies > 4000);
	CHECK(originals > 1000);
}

TEST(an_own_order_is_kept_while_tracks_come_and_go) {
	LocalChanges local = after_edit({"a", "b", "c", "d"}, {"d", "c", "b", "a"});
	CHECK(local.own_order);
	const std::vector<Entry> reordered_on_leader = support::merged(tracks({"d", "c", "b", "a"}), tracks({"b", "a", "d", "c"}), local);
	CHECK_EQ(spelled(reordered_on_leader), std::string("d c b a"));
	const std::vector<Entry> added_on_leader = support::merged(tracks({"d", "c", "b", "a"}), tracks({"a", "b", "n", "c", "d"}), local);
	CHECK_EQ(spelled(added_on_leader), std::string("d c b n a"));
	const std::vector<Entry> first_on_leader = support::merged(tracks({"d", "c", "b", "a"}), tracks({"f", "a", "b", "c", "d"}), local);
	CHECK_EQ(spelled(first_on_leader), std::string("f d c b a"));
	const std::vector<Entry> removed_on_leader = support::merged(tracks({"d", "c", "b", "a"}), tracks({"a", "c", "d"}), local);
	CHECK_EQ(spelled(removed_on_leader), std::string("d c a"));
}

TEST(an_own_order_with_removed_and_added_tracks_survives_a_leader_update) {
	LocalChanges local = after_edit({"a", "b", "c", "d"}, {"x", "d", "a", "c"});
	CHECK(local.own_order);
	CHECK(local.kept_out.size() == 1 && local.kept_out[0].key == key("b"));
	CHECK(local.kept_in.size() == 1);
	const std::vector<Entry> result = support::merged(tracks({"x", "d", "a", "c"}), tracks({"a", "b", "c", "d", "e"}), local);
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
	MirrorTag anchored = plain;
	anchored.local = after_edit({"a", "b", "c"}, {"a", "c"});
	anchored.local.kept_out.push_back(KeptOut{key("x"), 0, true});
	const Bytes third = encode_tag(anchored);
	CHECK_EQ(static_cast<int>(third[0]), 3);
	const auto third_back = decode_tag(third);
	CHECK(third_back.has_value());
	if (third_back) CHECK(*third_back == anchored);
	Bytes bad_flag = third;
	const std::size_t first_flag = third.size() - 4 - 17 - 1;
	CHECK_EQ(static_cast<int>(bad_flag[first_flag]), 0);
	bad_flag[first_flag] = 2;
	CHECK(!decode_tag(bad_flag).has_value());
}

TEST(a_track_the_leader_adds_twice_shows_both_copies_beside_one_added_here) {
	LocalChanges local = after_edit({"a", "b"}, {"a", "b", "y"});
	const std::vector<Entry> once = support::merged(tracks({"a", "b", "y"}), tracks({"a", "b", "y"}), local);
	CHECK_EQ(spelled(once), std::string("a b y"));
	const std::vector<Entry> twice = support::merged(once, tracks({"a", "b", "y", "c", "y"}), local);
	CHECK_EQ(spelled(twice), std::string("a b y c y"));
	const std::vector<Entry> again = support::merged(twice, tracks({"a", "b", "y", "c", "y"}), local);
	CHECK_EQ(spelled(again), std::string("a b y c y"));
}

TEST(putting_back_a_track_removed_before_positions_were_kept_is_an_undo) {
	LocalChanges local;
	local.kept_out.push_back(KeptOut{key("b"), 0, false});
	const LocalEdit back = compare_with_shown(keys({"a", "c"}), keys({"a", "b", "c"}), local);
	CHECK(!back.moves());
	CHECK(allowed(back, LocalRules{false, true, true}));
	edit(local, {"a", "c"}, {"a", "b", "c"});
	CHECK(local.empty());
}

TEST(undoing_two_removals_at_once_or_one_of_two_is_an_undo) {
	LocalChanges two = after_edit({"a", "b", "c", "d"}, {"a", "c", "d"});
	edit(two, {"a", "c", "d"}, {"a", "d"});
	const LocalEdit both = compare_with_shown(keys({"a", "d"}), keys({"a", "b", "c", "d"}), two);
	CHECK(!both.reordered);
	edit(two, {"a", "d"}, {"a", "b", "c", "d"});
	CHECK(two.empty());
	LocalChanges one = after_edit({"a", "b", "c", "d"}, {"a", "d"});
	const LocalEdit back = compare_with_shown(keys({"a", "d"}), keys({"a", "c", "d"}), one);
	CHECK(!back.moves());
	edit(one, {"a", "d"}, {"a", "c", "d"});
	CHECK(!one.own_order);
	CHECK(one.kept_out.size() == 1 && one.kept_out[0].key == key("b"));
}

TEST(removing_and_putting_back_a_track_added_here_that_the_leader_also_has_keeps_it) {
	LocalChanges local = after_edit({"a", "b"}, {"a", "b", "y"});
	const std::vector<Entry> merged = support::merged(tracks({"a", "b", "y"}), tracks({"a", "y", "b"}), local);
	CHECK_EQ(spelled(merged), std::string("a b y"));
	edit(local, {"a", "b", "y"}, {"a", "b"});
	edit(local, {"a", "b"}, {"a", "b", "y"});
	CHECK(!local.own_order);
	const std::vector<Entry> dropped = support::merged(tracks({"a", "b", "y"}), tracks({"a", "b"}), local);
	CHECK_EQ(spelled(dropped), std::string("a b y"));
}

TEST(an_undo_needs_no_adding_option) {
	LocalChanges local = after_edit({"a", "b", "c"}, {"a", "c"});
	const LocalEdit back = compare_with_shown(keys({"a", "c"}), keys({"a", "b", "c"}), local);
	CHECK_EQ(back.cancels, std::size_t{1});
	CHECK(allowed(back, LocalRules{true, true, false}));
	const LocalEdit fresh = compare_with_shown(keys({"a", "c"}), keys({"a", "x", "c"}), local);
	CHECK(!allowed(fresh, LocalRules{true, true, false}));
}

#ifdef __SANITIZE_ADDRESS__
constexpr int kQuickMs = 10000;
#else
constexpr int kQuickMs = 1000;
#endif

TEST(a_long_run_of_tracks_added_in_one_edit_is_kept_quickly) {
	std::vector<std::uint64_t> shown;
	for (std::uint64_t i = 0; i < 20000; ++i) shown.push_back(1000 + i);
	std::vector<std::uint64_t> now(shown.begin(), shown.begin() + 10000);
	for (std::uint64_t i = 0; i < 20000; ++i) now.push_back(900000 + i);
	now.insert(now.end(), shown.begin() + 10000, shown.end());
	LocalChanges local;
	local.kept_out.push_back(KeptOut{1005, 1004, false});
	const auto started = std::chrono::steady_clock::now();
	const LocalEdit edit = compare_with_shown(shown, now, local);
	absorb(local, edit, shown, now);
	const auto took = std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - started).count();
	CHECK_EQ(edit.added.size(), std::size_t{20000});
	CHECK_EQ(local.kept_in.size(), std::size_t{20000});
	CHECK(took < kQuickMs);
}
