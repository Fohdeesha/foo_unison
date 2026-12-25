#include "test.h"

#include <memory>

#include "fakes.h"
#include "host/platform_win.h"
#include "support.h"

#include <algorithm>

using namespace unison;
using fakes::LocalList;
using fakes::own_list;
using fakes::World;

namespace {

std::vector<Entry> tracks(std::size_t count, std::uint64_t seed) {
	return support::sample_entries(count, seed);
}

void sync(World& world, int playlists) {
	for (int i = 0; i < playlists; ++i) world.main_add("List " + std::to_string(i), tracks(20 + static_cast<std::size_t>(i), static_cast<std::uint64_t>(i + 1)));
	world.connect();
	world.settle();
}

std::vector<Entry> numbered(std::size_t count) {
	std::vector<Entry> entries;
	for (std::size_t i = 0; i < count; ++i) entries.push_back({"file://D:\\Music\\numbered\\" + std::to_string(i) + ".flac", 0});
	return entries;
}

const LocalList* mirror_of(World& world, const std::string& main_name) {
	const auto* source = world.main_side.find(main_name);
	if (!source || !source->id) return nullptr;
	for (const LocalList& local : world.follower_side.playlists) {
		if (local.tag && local.tag->playlist_id == *source->id && local.tag->main_id == world.settings.main_id) return &local;
	}
	return nullptr;
}

void split_everything(World& world) {
	world.settings.rules = LocalRules{false, false, false};
	world.reconfigure();
}

void expect_in_step(World& world, int copies = 0) {
	CHECK_EQ(world.mirrors_differ(), std::string());
	CHECK_EQ(world.follower_side.copies, copies);
	CHECK(world.follower_side.violations.empty());
	if (!world.follower_side.violations.empty()) CHECK_EQ(world.follower_side.violations.front(), std::string());
	CHECK(world.follower_engine.settled());
}

}

TEST(follower_first_sync_adds_mirrors_at_the_end_and_leaves_own_playlists_alone) {
	World world;
	world.follower_side.playlists.push_back(own_list("Mine", tracks(5, 50)));
	world.follower_side.playlists.push_back(own_list("Selection", tracks(2, 51)));
	world.follower_side.active_index = 0;
	world.main_add("Rock", tracks(30, 1));
	world.main_add("Empty", {});
	world.main_add("Selection", tracks(4, 2));
	world.main_add("Jazz \xE2\x99\xAB", tracks(7, 3));
	world.main_side.playlists.push_back({"Smart", tracks(3, 4), true, std::nullopt});
	world.connect();
	world.settle();
	expect_in_step(world);
	const std::vector<std::string> expected = {"Mine", "Selection", "Rock", "Empty", "Jazz \xE2\x99\xAB"};
	CHECK(world.follower_side.names() == expected);
	CHECK(world.follower_side.playlists[0].entries == tracks(5, 50));
	CHECK(world.follower_side.playlists[1].entries == tracks(2, 51));
	CHECK(!world.follower_side.playlists[0].tag.has_value());
	CHECK(!world.follower_side.playlists[1].tag.has_value());
	CHECK(world.follower_side.active_index == std::optional<std::size_t>(0));
	CHECK_EQ(world.counts.created, 3u);
	CHECK_EQ(world.counts.updated, 0u);
	CHECK_EQ(world.counts.deleted + world.counts.split + world.counts.adopted + world.counts.renamed, 0u);
	CHECK_EQ(world.fetches, 2);
	CHECK_EQ(world.follower_engine.mirror_count(), std::size_t{3});
}

TEST(follower_a_second_look_changes_nothing) {
	World world;
	sync(world, 5);
	expect_in_step(world);
	const int changes = world.follower_side.changes();
	const int fetches = world.fetches;
	world.main_structure_changed();
	world.settle();
	world.follower_engine.verify_all();
	world.settle();
	world.disconnect();
	world.connect();
	world.settle();
	expect_in_step(world);
	CHECK_EQ(world.follower_side.changes(), changes);
	CHECK_EQ(world.fetches, fetches);
}

TEST(follower_content_changes_touch_only_what_differs) {
	World world;
	sync(world, 2);
	auto& list = *world.main_side.find("List 1");
	list.entries = numbered(30);
	world.main_changed("List 1");
	world.settle();
	const std::size_t size = list.entries.size();

	list.entries.push_back({"file://appended 1", 0});
	list.entries.push_back({"file://appended 2", 0});
	world.main_changed("List 1");
	world.settle();
	expect_in_step(world);
	CHECK_EQ(world.follower_side.last_first, size);
	CHECK_EQ(world.follower_side.last_removed, std::size_t{0});
	CHECK_EQ(world.follower_side.last_inserted, std::size_t{2});

	list.entries.erase(list.entries.begin() + 5);
	world.main_changed("List 1");
	world.settle();
	expect_in_step(world);
	CHECK_EQ(world.follower_side.last_first, std::size_t{5});
	CHECK_EQ(world.follower_side.last_removed, std::size_t{1});
	CHECK_EQ(world.follower_side.last_inserted, std::size_t{0});

	list.entries[3] = {"file://replaced", 2};
	world.main_changed("List 1");
	world.settle();
	expect_in_step(world);
	CHECK_EQ(world.follower_side.last_first, std::size_t{3});
	CHECK_EQ(world.follower_side.last_removed, std::size_t{1});
	CHECK_EQ(world.follower_side.last_inserted, std::size_t{1});

	std::reverse(list.entries.begin(), list.entries.end());
	world.main_changed("List 1");
	world.settle();
	expect_in_step(world);

	list.entries.clear();
	world.main_changed("List 1");
	world.settle();
	expect_in_step(world);
	CHECK_EQ(world.counts.updated, 6u);
}

TEST(follower_renames_and_new_playlists_follow_without_fetching_content) {
	World world;
	sync(world, 3);
	const int fetches = world.fetches;
	world.main_side.find("List 1")->name = "Renamed \xC3\xBC";
	world.main_structure_changed();
	world.settle();
	expect_in_step(world);
	CHECK_EQ(world.fetches, fetches);
	CHECK_EQ(world.counts.renamed, 1u);
	CHECK(world.follower_side.find("Renamed \xC3\xBC") != nullptr);
	CHECK(world.follower_side.find("List 1") == nullptr);

	world.main_add("Brand new", tracks(9, 9));
	world.settle();
	expect_in_step(world);
	CHECK_EQ(world.follower_side.names().back(), std::string("Brand new"));
	CHECK_EQ(world.fetches, fetches + 1);
}

TEST(follower_tab_order_on_the_main_side_is_not_copied) {
	World world;
	sync(world, 4);
	const auto before = world.follower_side.names();
	std::reverse(world.main_side.playlists.begin(), world.main_side.playlists.end());
	world.main_structure_changed();
	world.settle();
	expect_in_step(world);
	CHECK(world.follower_side.names() == before);
}

TEST(follower_a_deleted_playlist_is_deleted_and_can_be_restored_as_an_ordinary_one) {
	World world;
	sync(world, 8);
	world.main_side.playlists.erase(world.main_side.playlists.begin() + 2);
	world.main_structure_changed();
	world.settle();
	expect_in_step(world);
	CHECK_EQ(world.counts.deleted, 1u);
	CHECK(world.follower_side.find("List 2") == nullptr);
	CHECK_EQ(world.follower_side.recycler.size(), std::size_t{1});
	CHECK(!world.follower_side.recycler.back().playlist.tag.has_value());

	world.user_restore();
	world.settle();
	expect_in_step(world);
	const LocalList* restored = world.follower_side.find("List 2");
	CHECK(restored != nullptr && !restored->tag.has_value() && restored->entries == tracks(22, 3));
	CHECK_EQ(world.counts.deleted, 1u);
	world.main_structure_changed();
	world.settle();
	CHECK(world.follower_side.find("List 2") != nullptr);
}

TEST(follower_adopts_an_identical_playlist_of_the_same_name) {
	World world;
	world.follower_side.playlists.push_back(own_list("Rock", tracks(30, 1)));
	world.follower_side.playlists.push_back(own_list("Other", tracks(3, 9)));
	world.main_add("Rock", tracks(30, 1));
	world.connect();
	world.settle();
	expect_in_step(world);
	CHECK_EQ(world.follower_side.playlists.size(), std::size_t{2});
	CHECK_EQ(world.counts.adopted, 1u);
	CHECK_EQ(world.counts.created + world.counts.updated, 0u);
	CHECK_EQ(world.fetches, 0);
	CHECK_EQ(world.follower_side.replaces + world.follower_side.renames + world.follower_side.removes, 0);
	CHECK(world.follower_engine.clashes().empty());
}

TEST(follower_a_clash_waits_for_a_decision_and_touches_nothing) {
	World world;
	world.follower_side.playlists.push_back(own_list("Rock", tracks(10, 77)));
	world.main_add("Rock", tracks(30, 1));
	world.main_add("Jazz", tracks(5, 2));
	world.connect();
	world.settle();
	CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{1});
	if (world.follower_engine.clashes().empty()) return;
	const Clash clash = world.follower_engine.clashes()[0];
	CHECK_EQ(clash.name, std::string("Rock"));
	CHECK_EQ(clash.main_entries, 30u);
	CHECK_EQ(clash.local_entries, std::size_t{10});
	CHECK(clash.id == *world.main_side.find("Rock")->id);
	CHECK(world.follower_side.playlists[0].entries == tracks(10, 77));
	CHECK(!world.follower_side.playlists[0].tag.has_value());
	CHECK(mirror_of(world, "Jazz") != nullptr);
	CHECK(mirror_of(world, "Rock") == nullptr);
	CHECK(world.follower_side.violations.empty());
	const int changes = world.follower_side.changes();
	world.main_side.find("Rock")->entries.push_back({"file://more", 0});
	world.main_changed("Rock");
	world.settle();
	world.disconnect();
	world.connect();
	world.settle();
	CHECK_EQ(world.follower_side.changes(), changes);
	CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{1});
	CHECK_EQ(world.follower_engine.clashes()[0].main_entries, 31u);
}

TEST(follower_clash_keep_mine_as_local) {
	World world;
	world.follower_side.playlists.push_back(own_list("Rock", tracks(10, 77)));
	world.follower_side.playlists.push_back(own_list("Rock (local)", tracks(1, 78)));
	world.main_add("Rock", tracks(30, 1));
	world.connect();
	world.settle();
	const Id id = world.follower_engine.clashes().at(0).id;
	world.follower_side.allow_user_playlist_changes = true;
	CHECK(world.follower_engine.resolve_clash(id, ClashChoice::keep_mine));
	world.follower_side.allow_user_playlist_changes = false;
	world.settle();
	expect_in_step(world, world.follower_side.copies);
	const std::vector<std::string> expected = {"Rock (local 2)", "Rock (local)", "Rock"};
	CHECK(world.follower_side.names() == expected);
	CHECK(world.follower_side.playlists[0].entries == tracks(10, 77));
	CHECK(!world.follower_side.playlists[0].tag.has_value());
	CHECK(world.follower_engine.clashes().empty());
	CHECK(!world.follower_engine.resolve_clash(id, ClashChoice::keep_mine));
}

TEST(follower_clash_replace_mine) {
	World world;
	world.follower_side.playlists.push_back(own_list("Rock", tracks(10, 77)));
	world.main_add("Rock", tracks(30, 1));
	world.connect();
	world.settle();
	const Id id = world.follower_engine.clashes().at(0).id;
	CHECK(world.follower_engine.resolve_clash(id, ClashChoice::replace_mine));
	world.settle();
	expect_in_step(world);
	CHECK_EQ(world.follower_side.playlists.size(), std::size_t{1});
	CHECK(world.follower_side.playlists[0].entries == tracks(30, 1));
	CHECK_EQ(world.counts.split, 0u);
	CHECK_EQ(world.follower_side.copies, 0);
}

TEST(follower_clash_do_not_mirror_and_mirror_again) {
	World world;
	world.follower_side.playlists.push_back(own_list("Rock", tracks(10, 77)));
	world.main_add("Rock", tracks(30, 1));
	world.connect();
	world.settle();
	const Id id = world.follower_engine.clashes().at(0).id;
	CHECK(world.follower_engine.resolve_clash(id, ClashChoice::do_not_mirror));
	CHECK(world.follower_engine.take_not_wanted_changed());
	world.settle();
	CHECK(world.follower_engine.clashes().empty());
	CHECK_EQ(world.follower_engine.not_wanted().size(), std::size_t{1});
	CHECK_EQ(world.follower_engine.not_wanted().at(0).name, std::string("Rock"));
	CHECK_EQ(world.follower_side.playlists.size(), std::size_t{1});
	CHECK(world.follower_side.changes() == 0);
	world.main_side.find("Rock")->entries.pop_back();
	world.main_changed("Rock");
	world.settle();
	CHECK(world.follower_side.changes() == 0);

	world.follower_engine.mirror_again(id);
	world.settle();
	CHECK(world.follower_engine.not_wanted().empty());
	CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{1});
}

TEST(follower_locked_or_generated_playlists_of_the_same_name_are_left_alone) {
	World world;
	LocalList locked = own_list("Rock", tracks(4, 70));
	locked.locked = true;
	LocalList smart = own_list("Jazz", tracks(4, 71));
	smart.autoplaylist = true;
	smart.locked = true;
	world.follower_side.playlists.push_back(locked);
	world.follower_side.playlists.push_back(smart);
	world.main_add("Rock", tracks(30, 1));
	world.main_add("Jazz", tracks(20, 2));
	world.connect();
	world.settle();
	expect_in_step(world);
	const std::vector<std::string> expected = {"Rock", "Jazz", "Rock", "Jazz"};
	CHECK(world.follower_side.names() == expected);
	CHECK(world.follower_side.playlists[0].entries == tracks(4, 70));
	CHECK(world.follower_side.playlists[1].entries == tracks(4, 71));
	CHECK(world.follower_engine.clashes().empty());
}

TEST(follower_two_playlists_with_one_name_pair_in_order) {
	World world;
	world.follower_side.playlists.push_back(own_list("Same", tracks(5, 1)));
	world.follower_side.playlists.push_back(own_list("Same", tracks(6, 2)));
	world.main_add("Same", tracks(5, 1));
	world.main_add("Same", tracks(6, 2));
	world.main_add("Same", tracks(7, 3));
	world.connect();
	world.settle();
	expect_in_step(world);
	CHECK_EQ(world.follower_side.playlists.size(), std::size_t{3});
	CHECK_EQ(world.counts.adopted, 2u);
	CHECK_EQ(world.counts.created, 1u);
	CHECK(world.follower_side.playlists[0].tag->playlist_id == *world.main_side.playlists[0].id);
	CHECK(world.follower_side.playlists[1].tag->playlist_id == *world.main_side.playlists[1].id);
}

TEST(follower_two_clashes_with_one_name_keep_their_own_partners) {
	World world;
	world.follower_side.playlists.push_back(own_list("Same", tracks(5, 81)));
	world.follower_side.playlists.push_back(own_list("Same", tracks(6, 82)));
	world.main_add("Same", tracks(15, 1));
	world.main_add("Same", tracks(16, 2));
	world.connect();
	world.settle();
	CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{2});
	if (world.follower_engine.clashes().size() != 2) return;
	CHECK_EQ(world.follower_engine.clashes()[0].local_entries, std::size_t{5});
	CHECK_EQ(world.follower_engine.clashes()[1].local_entries, std::size_t{6});
	const Id first = world.follower_engine.clashes()[0].id;
	const Id second = world.follower_engine.clashes()[1].id;
	CHECK(world.follower_engine.resolve_clash(first, ClashChoice::replace_mine));
	CHECK(world.follower_engine.resolve_clash(second, ClashChoice::replace_mine));
	world.settle();
	expect_in_step(world);
	CHECK_EQ(world.follower_side.playlists.size(), std::size_t{2});
	CHECK(world.follower_side.playlists[0].entries == tracks(15, 1));
	CHECK(world.follower_side.playlists[1].entries == tracks(16, 2));
}

TEST(follower_same_named_playlists_pair_by_content_before_position) {
	World world;
	world.follower_side.playlists.push_back(own_list("Same", tracks(5, 91)));
	world.follower_side.playlists.push_back(own_list("Same", tracks(6, 92)));
	world.main_add("Same", tracks(6, 92));
	world.main_add("Same", tracks(5, 91));
	world.connect();
	world.settle();
	expect_in_step(world);
	CHECK(world.follower_engine.clashes().empty());
	CHECK_EQ(world.follower_side.playlists.size(), std::size_t{2});
	CHECK_EQ(world.counts.adopted, 2u);
	CHECK(world.follower_side.playlists[0].entries == tracks(5, 91));
	CHECK(world.follower_side.playlists[1].entries == tracks(6, 92));
	CHECK(world.follower_side.playlists[0].tag && world.follower_side.playlists[0].tag->playlist_id == *world.main_side.playlists[1].id);
	CHECK(world.follower_side.playlists[1].tag && world.follower_side.playlists[1].tag->playlist_id == *world.main_side.playlists[0].id);
}

TEST(follower_the_same_named_playlist_with_the_leaders_tracks_becomes_the_mirror) {
	World world;
	world.follower_side.playlists.push_back(own_list("Same", tracks(5, 96)));
	world.follower_side.playlists.push_back(own_list("Same", tracks(6, 97)));
	world.main_add("Same", tracks(6, 97));
	world.connect();
	world.settle();
	expect_in_step(world);
	CHECK(world.follower_engine.clashes().empty());
	CHECK_EQ(world.counts.adopted, 1u);
	CHECK(!world.follower_side.playlists[0].tag);
	CHECK(world.follower_side.playlists[1].tag && world.follower_side.playlists[1].tag->playlist_id == *world.main_side.playlists[0].id);
	CHECK(world.follower_side.playlists[0].entries == tracks(5, 96));
}

TEST(follower_a_same_named_playlist_without_a_partner_leaves_another_ones_partner) {
	World world;
	world.follower_side.playlists.push_back(own_list("Same", tracks(5, 93)));
	world.follower_side.playlists.push_back(own_list("Same", tracks(7, 94)));
	world.main_add("Same", tracks(9, 95));
	world.main_add("Same", tracks(5, 93));
	world.connect();
	world.settle();
	CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{1});
	if (world.follower_engine.clashes().size() != 1) return;
	CHECK_EQ(world.follower_engine.clashes()[0].local_entries, std::size_t{7});
	CHECK(world.follower_engine.clashes()[0].id == *world.main_side.playlists[0].id);
	CHECK(world.follower_side.playlists[0].tag && world.follower_side.playlists[0].tag->playlist_id == *world.main_side.playlists[1].id);
	CHECK(world.follower_engine.status_of(1, world.follower_side.describe(1)) == MirrorStatus::clash);
	CHECK(world.follower_side.playlists[0].entries == tracks(5, 93));
	CHECK(world.follower_side.playlists[1].entries == tracks(7, 94));
}

TEST(follower_ignored_names_are_never_adopted_changed_or_deleted) {
	World world;
	sync(world, 4);
	world.user_rename("List 1", "selection");
	world.settle();
	CHECK_EQ(world.follower_side.copies, 0);
	const int changes = world.follower_side.changes();
	world.main_side.find("List 1")->entries.clear();
	world.main_changed("List 1");
	world.settle();
	world.main_side.find("List 1")->name = "Other";
	world.main_structure_changed();
	world.settle();
	world.main_side.playlists.erase(world.main_side.playlists.begin() + 1);
	world.main_structure_changed();
	world.settle();
	world.disconnect();
	world.connect();
	world.settle();
	CHECK_EQ(world.follower_side.changes(), changes);
	const LocalList* kept = world.follower_side.find("selection");
	CHECK(kept != nullptr && kept->entries == tracks(21, 2));
	CHECK(world.follower_side.violations.empty());

	World second;
	second.settings.ignore_names = {"Private"};
	second.reconfigure();
	second.follower_side.playlists.push_back(own_list("PRIVATE", tracks(3, 1)));
	second.main_add("private", tracks(9, 9));
	second.main_add("Public", tracks(2, 2));
	second.connect();
	second.settle();
	CHECK_EQ(second.follower_side.playlists.size(), std::size_t{2});
	CHECK(second.follower_side.playlists[0].entries == tracks(3, 1));
	CHECK(!second.follower_side.playlists[0].tag.has_value());
	CHECK(second.follower_engine.clashes().empty());
}

TEST(follower_an_edit_is_split_off_and_the_mirror_put_back) {
	World world;
	split_everything(world);
	sync(world, 3);
	world.follower_side.active_index = world.follower_side.index_of("List 1");
	auto edited = tracks(21, 2);
	edited.push_back({"file://my addition", 0});
	world.user_edit("List 1", edited);
	CHECK(world.follower_engine.take_edit_timer_wanted());
	world.run();
	CHECK_EQ(world.follower_side.copies, 0);
	world.settle();
	expect_in_step(world, world.follower_side.copies);
	const std::vector<std::string> expected = {"List 0", "List 1", "List 1 (local)", "List 2"};
	CHECK(world.follower_side.names() == expected);
	CHECK(world.follower_side.playlists[2].entries == edited);
	CHECK(!world.follower_side.playlists[2].tag.has_value());
	CHECK(world.follower_side.active_index == std::optional<std::size_t>(2));
	CHECK_EQ(world.counts.split, 1u);

	world.follower_side.active_index = 0;
	auto again = tracks(21, 2);
	again.erase(again.begin());
	world.user_edit("List 1", again);
	world.settle();
	expect_in_step(world, world.follower_side.copies);
	const std::vector<std::string> expected_again = {"List 0", "List 1", "List 1 (local 2)", "List 1 (local)", "List 2"};
	CHECK(world.follower_side.names() == expected_again);
	CHECK(world.follower_side.playlists[2].entries == again);
	CHECK(world.follower_side.playlists[3].entries == edited);
	CHECK(world.follower_side.active_index == std::optional<std::size_t>(0));
	CHECK(world.follower_side.violations.empty());
}

TEST(follower_an_edit_undone_before_the_timer_leaves_no_copy) {
	World world;
	sync(world, 2);
	auto edited = tracks(21, 2);
	edited.pop_back();
	world.user_edit("List 1", edited);
	world.run();
	world.user_edit("List 1", tracks(21, 2));
	world.settle();
	expect_in_step(world);
	CHECK_EQ(world.follower_side.copies, 0);
	CHECK_EQ(world.follower_side.playlists.size(), std::size_t{2});
}

TEST(follower_a_renamed_mirror_gives_the_copy_the_new_name) {
	World world;
	sync(world, 2);
	world.user_rename("List 1", "My favourites");
	world.settle();
	expect_in_step(world, 1);
	const std::vector<std::string> expected = {"List 0", "List 1", "My favourites"};
	CHECK(world.follower_side.names() == expected);
	CHECK(world.follower_side.playlists[2].entries == tracks(21, 2));
	CHECK(!world.follower_side.playlists[2].tag.has_value());
	const int fetches = world.fetches;
	world.settle();
	CHECK_EQ(world.fetches, fetches);
}

TEST(follower_an_edit_made_offline_is_split_once_and_put_back_after_connecting) {
	World world;
	split_everything(world);
	sync(world, 2);
	world.disconnect();
	auto edited = tracks(21, 2);
	edited.push_back({"file://offline", 0});
	world.user_edit("List 1", edited);
	world.settle();
	CHECK_EQ(world.follower_side.copies, 1);
	CHECK(world.follower_side.find("List 1")->entries == edited);
	CHECK(world.follower_side.find("List 1 (local)")->entries == edited);
	world.follower_engine.verify_all();
	world.settle();
	world.follower_engine.playlist_edited(*world.follower_side.index_of("List 1"));
	world.settle();
	CHECK_EQ(world.follower_side.copies, 1);

	edited.push_back({"file://offline 2", 0});
	world.user_edit("List 1", edited);
	world.settle();
	CHECK_EQ(world.follower_side.copies, 1);
	CHECK(world.follower_side.find("List 1 (local 2)") == nullptr);

	world.connect();
	world.settle();
	expect_in_step(world, world.follower_side.copies);
	CHECK_EQ(world.follower_side.copies, 2);
	const LocalList* second = world.follower_side.find("List 1 (local 2)");
	CHECK(second && second->entries == edited);
	CHECK(world.follower_side.find("List 1")->entries == tracks(21, 2));
}

TEST(follower_an_edit_found_after_a_restart_is_split_off) {
	World world;
	split_everything(world);
	sync(world, 2);
	world.disconnect();
	auto edited = tracks(21, 2);
	edited.insert(edited.begin(), {"file://before the crash", 0});
	world.follower_side.find("List 1")->entries = edited;
	world.connect();
	world.settle();
	expect_in_step(world, world.follower_side.copies);
	CHECK_EQ(world.follower_side.copies, 1);
	CHECK(world.follower_side.find("List 1 (local)")->entries == edited);
}

TEST(follower_an_interrupted_apply_is_finished_without_making_a_copy) {
	World world;
	sync(world, 2);
	world.disconnect();
	LocalList* mirror = world.follower_side.find("List 1");
	mirror->entries.resize(7);
	mirror->tag->needs_content = true;
	std::destroy_at(&world.follower_engine);
	std::construct_at(&world.follower_engine, world.platform, world.follower_side);
	world.follower_engine.configure(world.settings, {});
	world.follower_engine.verify_all();
	world.connect();
	world.settle();
	expect_in_step(world);
	CHECK_EQ(world.follower_side.copies, 0);
	CHECK_EQ(world.counts.split, 0u);
}

TEST(follower_an_edit_while_the_main_side_changes_too_keeps_both) {
	World world;
	split_everything(world);
	sync(world, 2);
	auto edited = tracks(21, 2);
	edited.push_back({"file://mine", 0});
	world.user_edit("List 1", edited);
	world.main_side.find("List 1")->entries.insert(world.main_side.find("List 1")->entries.begin(), {"file://theirs", 0});
	world.main_changed("List 1");
	world.run();
	world.settle();
	expect_in_step(world, world.follower_side.copies);
	CHECK_EQ(world.follower_side.copies, 1);
	CHECK(world.follower_side.find("List 1 (local)")->entries == edited);
}

TEST(follower_a_deleted_mirror_stays_gone_until_asked_back) {
	World world;
	sync(world, 3);
	const Id id = *world.main_side.find("List 1")->id;
	world.user_remove("List 1");
	CHECK(world.follower_engine.take_not_wanted_changed());
	world.settle();
	CHECK(mirror_of(world, "List 1") == nullptr);
	world.main_side.find("List 1")->entries.pop_back();
	world.main_changed("List 1");
	world.settle();
	world.disconnect();
	world.connect();
	world.settle();
	CHECK(mirror_of(world, "List 1") == nullptr);
	CHECK_EQ(world.follower_engine.not_wanted().size(), std::size_t{1});
	CHECK(world.follower_engine.not_wanted().at(0).id == id);
	CHECK_EQ(world.follower_engine.not_wanted().at(0).name, std::string("List 1"));
	CHECK_EQ(world.follower_side.playlists.size(), std::size_t{2});

	world.follower_engine.mirror_again(id);
	world.settle();
	expect_in_step(world);
	CHECK(world.follower_engine.not_wanted().empty());
	CHECK_EQ(world.follower_side.names().back(), std::string("List 1"));
}

TEST(follower_a_deleted_mirror_comes_back_by_itself_when_set_so) {
	World world;
	sync(world, 3);
	world.settings.deleted_mirrors_return = true;
	world.reconfigure();
	world.user_remove("List 1");
	world.settle();
	expect_in_step(world);
	CHECK(world.follower_engine.not_wanted().empty());
	CHECK_EQ(world.follower_side.names().back(), std::string("List 1"));
}

TEST(follower_a_mirror_restored_from_the_recycler_is_wanted_again) {
	World world;
	sync(world, 3);
	world.user_remove("List 1");
	world.settle();
	CHECK_EQ(world.follower_engine.not_wanted().size(), std::size_t{1});
	world.user_restore();
	world.settle();
	expect_in_step(world);
	CHECK(world.follower_engine.not_wanted().empty());
	CHECK(world.follower_engine.take_not_wanted_changed());
	CHECK_EQ(world.follower_side.playlists.size(), std::size_t{3});
}

TEST(follower_a_copied_mirror_tag_is_removed_from_the_copy) {
	World world;
	sync(world, 3);
	LocalList copy = *world.follower_side.find("List 1");
	copy.name = "List 1 copy";
	copy.made_by_user = true;
	copy.ever_tagged = false;
	copy.entries.pop_back();
	world.follower_side.playlists.push_back(copy);
	world.follower_engine.playlists_changed();
	world.settle();
	expect_in_step(world);
	const LocalList* kept = world.follower_side.find("List 1 copy");
	CHECK(kept != nullptr && !kept->tag.has_value());
	CHECK_EQ(kept->entries.size(), std::size_t{20});
	CHECK_EQ(world.follower_side.copies, 0);
}

TEST(follower_few_deletions_happen_and_many_wait_for_an_answer) {
	World few;
	sync(few, 20);
	few.main_side.playlists.erase(few.main_side.playlists.begin(), few.main_side.playlists.begin() + 4);
	few.main_structure_changed();
	few.settle();
	expect_in_step(few);
	CHECK_EQ(few.counts.deleted, 4u);
	CHECK(few.follower_engine.pending_deletions().empty());

	World many;
	sync(many, 100);
	many.main_side.playlists.erase(many.main_side.playlists.begin(), many.main_side.playlists.begin() + 5);
	many.main_side.find("List 50")->entries.pop_back();
	many.main_changed("List 50");
	many.main_add("Added", tracks(3, 3));
	many.settle();
	CHECK_EQ(many.counts.deleted, 0u);
	CHECK_EQ(many.follower_engine.pending_deletions().size(), std::size_t{5});
	CHECK_EQ(many.follower_engine.pending_deletions().at(0).name, std::string("List 0"));
	CHECK_EQ(many.follower_side.playlists.size(), std::size_t{101});
	CHECK(mirror_of(many, "List 50")->entries == many.main_side.find("List 50")->entries);
	CHECK(mirror_of(many, "Added") != nullptr);
	many.disconnect();
	many.connect();
	many.settle();
	CHECK_EQ(many.follower_engine.pending_deletions().size(), std::size_t{5});
	many.answer_deletions(true);
	many.settle();
	expect_in_step(many);
	CHECK_EQ(many.counts.deleted, 5u);
	CHECK_EQ(many.follower_side.playlists.size(), std::size_t{96});
}

TEST(follower_more_than_a_quarter_waits_and_a_quarter_does_not) {
	World quarter;
	sync(quarter, 8);
	quarter.main_side.playlists.erase(quarter.main_side.playlists.begin(), quarter.main_side.playlists.begin() + 2);
	quarter.main_structure_changed();
	quarter.settle();
	CHECK_EQ(quarter.counts.deleted, 2u);

	World over;
	sync(over, 11);
	over.main_side.playlists.erase(over.main_side.playlists.begin(), over.main_side.playlists.begin() + 3);
	over.main_structure_changed();
	over.settle();
	CHECK_EQ(over.counts.deleted, 0u);
	CHECK_EQ(over.follower_engine.pending_deletions().size(), std::size_t{3});
}

TEST(follower_keep_them_turns_the_mirrors_into_ordinary_playlists) {
	World world;
	sync(world, 10);
	world.main_side.playlists.erase(world.main_side.playlists.begin(), world.main_side.playlists.begin() + 6);
	world.main_structure_changed();
	world.settle();
	CHECK_EQ(world.follower_engine.pending_deletions().size(), std::size_t{6});
	world.answer_deletions(false);
	world.settle();
	expect_in_step(world);
	CHECK_EQ(world.follower_side.playlists.size(), std::size_t{10});
	CHECK_EQ(world.counts.deleted, 0u);
	CHECK(!world.follower_side.find("List 0")->tag.has_value());
	CHECK(world.follower_side.find("List 0")->entries == tracks(20, 1));
	CHECK(world.follower_engine.pending_deletions().empty());
	world.main_structure_changed();
	world.settle();
	CHECK_EQ(world.follower_side.playlists.size(), std::size_t{10});
}

TEST(follower_a_waiting_question_stays_until_answered_or_moot) {
	World world;
	sync(world, 40);
	std::vector<fakes::MainList> removed(world.main_side.playlists.begin(), world.main_side.playlists.begin() + 6);
	world.main_side.playlists.erase(world.main_side.playlists.begin(), world.main_side.playlists.begin() + 6);
	world.main_structure_changed();
	world.settle();
	CHECK_EQ(world.follower_engine.pending_deletions().size(), std::size_t{6});
	world.main_side.playlists.push_back(removed[0]);
	world.main_side.playlists.push_back(removed[1]);
	world.main_structure_changed();
	world.settle();
	CHECK_EQ(world.follower_engine.pending_deletions().size(), std::size_t{4});
	CHECK_EQ(world.counts.deleted, 0u);
	for (std::size_t i = 2; i < 6; ++i) world.main_side.playlists.push_back(removed[i]);
	world.main_structure_changed();
	world.settle();
	expect_in_step(world);
	CHECK(world.follower_engine.pending_deletions().empty());
	CHECK_EQ(world.counts.deleted, 0u);
	world.main_side.playlists.pop_back();
	world.main_structure_changed();
	world.settle();
	expect_in_step(world);
	CHECK_EQ(world.counts.deleted, 1u);
}

TEST(follower_an_answer_does_not_cover_deletions_that_came_later) {
	World world;
	sync(world, 40);
	world.main_side.playlists.erase(world.main_side.playlists.begin(), world.main_side.playlists.begin() + 6);
	world.main_structure_changed();
	world.settle();
	world.answer_deletions(true);
	world.main_side.playlists.erase(world.main_side.playlists.begin(), world.main_side.playlists.begin() + 6);
	world.main_structure_changed();
	world.settle();
	CHECK_EQ(world.counts.deleted, 6u);
	CHECK_EQ(world.follower_engine.pending_deletions().size(), std::size_t{6});
	CHECK_EQ(world.follower_engine.pending_deletions().at(0).name, std::string("List 6"));
	world.answer_deletions(true);
	world.settle();
	expect_in_step(world);
	CHECK_EQ(world.counts.deleted, 12u);
}

TEST(follower_a_mirror_with_unsplit_edits_is_copied_before_it_is_deleted) {
	World world;
	split_everything(world);
	sync(world, 8);
	auto edited = tracks(22, 3);
	edited.push_back({"file://kept", 0});
	world.user_edit("List 2", edited);
	world.main_side.playlists.erase(world.main_side.playlists.begin() + 2);
	world.main_structure_changed();
	world.run();
	world.settle();
	expect_in_step(world, world.follower_side.copies);
	CHECK(world.follower_side.find("List 2") == nullptr);
	const LocalList* copy = world.follower_side.find("List 2 (local)");
	CHECK(copy != nullptr && copy->entries == edited);
}

TEST(follower_a_large_playlist_is_applied_in_bounded_steps) {
	World world;
	world.main_add("Big", tracks(15000, 5));
	world.connect();
	world.settle();
	expect_in_step(world);
	CHECK(world.follower_side.largest_prepare <= kPrepareChunk);
	CHECK(world.follower_side.prepares >= 4);
	CHECK_EQ(world.most_prepares_in_a_step, 1);
	CHECK_EQ(world.follower_side.replaces, 1);

	auto& big = *world.main_side.find("Big");
	big.entries.insert(big.entries.begin() + 7000, {"file://one more", 0});
	world.main_changed("Big");
	world.settle();
	expect_in_step(world);
	CHECK_EQ(world.follower_side.last_inserted, std::size_t{1});
	CHECK_EQ(world.follower_side.last_removed, std::size_t{0});
}

TEST(follower_refusals_from_foobar2000_are_survived_and_retried) {
	for (int kind = 0; kind < 5; ++kind) {
		World world;
		split_everything(world);
		sync(world, 4);
		fakes::FollowerSide& side = world.follower_side;
		bool& flag = kind == 0 ? side.refuse_create : kind == 1 ? side.refuse_rename : kind == 2 ? side.refuse_replace : kind == 3 ? side.refuse_remove : side.refuse_copy;
		flag = true;
		world.main_add("New", tracks(5, 40));
		world.main_side.find("List 1")->name = "Renamed";
		world.main_side.find("List 2")->entries.push_back({"file://x", 0});
		world.main_changed("List 2");
		world.main_side.playlists.erase(world.main_side.playlists.begin());
		auto edited = tracks(23, 4);
		edited.pop_back();
		world.user_edit("List 3", edited);
		world.main_structure_changed();
		for (int round = 0; round < 5; ++round) {
			world.settle();
			world.follower_engine.retry_timer_fired();
		}
		world.settle();
		CHECK(side.violations.empty());
		const std::size_t expected_sizes[] = {4, 5, 5, 6, 4};
		CHECK_EQ(side.playlists.size(), expected_sizes[kind]);
		CHECK_EQ(side.copies, kind == 4 ? 0 : 1);
		CHECK(world.follower_engine.take_retry_wanted());
		flag = false;
		world.follower_engine.retry_timer_fired();
		world.settle();
		world.follower_engine.retry_timer_fired();
		world.settle();
		expect_in_step(world, world.follower_side.copies);
		CHECK_EQ(side.copies, 1);
		CHECK(side.find("List 3 (local)") != nullptr && side.find("List 3 (local)")->entries == edited);
	}
}

TEST(follower_a_refused_rename_back_never_piles_up_copies) {
	World world;
	split_everything(world);
	sync(world, 2);
	world.follower_side.refuse_rename = true;
	world.user_rename("List 1", "Mine now");
	for (int round = 0; round < 20; ++round) {
		world.settle();
		world.follower_engine.retry_timer_fired();
		world.main_structure_changed();
	}
	CHECK_EQ(world.follower_side.copies, 1);
	CHECK_EQ(world.follower_side.playlists.size(), std::size_t{3});
	world.follower_side.refuse_rename = false;
	world.follower_engine.retry_timer_fired();
	world.settle();
	expect_in_step(world, world.follower_side.copies);
	CHECK_EQ(world.follower_side.copies, 1);
}

TEST(follower_a_connection_lost_in_the_middle_leaves_mirrors_whole) {
	World world;
	sync(world, 2);
	auto& list = *world.main_side.find("List 1");
	list.entries = tracks(9000, 44);
	world.main_changed("List 1");
	const int asked = world.fetches;
	const int prepared = world.follower_side.prepares;
	while (world.follower_side.prepares == prepared && world.turn()) {
	}
	CHECK_EQ(world.fetches, asked + 1);
	CHECK_EQ(world.follower_side.prepares, prepared + 1);
	const LocalList* mirror = mirror_of(world, "List 1");
	CHECK(mirror && mirror->entries == tracks(21, 2));
	world.disconnect();
	world.run();
	mirror = mirror_of(world, "List 1");
	CHECK(mirror && mirror->entries == tracks(9000, 44));
	CHECK(world.follower_side.violations.empty());
	world.connect();
	world.settle();
	expect_in_step(world);
}

TEST(follower_a_playlist_that_vanishes_between_list_and_fetch) {
	World world;
	sync(world, 2);
	world.main_add("Short lived", tracks(5, 5));
	while (world.fetches == 2 && world.turn()) {
	}
	CHECK_EQ(world.fetches, 3);
	world.main_side.playlists.pop_back();
	while (!world.follower_engine.settled() && world.turn()) {
	}
	CHECK_EQ(world.playlists_gone, 1);
	CHECK(world.follower_side.find("Short lived") != nullptr);
	world.main_structure_changed();
	world.settle();
	world.approve_deletions = true;
	world.settle();
	expect_in_step(world);
	CHECK(world.follower_side.find("Short lived") == nullptr);
}

TEST(follower_switching_to_another_main_keeps_old_mirrors_and_pairs_by_name) {
	World world;
	sync(world, 3);
	const Id old_main = world.settings.main_id;
	world.disconnect();
	world.main_id = support::id_of(0xB2);
	world.settings.main_id = world.main_id;
	world.reconfigure();
	for (auto& list : world.main_side.playlists) list.id.reset();
	world.main_side.find("List 1")->entries.push_back({"file://differs", 0});
	world.main_engine.rescan();
	world.connect();
	world.settle();
	CHECK_EQ(world.follower_side.playlists.size(), std::size_t{3});
	CHECK_EQ(world.counts.adopted, 2u);
	CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{1});
	CHECK_EQ(world.follower_engine.clashes().at(0).name, std::string("List 1"));
	CHECK(world.follower_side.find("List 1")->tag->main_id == old_main);
	CHECK(world.follower_side.find("List 0")->tag->main_id == world.main_id);
	CHECK(world.follower_side.find("List 1")->entries == tracks(21, 2));
	CHECK(world.follower_side.violations.empty());
}

TEST(follower_random_changes_on_the_main_side_always_end_in_step) {
	support::Random random(2026);
	World world;
	world.approve_deletions = true;
	world.follower_side.playlists.push_back(own_list("Mine A", tracks(4, 90)));
	world.follower_side.playlists.push_back(own_list("Mine B", tracks(6, 91)));
	world.connect();
	int serial = 0;
	for (int round = 0; round < 400; ++round) {
		const int operations = 1 + static_cast<int>(random.below(4));
		for (int op = 0; op < operations; ++op) {
			auto& lists = world.main_side.playlists;
			const std::uint32_t kind = random.below(10);
			if (lists.empty() || kind < 2) {
				world.main_add("Generated " + std::to_string(++serial), tracks(random.below(60), random.next()));
			} else if (kind < 6) {
				auto& list = lists[random.below(static_cast<std::uint32_t>(lists.size()))];
				const std::uint32_t edit = random.below(5);
				if (edit == 0 || list.entries.empty()) list.entries.push_back({"file://added " + std::to_string(random.below(1000)), random.below(3)});
				else if (edit == 1) list.entries.erase(list.entries.begin() + random.below(static_cast<std::uint32_t>(list.entries.size())));
				else if (edit == 2) std::reverse(list.entries.begin(), list.entries.end());
				else if (edit == 3) list.entries[random.below(static_cast<std::uint32_t>(list.entries.size()))].subsong += 1;
				else list.entries = tracks(random.below(80), random.next());
				if (list.id) world.main_engine.content_changed(*list.id);
				else world.main_engine.rescan();
			} else if (kind == 6) {
				lists[random.below(static_cast<std::uint32_t>(lists.size()))].name = "Renamed " + std::to_string(++serial);
				world.main_engine.rescan();
			} else if (kind == 7) {
				lists.erase(lists.begin() + random.below(static_cast<std::uint32_t>(lists.size())));
				world.main_engine.rescan();
			} else if (kind == 8) {
				std::swap(lists[random.below(static_cast<std::uint32_t>(lists.size()))], lists[random.below(static_cast<std::uint32_t>(lists.size()))]);
				world.main_engine.rescan();
			} else {
				auto copy = lists[random.below(static_cast<std::uint32_t>(lists.size()))];
				copy.name += " copy";
				lists.insert(lists.begin() + random.below(static_cast<std::uint32_t>(lists.size() + 1)), copy);
				world.main_engine.rescan();
			}
			if (random.below(3) == 0) {
				const int turns = static_cast<int>(random.below(30));
				for (int i = 0; i < turns; ++i) world.turn();
			}
		}
		if (random.below(15) == 0) {
			world.disconnect();
			world.connect();
		}
		world.settle();
		const std::string difference = world.mirrors_differ();
		CHECK_EQ(difference, std::string());
		if (!difference.empty()) break;
	}
	CHECK(world.follower_side.violations.empty());
	CHECK(world.follower_side.playlists[0].entries == tracks(4, 90));
	CHECK(world.follower_side.playlists[1].entries == tracks(6, 91));
	CHECK_EQ(world.follower_side.playlists[0].name, std::string("Mine A"));
	CHECK_EQ(world.follower_side.copies, 0);
}

TEST(follower_random_changes_on_both_sides_lose_no_edit_and_end_in_step) {
	support::Random random(909);
	World world;
	split_everything(world);
	world.engine_clock_step = 660000;
	world.approve_deletions = true;
	for (int i = 0; i < 6; ++i) world.main_add("List " + std::to_string(i), tracks(10 + random.below(30), random.next()));
	world.connect();
	world.settle();
	std::vector<std::vector<Entry>> edits;
	for (int round = 0; round < 300; ++round) {
		auto& lists = world.main_side.playlists;
		if (random.below(2) == 0 && !lists.empty()) {
			auto& list = lists[random.below(static_cast<std::uint32_t>(lists.size()))];
			list.entries.push_back({"file://main " + std::to_string(round), 0});
			world.main_engine.content_changed(*list.id);
		}
		if (random.below(3) == 0) {
			std::vector<std::size_t> mirrors;
			for (std::size_t i = 0; i < world.follower_side.playlists.size(); ++i) {
				if (world.follower_side.playlists[i].tag) mirrors.push_back(i);
			}
			if (!mirrors.empty()) {
				auto& mirror = world.follower_side.playlists[mirrors[random.below(static_cast<std::uint32_t>(mirrors.size()))]];
				auto changed = mirror.entries;
				changed.push_back({"file://follower " + std::to_string(round), 0});
				world.user_edit(mirror.name, changed);
				edits.push_back(changed);
			}
		}
		if (random.below(4) == 0) {
			const int turns = static_cast<int>(random.below(25));
			for (int i = 0; i < turns; ++i) world.turn();
		}
		if (random.below(20) == 0) {
			world.disconnect();
			world.settle();
			world.connect();
		}
		world.settle();
		const std::string difference = world.mirrors_differ();
		CHECK_EQ(difference, std::string());
		if (!difference.empty()) break;
	}
	CHECK(world.follower_side.violations.empty());
	CHECK_EQ(static_cast<std::size_t>(world.follower_side.copies), edits.size());
	for (const auto& edit : edits) {
		const bool kept = std::any_of(world.follower_side.playlists.begin(), world.follower_side.playlists.end(), [&edit](const LocalList& list) { return !list.tag && list.entries == edit; });
		CHECK(kept);
		if (!kept) break;
	}
}

TEST(follower_two_mirrors_that_cannot_be_split_do_not_spin) {
	World world;
	split_everything(world);
	sync(world, 3);
	world.follower_side.refuse_copy = true;
	auto first = tracks(20, 1);
	first.pop_back();
	auto second = tracks(21, 2);
	second.pop_back();
	world.user_edit("List 0", first);
	world.user_edit("List 1", second);
	world.follower_engine.edit_timer_fired();
	int turns = 0;
	while (world.turn() && turns < 100000) ++turns;
	CHECK(turns < 1000);
	CHECK(!world.follower_engine.has_work());
	CHECK_EQ(world.follower_side.copies, 0);
	CHECK(world.follower_engine.take_retry_wanted());
	world.follower_side.refuse_copy = false;
	world.follower_engine.retry_timer_fired();
	world.settle();
	expect_in_step(world, world.follower_side.copies);
	CHECK_EQ(world.follower_side.copies, 2);
	CHECK(world.follower_side.find("List 0 (local)")->entries == first);
	CHECK(world.follower_side.find("List 1 (local)")->entries == second);
}

TEST(follower_a_refused_tag_write_never_piles_up_copies) {
	World world;
	split_everything(world);
	sync(world, 2);
	world.follower_side.refuse_tag = true;
	auto edited = tracks(21, 2);
	edited.pop_back();
	world.user_edit("List 1", edited);
	world.main_side.find("List 1")->entries.push_back({"file://also changed", 0});
	world.main_changed("List 1");
	world.main_side.find("List 0")->name = "List 0 renamed";
	world.main_structure_changed();
	for (int round = 0; round < 10; ++round) {
		world.settle();
		world.follower_engine.retry_timer_fired();
	}
	world.settle();
	CHECK_EQ(world.follower_side.copies, 1);
	CHECK_EQ(world.follower_side.playlists.size(), std::size_t{3});
	CHECK(world.follower_side.find("List 1")->entries == edited);
	CHECK(world.follower_side.find("List 1 (local)") != nullptr && world.follower_side.find("List 1 (local)")->entries == edited);
	CHECK(world.follower_side.find("List 0") != nullptr);
	world.follower_side.refuse_tag = false;
	world.follower_engine.retry_timer_fired();
	world.settle();
	expect_in_step(world, world.follower_side.copies);
	CHECK_EQ(world.follower_side.copies, 1);
	CHECK(world.follower_side.find("List 1 (local)")->entries == edited);
}

TEST(follower_an_edit_made_after_a_refused_update_is_still_kept) {
	World world;
	split_everything(world);
	sync(world, 2);
	world.follower_side.refuse_replace = true;
	world.main_side.find("List 1")->entries.push_back({"file://from the leader", 0});
	world.main_changed("List 1");
	world.settle();
	CHECK(world.follower_side.find("List 1")->entries == tracks(21, 2));
	CHECK(!world.follower_side.find("List 1")->tag->needs_content);
	auto edited = tracks(21, 2);
	edited.push_back({"file://mine", 0});
	world.user_edit("List 1", edited);
	world.follower_side.refuse_replace = false;
	world.follower_engine.retry_timer_fired();
	world.settle();
	expect_in_step(world, world.follower_side.copies);
	CHECK_EQ(world.follower_side.copies, 1);
	CHECK(world.follower_side.find("List 1 (local)") != nullptr && world.follower_side.find("List 1 (local)")->entries == edited);
}

TEST(follower_a_half_done_change_is_finished_and_not_taken_for_an_edit) {
	World world;
	sync(world, 2);
	world.follower_side.break_replace = true;
	world.main_side.find("List 1")->entries[5] = {"file://replaced", 0};
	world.main_changed("List 1");
	world.settle();
	CHECK(world.follower_side.find("List 1")->tag->needs_content);
	CHECK_EQ(world.follower_side.find("List 1")->entries.size(), std::size_t{20});
	world.follower_side.break_replace = false;
	world.follower_engine.retry_timer_fired();
	world.settle();
	expect_in_step(world);
	CHECK_EQ(world.follower_side.copies, 0);
}

TEST(follower_an_edit_found_at_connect_that_cannot_be_split_is_tried_again) {
	World world;
	split_everything(world);
	sync(world, 2);
	world.disconnect();
	auto edited = tracks(21, 2);
	edited.erase(edited.begin() + 3);
	world.follower_side.find("List 1")->entries = edited;
	world.follower_side.refuse_copy = true;
	world.connect();
	world.settle();
	CHECK_EQ(world.follower_side.copies, 0);
	CHECK(world.follower_side.find("List 1")->entries == edited);
	world.follower_side.refuse_copy = false;
	world.follower_engine.retry_timer_fired();
	world.settle();
	expect_in_step(world, world.follower_side.copies);
	CHECK_EQ(world.follower_side.copies, 1);
	CHECK(world.follower_side.find("List 1 (local)")->entries == edited);
}

TEST(follower_replace_mine_takes_a_playlist_that_changed_since_the_question_after_a_backup_of_it) {
	World world;
	world.follower_side.playlists.push_back(own_list("Rock", tracks(10, 77)));
	world.main_add("Rock", tracks(30, 1));
	world.connect();
	world.settle();
	const Id id = world.follower_engine.clashes().at(0).id;
	world.follower_side.find("Rock")->entries.push_back({"file://added since the question", 0});
	CHECK(world.follower_engine.resolve_clash(id, ClashChoice::replace_mine));
	world.settle();
	expect_in_step(world);
	CHECK(world.follower_engine.clashes().empty());
	CHECK_EQ(world.follower_side.backups_of(BackupReason::taking_over), std::size_t{1});
	CHECK_EQ(world.follower_side.backups.back().playlists.front().entries.size(), std::size_t{11});
}

TEST(follower_an_answer_covers_only_the_deletions_that_were_shown) {
	World world;
	sync(world, 40);
	world.main_side.playlists.erase(world.main_side.playlists.begin(), world.main_side.playlists.begin() + 6);
	world.main_structure_changed();
	world.settle();
	std::vector<Id> shown;
	for (const PendingDeletion& item : world.follower_engine.pending_deletions()) shown.push_back(item.id);
	CHECK_EQ(shown.size(), std::size_t{6});
	world.main_side.playlists.erase(world.main_side.playlists.begin(), world.main_side.playlists.begin() + 5);
	world.main_structure_changed();
	world.settle();
	CHECK_EQ(world.follower_engine.pending_deletions().size(), std::size_t{11});
	world.follower_engine.resolve_deletions(true, shown);
	world.settle();
	CHECK_EQ(world.counts.deleted, 6u);
	CHECK_EQ(world.follower_engine.pending_deletions().size(), std::size_t{5});
	CHECK(world.follower_side.find("List 5") == nullptr);
	CHECK(world.follower_side.find("List 6") != nullptr);
	world.follower_engine.resolve_deletions(false, shown);
	world.settle();
	CHECK_EQ(world.follower_engine.pending_deletions().size(), std::size_t{5});
	world.answer_deletions(false);
	world.settle();
	expect_in_step(world);
	CHECK_EQ(world.counts.deleted, 6u);
	CHECK(world.follower_side.find("List 6") != nullptr && !world.follower_side.find("List 6")->tag.has_value());
}

TEST(follower_a_main_that_lost_its_ids_keeps_every_mirror) {
	World world;
	sync(world, 8);
	expect_in_step(world);
	const int creates = world.follower_side.creates;
	const int removes = world.follower_side.removes;
	const int replaces = world.follower_side.replaces;
	const int fetches = world.fetches;
	for (auto& playlist : world.main_side.playlists) playlist.id.reset();
	world.main_structure_changed();
	world.settle();
	expect_in_step(world);
	CHECK_EQ(world.follower_side.creates, creates);
	CHECK_EQ(world.follower_side.removes, removes);
	CHECK_EQ(world.follower_side.replaces, replaces);
	CHECK_EQ(world.fetches, fetches);
	CHECK_EQ(world.counts.repaired, 8u);
	CHECK_EQ(world.counts.adopted, 0u);
	CHECK(world.follower_engine.pending_deletions().empty());
	CHECK(world.follower_engine.clashes().empty());
	CHECK_EQ(world.follower_side.playlists.size(), std::size_t{8});
}

TEST(follower_a_main_that_lost_its_ids_and_changed_meanwhile_is_followed_without_duplicates) {
	World world;
	sync(world, 6);
	expect_in_step(world);
	for (auto& playlist : world.main_side.playlists) playlist.id.reset();
	world.main_side.find("List 1")->entries = tracks(9, 77);
	world.main_side.playlists.erase(world.main_side.playlists.begin());
	world.main_add("Fresh", tracks(4, 78));
	world.settle();
	expect_in_step(world);
	CHECK_EQ(world.follower_side.count_named("List 0"), 0);
	CHECK_EQ(world.follower_side.count_named("List 1"), 1);
	CHECK_EQ(world.follower_side.count_named("Fresh"), 1);
	CHECK_EQ(world.follower_side.playlists.size(), std::size_t{6});
	CHECK(world.follower_engine.pending_deletions().empty());
	const LocalList* changed = mirror_of(world, "List 1");
	CHECK(changed != nullptr);
	if (changed) CHECK(changed->entries == tracks(9, 77));
}

TEST(follower_twins_keep_their_own_content_when_the_main_loses_its_ids) {
	World world;
	world.main_add("Twin", tracks(3, 1));
	world.main_add("Twin", tracks(5, 2));
	world.main_add("Other", tracks(2, 3));
	world.connect();
	world.settle();
	expect_in_step(world);
	const int fetches = world.fetches;
	const int replaces = world.follower_side.replaces;
	for (auto& playlist : world.main_side.playlists) playlist.id.reset();
	std::swap(world.main_side.playlists[0], world.main_side.playlists[1]);
	world.main_structure_changed();
	world.settle();
	expect_in_step(world);
	CHECK_EQ(world.fetches, fetches);
	CHECK_EQ(world.follower_side.replaces, replaces);
	CHECK_EQ(world.follower_side.count_named("Twin"), 2);
	CHECK_EQ(world.follower_side.playlists.size(), std::size_t{3});
}

TEST(follower_a_mirror_deleted_here_stays_gone_when_the_main_loses_its_ids) {
	World world;
	sync(world, 4);
	world.user_remove("List 2");
	world.settle();
	CHECK(mirror_of(world, "List 2") == nullptr);
	for (auto& playlist : world.main_side.playlists) playlist.id.reset();
	world.main_structure_changed();
	world.settle();
	CHECK_EQ(world.follower_side.count_named("List 2"), 0);
	CHECK_EQ(world.follower_side.playlists.size(), std::size_t{3});
	CHECK_EQ(world.follower_engine.not_wanted().size(), std::size_t{1});
	if (world.follower_engine.not_wanted().size() == 1) CHECK(world.follower_engine.not_wanted()[0].id == *world.main_side.find("List 2")->id);
	CHECK(world.follower_engine.pending_deletions().empty());
}

TEST(follower_a_playlist_the_main_cannot_send_keeps_its_mirror_as_it_is) {
	World world;
	sync(world, 3);
	expect_in_step(world);
	const LocalList* before = mirror_of(world, "List 1");
	CHECK(before != nullptr);
	if (!before) return;
	const std::vector<Entry> kept = before->entries;
	const int removes = world.follower_side.removes;
	const int replaces = world.follower_side.replaces;
	world.main_side.find("List 1")->entries.push_back({std::string(kMaxPathBytes + 1, 'x'), 0});
	world.main_changed("List 1");
	world.settle();
	world.disconnect();
	world.connect();
	world.settle();
	const LocalList* held = mirror_of(world, "List 1");
	CHECK(held != nullptr);
	if (held) CHECK(held->entries == kept);
	CHECK_EQ(world.follower_side.removes, removes);
	CHECK_EQ(world.follower_side.replaces, replaces);
	CHECK(world.follower_engine.pending_deletions().empty());
	CHECK_EQ(world.mirrors_differ(), std::string());
	world.main_side.find("List 1")->entries.back() = Entry{"file://D:\\Music\\fixed.flac", 0};
	world.main_changed("List 1");
	world.settle();
	expect_in_step(world);
	const LocalList* fixed = mirror_of(world, "List 1");
	CHECK(fixed && fixed->entries.size() == kept.size() + 1);
}

TEST(follower_a_playlist_the_main_cannot_send_is_not_created_here) {
	World world;
	world.main_add("Good", tracks(3, 1));
	world.main_add("Bad", tracks(3, 2));
	world.main_side.find("Bad")->entries.push_back({std::string(kMaxPathBytes + 1, 'x'), 0});
	world.connect();
	world.settle();
	expect_in_step(world);
	CHECK_EQ(world.follower_side.count_named("Good"), 1);
	CHECK_EQ(world.follower_side.count_named("Bad"), 0);
	CHECK(world.follower_engine.clashes().empty());
}

TEST(follower_an_empty_playlist_of_the_same_name_becomes_the_mirror) {
	World world;
	world.follower_side.playlists.push_back(own_list("Rock", {}));
	world.follower_side.playlists.push_back(own_list("Jazz", tracks(2, 9)));
	world.main_add("Rock", tracks(4, 1));
	world.main_add("Jazz", tracks(5, 2));
	world.connect();
	world.settle();
	CHECK_EQ(world.follower_side.count_named("Rock"), 1);
	const LocalList* rock = mirror_of(world, "Rock");
	CHECK(rock != nullptr);
	if (rock) CHECK(rock->entries == tracks(4, 1));
	CHECK_EQ(world.follower_side.creates, 0);
	CHECK_EQ(world.counts.adopted, 1u);
	CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{1});
	if (world.follower_engine.clashes().size() == 1) CHECK_EQ(world.follower_engine.clashes()[0].name, std::string("Jazz"));
	CHECK(world.follower_side.find("Jazz") && world.follower_side.find("Jazz")->entries == tracks(2, 9));
}

namespace {

std::size_t log_lines_with(const World& world, const std::string& text) {
	return static_cast<std::size_t>(std::count_if(world.log.begin(), world.log.end(), [&text](const std::string& line) { return line.find(text) != std::string::npos; }));
}

const fakes::Backup* last_backup(const World& world, BackupReason reason) {
	for (auto it = world.follower_side.backups.rbegin(); it != world.follower_side.backups.rend(); ++it) {
		if (it->reason == reason) return &*it;
	}
	return nullptr;
}

bool backup_holds(const fakes::Backup* backup, const std::string& name, const std::vector<Entry>& entries) {
	if (!backup) return false;
	return std::any_of(backup->playlists.begin(), backup->playlists.end(), [&](const LocalList& list) { return list.name == name && list.entries == entries; });
}

}

TEST(follower_that_starts_following_saves_every_playlist_before_changing_anything) {
	World world;
	world.follower_side.playlists.push_back(own_list("Mine", tracks(5, 50)));
	world.follower_side.playlists.push_back(own_list("Same", tracks(6, 2)));
	world.follower_side.playlists.push_back(own_list("Rock", tracks(7, 77)));
	world.follower_side.playlists.push_back(own_list("Empty here", {}));
	world.main_add("Rock", tracks(30, 1));
	world.main_add("Same", tracks(6, 2));
	world.main_add("Jazz", tracks(8, 3));
	world.main_add("Empty here", tracks(3, 4));
	world.follower_side.first_backup_expected = true;
	world.follower_side.hold_backups = true;
	world.follower_engine.require_first_backup();
	world.connect();
	world.settle();
	CHECK_EQ(world.follower_side.changes(), 0);
	CHECK_EQ(world.follower_side.backups.size(), std::size_t{1});
	const fakes::Backup* first = last_backup(world, BackupReason::started_following);
	CHECK(first != nullptr);
	if (first) CHECK_EQ(first->playlists.size(), std::size_t{4});
	CHECK(backup_holds(first, "Mine", tracks(5, 50)));
	CHECK(backup_holds(first, "Rock", tracks(7, 77)));
	CHECK(backup_holds(first, "Empty here", {}));
	CHECK(world.follower_engine.waiting_for_first_backup());
	CHECK(!world.follower_engine.settled());
	CHECK(!world.follower_engine.has_work());
	CHECK(!world.follower_engine.take_first_backup_written());
	CHECK_EQ(world.fetches, 0);
	for (int i = 0; i < 5; ++i) world.follower_engine.step();
	CHECK_EQ(world.follower_side.changes(), 0);
	CHECK_EQ(world.follower_side.backups.size(), std::size_t{1});
	world.follower_side.hold_backups = false;
	world.follower_side.finish_backups(true);
	world.settle();
	CHECK(world.follower_engine.take_first_backup_written());
	CHECK(!world.follower_engine.take_first_backup_written());
	CHECK(!world.follower_engine.waiting_for_first_backup());
	CHECK(world.follower_side.violations.empty());
	if (!world.follower_side.violations.empty()) CHECK_EQ(world.follower_side.violations.front(), std::string());
	CHECK(mirror_of(world, "Jazz") != nullptr);
	CHECK(mirror_of(world, "Same") != nullptr);
	CHECK(mirror_of(world, "Empty here") != nullptr);
	CHECK(world.follower_side.find("Mine") && world.follower_side.find("Mine")->entries == tracks(5, 50));
	CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{1});
	world.disconnect();
	world.connect();
	world.settle();
	CHECK_EQ(world.follower_side.backups_of(BackupReason::started_following), std::size_t{1});
}

TEST(follower_whose_first_backup_cannot_be_saved_changes_nothing_and_tries_again) {
	for (const bool refuse : {false, true}) {
		World world;
		world.follower_side.playlists.push_back(own_list("Same", tracks(6, 2)));
		world.main_add("Same", tracks(6, 2));
		world.main_add("Jazz", tracks(8, 3));
		world.follower_side.first_backup_expected = true;
		if (refuse) world.follower_side.refuse_backups = true;
		else world.follower_side.fail_backups = true;
		world.follower_engine.require_first_backup();
		world.connect();
		world.settle();
		CHECK_EQ(world.follower_side.changes(), 0);
		CHECK(world.follower_engine.backup_failing());
		CHECK(world.follower_engine.waiting_for_first_backup());
		CHECK(!world.follower_engine.settled());
		CHECK(!world.follower_engine.has_work());
		for (int i = 0; i < 5; ++i) world.follower_engine.step();
		CHECK_EQ(world.follower_side.changes(), 0);
		CHECK(world.follower_engine.take_retry_wanted());
		CHECK_EQ(log_lines_with(world, "could not be saved"), std::size_t{1});
		world.follower_engine.retry_timer_fired();
		world.settle();
		CHECK_EQ(world.follower_side.changes(), 0);
		CHECK_EQ(log_lines_with(world, "could not be saved"), std::size_t{1});
		world.follower_side.refuse_backups = false;
		world.follower_side.fail_backups = false;
		world.follower_engine.retry_timer_fired();
		world.settle();
		CHECK(!world.follower_engine.backup_failing());
		CHECK(world.follower_engine.take_first_backup_written());
		CHECK(mirror_of(world, "Jazz") != nullptr);
		CHECK(mirror_of(world, "Same") != nullptr);
		expect_in_step(world);
	}
}

TEST(follower_saves_mirrors_before_deleting_them) {
	World world;
	sync(world, 8);
	const std::vector<Entry> gone = world.main_side.playlists[3].entries;
	world.main_side.playlists.erase(world.main_side.playlists.begin() + 3);
	world.follower_side.hold_backups = true;
	world.main_structure_changed();
	world.settle();
	CHECK(world.follower_side.find("List 3") != nullptr);
	CHECK_EQ(world.follower_side.removes, 0);
	const fakes::Backup* before = last_backup(world, BackupReason::deleting_mirrors);
	CHECK(before != nullptr);
	if (before) CHECK_EQ(before->playlists.size(), std::size_t{1});
	CHECK(backup_holds(before, "List 3", gone));
	CHECK(!world.follower_engine.settled());
	world.follower_side.hold_backups = false;
	world.follower_side.finish_backups(true);
	world.settle();
	CHECK(world.follower_side.find("List 3") == nullptr);
	CHECK_EQ(world.counts.deleted, 1u);
	expect_in_step(world);
}

TEST(follower_keeps_mirrors_whose_backup_failed_and_deletes_them_later_without_asking_again) {
	World world;
	sync(world, 40);
	world.main_side.playlists.erase(world.main_side.playlists.begin(), world.main_side.playlists.begin() + 6);
	world.main_structure_changed();
	world.settle();
	CHECK_EQ(world.follower_engine.pending_deletions().size(), std::size_t{6});
	world.follower_side.fail_backups = true;
	world.answer_deletions(true);
	world.settle();
	CHECK_EQ(world.counts.deleted, 0u);
	CHECK_EQ(world.follower_side.removes, 0);
	CHECK(world.follower_side.find("List 0") != nullptr);
	CHECK(world.follower_engine.pending_deletions().empty());
	CHECK(world.follower_engine.backup_failing());
	CHECK_EQ(log_lines_with(world, "the leader deleted could not be saved"), std::size_t{1});
	CHECK(world.follower_engine.take_retry_wanted());
	world.follower_engine.retry_timer_fired();
	world.settle();
	CHECK_EQ(world.counts.deleted, 0u);
	CHECK(world.follower_engine.pending_deletions().empty());
	CHECK_EQ(log_lines_with(world, "the leader deleted could not be saved"), std::size_t{1});
	world.follower_side.fail_backups = false;
	world.follower_engine.retry_timer_fired();
	world.settle();
	CHECK_EQ(world.counts.deleted, 6u);
	CHECK(world.follower_engine.pending_deletions().empty());
	CHECK(!world.follower_engine.backup_failing());
	expect_in_step(world);
}

TEST(follower_keeps_mirrors_whose_backup_failed_and_deletes_them_later_without_asking_again_after_small_rounds) {
	World world;
	sync(world, 40);
	world.follower_side.fail_backups = true;
	world.main_side.playlists.erase(world.main_side.playlists.begin(), world.main_side.playlists.begin() + 3);
	world.main_structure_changed();
	world.settle();
	CHECK_EQ(world.counts.deleted, 0u);
	CHECK(world.follower_engine.pending_deletions().empty());
	CHECK(world.follower_engine.backup_failing());
	world.main_side.playlists.erase(world.main_side.playlists.begin(), world.main_side.playlists.begin() + 3);
	world.main_structure_changed();
	world.settle();
	CHECK(world.follower_engine.pending_deletions().empty());
	world.follower_side.fail_backups = false;
	world.follower_engine.retry_timer_fired();
	world.settle();
	CHECK(world.follower_engine.pending_deletions().empty());
	CHECK_EQ(world.counts.deleted, 6u);
	CHECK(!world.follower_engine.backup_failing());
	expect_in_step(world);
}

TEST(follower_saves_its_own_playlists_before_taking_them_over) {
	World world;
	world.follower_side.playlists.push_back(own_list("Same", tracks(6, 2)));
	world.follower_side.playlists.push_back(own_list("Empty here", {}));
	world.main_add("Same", tracks(6, 2));
	world.main_add("Empty here", tracks(4, 1));
	world.follower_side.hold_backups = true;
	world.connect();
	world.settle();
	CHECK(!world.follower_side.find("Same")->tag.has_value());
	CHECK(!world.follower_side.find("Empty here")->tag.has_value());
	CHECK(world.follower_side.find("Empty here")->entries.empty());
	const fakes::Backup* before = last_backup(world, BackupReason::taking_over);
	CHECK(before != nullptr);
	CHECK(backup_holds(before, "Same", tracks(6, 2)));
	CHECK(backup_holds(before, "Empty here", {}));
	world.follower_side.hold_backups = false;
	world.follower_side.finish_backups(true);
	world.settle();
	CHECK_EQ(world.counts.adopted, 2u);
	CHECK_EQ(world.follower_side.creates, 0);
	CHECK(world.follower_side.find("Empty here")->entries == tracks(4, 1));
	CHECK_EQ(world.follower_side.backups_of(BackupReason::taking_over), std::size_t{1});
	expect_in_step(world);
}

TEST(follower_replace_mine_saves_the_playlist_before_replacing_it) {
	World world;
	world.follower_side.playlists.push_back(own_list("Rock", tracks(10, 77)));
	world.main_add("Rock", tracks(30, 1));
	world.connect();
	world.settle();
	CHECK(world.follower_side.backups.empty());
	const Id id = world.follower_engine.clashes().at(0).id;
	world.follower_side.hold_backups = true;
	CHECK(world.follower_engine.resolve_clash(id, ClashChoice::replace_mine));
	world.settle();
	CHECK(world.follower_side.playlists[0].entries == tracks(10, 77));
	CHECK(!world.follower_side.playlists[0].tag.has_value());
	CHECK(backup_holds(last_backup(world, BackupReason::taking_over), "Rock", tracks(10, 77)));
	CHECK(world.follower_engine.clashes().empty());
	world.follower_side.hold_backups = false;
	world.follower_side.finish_backups(true);
	world.settle();
	CHECK_EQ(world.follower_side.playlists.size(), std::size_t{1});
	CHECK(world.follower_side.playlists[0].entries == tracks(30, 1));
	expect_in_step(world);
}

TEST(follower_does_not_take_over_a_playlist_changed_while_its_backup_was_saved) {
	World world;
	world.follower_side.playlists.push_back(own_list("Same", tracks(6, 2)));
	world.main_add("Same", tracks(6, 2));
	world.follower_side.hold_backups = true;
	world.connect();
	world.settle();
	world.follower_side.find("Same")->entries.push_back({"file://added while saving", 0});
	world.follower_engine.playlists_changed();
	world.follower_side.hold_backups = false;
	world.follower_side.finish_backups(true);
	world.settle();
	CHECK(!world.follower_side.find("Same")->tag.has_value());
	CHECK_EQ(world.follower_side.find("Same")->entries.size(), std::size_t{7});
	CHECK_EQ(world.counts.adopted, 0u);
	CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{1});
	CHECK(world.follower_side.violations.empty());
}

TEST(follower_leaves_its_playlists_alone_when_their_backup_fails_and_takes_them_over_later) {
	World world;
	world.follower_side.playlists.push_back(own_list("Same", tracks(6, 2)));
	world.main_add("Same", tracks(6, 2));
	world.follower_side.fail_backups = true;
	world.connect();
	world.settle();
	CHECK(!world.follower_side.find("Same")->tag.has_value());
	CHECK_EQ(world.follower_side.count_named("Same"), 1);
	CHECK_EQ(world.follower_side.changes(), 0);
	CHECK_EQ(log_lines_with(world, "not taken over yet"), std::size_t{1});
	CHECK(world.follower_engine.take_retry_wanted());
	world.follower_side.fail_backups = false;
	world.follower_engine.retry_timer_fired();
	world.settle();
	CHECK_EQ(world.counts.adopted, 1u);
	CHECK_EQ(world.follower_side.count_named("Same"), 1);
	expect_in_step(world);
}

TEST(follower_two_playlists_of_one_name_taken_over_pair_in_order_after_one_backup) {
	World world;
	world.follower_side.playlists.push_back(own_list("Same", tracks(5, 1)));
	world.follower_side.playlists.push_back(own_list("Same", tracks(6, 2)));
	world.follower_side.playlists.push_back(own_list("Same", tracks(9, 9)));
	world.main_add("Same", tracks(5, 1));
	world.main_add("Same", tracks(6, 2));
	world.main_add("Same", tracks(7, 3));
	world.connect();
	world.settle();
	CHECK_EQ(world.follower_side.backups_of(BackupReason::taking_over), std::size_t{1});
	CHECK_EQ(world.counts.adopted, 2u);
	CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{1});
	if (world.follower_engine.clashes().size() == 1) CHECK_EQ(world.follower_engine.clashes()[0].local_entries, std::size_t{9});
	CHECK(world.follower_side.playlists[0].tag && world.follower_side.playlists[0].tag->playlist_id == *world.main_side.playlists[0].id);
	CHECK(world.follower_side.playlists[1].tag && world.follower_side.playlists[1].tag->playlist_id == *world.main_side.playlists[1].id);
	CHECK(!world.follower_side.playlists[2].tag.has_value());
	if (world.follower_engine.clashes().empty()) return;
	const Id id = world.follower_engine.clashes().at(0).id;
	CHECK(world.follower_engine.resolve_clash(id, ClashChoice::replace_mine));
	world.settle();
	CHECK(world.follower_side.playlists[2].entries == tracks(7, 3));
	expect_in_step(world);
}

TEST(follower_saves_a_mirror_only_once_while_foobar_refuses_to_delete_it) {
	World world;
	sync(world, 8);
	world.main_side.playlists.erase(world.main_side.playlists.begin() + 3);
	world.follower_side.refuse_remove = true;
	world.main_structure_changed();
	world.settle();
	CHECK(world.follower_side.find("List 3") != nullptr);
	CHECK_EQ(world.follower_side.backups_of(BackupReason::deleting_mirrors), std::size_t{1});
	for (int retry = 0; retry < 5; ++retry) {
		CHECK(world.follower_engine.take_retry_wanted());
		world.follower_engine.retry_timer_fired();
		world.settle();
	}
	CHECK_EQ(world.follower_side.backups_of(BackupReason::deleting_mirrors), std::size_t{1});
	world.follower_side.refuse_remove = false;
	world.follower_engine.retry_timer_fired();
	world.settle();
	CHECK(world.follower_side.find("List 3") == nullptr);
	CHECK_EQ(world.follower_side.backups_of(BackupReason::deleting_mirrors), std::size_t{1});
	expect_in_step(world);
}

TEST(follower_saves_a_mirror_again_when_it_changed_since_its_last_backup) {
	World world;
	split_everything(world);
	sync(world, 8);
	world.main_side.playlists.erase(world.main_side.playlists.begin() + 3);
	world.follower_side.refuse_remove = true;
	world.main_structure_changed();
	world.settle();
	CHECK_EQ(world.follower_side.backups_of(BackupReason::deleting_mirrors), std::size_t{1});
	auto edited = world.follower_side.find("List 3")->entries;
	edited.push_back({"file://added before the delete", 0});
	world.user_edit("List 3", edited);
	world.follower_side.refuse_remove = false;
	world.settle();
	world.follower_engine.retry_timer_fired();
	world.settle();
	CHECK(world.follower_side.find("List 3") == nullptr);
	CHECK(world.follower_side.find("List 3 (local)") != nullptr);
	CHECK_EQ(world.follower_side.backups_of(BackupReason::deleting_mirrors), std::size_t{2});
	CHECK(backup_holds(last_backup(world, BackupReason::deleting_mirrors), "List 3", edited));
	expect_in_step(world, world.follower_side.copies);
}

TEST(follower_saves_its_playlist_only_once_while_foobar_refuses_to_mark_it) {
	World world;
	world.follower_side.playlists.push_back(own_list("Same", tracks(6, 2)));
	world.main_add("Same", tracks(6, 2));
	world.follower_side.refuse_tag = true;
	world.connect();
	world.settle();
	CHECK_EQ(world.follower_side.backups_of(BackupReason::taking_over), std::size_t{1});
	for (int retry = 0; retry < 5; ++retry) {
		CHECK(world.follower_engine.take_retry_wanted());
		world.follower_engine.retry_timer_fired();
		world.settle();
	}
	CHECK_EQ(world.follower_side.backups_of(BackupReason::taking_over), std::size_t{1});
	CHECK(!world.follower_side.find("Same")->tag.has_value());
	world.follower_side.refuse_tag = false;
	world.follower_engine.retry_timer_fired();
	world.settle();
	CHECK_EQ(world.counts.adopted, 1u);
	CHECK_EQ(world.follower_side.backups_of(BackupReason::taking_over), std::size_t{1});
	expect_in_step(world);
}
