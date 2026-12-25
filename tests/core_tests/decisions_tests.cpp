#include "test.h"

#include "fakes.h"
#include "support.h"

#include <algorithm>
#include <string>
#include <vector>

using namespace unison;
using fakes::add_others;
using fakes::leader_sets;
using fakes::LocalList;
using fakes::mirror;
using fakes::own_list;
using fakes::songs;
using fakes::status_of;
using fakes::World;

namespace {

Id leaders_id(World& world, const std::string& name) {
	const auto* list = world.main_side.find(name);
	CHECK(list && list->id);
	return list && list->id ? *list->id : Id();
}

void ask_about(World& world, std::vector<Entry> mine, std::vector<Entry> theirs) {
	world.follower_side.playlists.push_back(own_list("Mix", std::move(mine)));
	world.main_add("Mix", std::move(theirs));
	add_others(world);
	world.connect();
	world.settle();
	CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{1});
}

const Clash& question(World& world) {
	static const Clash none;
	CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{1});
	return world.follower_engine.clashes().empty() ? none : world.follower_engine.clashes().front();
}

void check_clean(World& world) {
	CHECK(world.follower_side.violations.empty());
	if (!world.follower_side.violations.empty()) CHECK_EQ(world.follower_side.violations.front(), std::string());
}

bool logged(const World& world, const std::string& part) {
	return std::any_of(world.log.begin(), world.log.end(), [&part](const std::string& line) { return line.find(part) != std::string::npos; });
}

}

TEST(decision_playlists_are_compared_only_while_someone_looks) {
	World world;
	ask_about(world, songs({"1", "2", "3", "mine"}), songs({"1", "2", "3", "x", "y"}));
	CHECK(!question(world).compared);
	const int fetches = world.fetches;
	world.settle();
	CHECK_EQ(world.fetches, fetches);
	world.follower_engine.compare_waiting(true);
	world.settle();
	CHECK_EQ(world.fetches, fetches + 1);
	CHECK(question(world).compared);
	CHECK_EQ(question(world).only_here, std::size_t{1});
	CHECK_EQ(question(world).only_on_leader, std::size_t{2});
	CHECK(world.follower_side.find("Mix")->entries == songs({"1", "2", "3", "mine"}));
	CHECK(!world.follower_side.find("Mix")->tag);
	world.follower_engine.playlists_changed();
	world.settle();
	CHECK(question(world).compared);
	CHECK_EQ(world.fetches, fetches + 1);
}

TEST(decision_playlists_with_the_same_tracks_in_another_order_are_told_as_such) {
	World world;
	ask_about(world, songs({"1", "2", "2", "3"}), songs({"3", "2", "1", "2"}));
	world.follower_engine.compare_waiting(true);
	world.settle();
	CHECK(question(world).compared);
	CHECK_EQ(question(world).only_here, std::size_t{0});
	CHECK_EQ(question(world).only_on_leader, std::size_t{0});
}

TEST(decision_playlists_are_compared_again_after_an_edit_or_a_change_on_the_leader) {
	World world;
	ask_about(world, songs({"1", "2"}), songs({"1", "x"}));
	world.follower_engine.compare_waiting(true);
	world.settle();
	CHECK_EQ(question(world).only_here, std::size_t{1});
	world.user_edit("Mix", songs({"1", "2", "3"}));
	world.settle();
	CHECK(question(world).compared);
	CHECK_EQ(question(world).only_here, std::size_t{2});
	leader_sets(world, "Mix", songs({"1", "2", "x", "y"}));
	CHECK(question(world).compared);
	CHECK_EQ(question(world).only_here, std::size_t{1});
	CHECK_EQ(question(world).only_on_leader, std::size_t{2});
	check_clean(world);
}

TEST(decision_a_playlist_the_leader_cannot_hand_over_is_asked_for_once) {
	World world;
	ask_about(world, songs({"1", "2"}), songs({"1", "x"}));
	world.main_side.find("Mix")->id.reset();
	const int fetches = world.fetches;
	world.follower_engine.compare_waiting(true);
	for (int i = 0; i < 1000 && world.turn(); ++i) {
	}
	CHECK_EQ(world.fetches, fetches + 1);
	CHECK_EQ(world.playlists_gone, 1);
	CHECK(!question(world).compared);
}

TEST(decision_an_update_of_a_mirror_goes_before_comparing) {
	World world;
	ask_about(world, songs({"1", "2"}), songs({"1", "x"}));
	world.follower_engine.compare_waiting(true);
	world.main_side.find("Jazz")->entries = songs({"new"});
	world.main_changed("Jazz");
	world.settle();
	CHECK(mirror(world, "Jazz")->entries == songs({"new"}));
	CHECK(question(world).compared);
}

TEST(decision_answers_go_to_the_playlist_that_was_asked_about) {
	World world;
	world.follower_side.playlists.push_back(own_list("Mix", songs({"other"})));
	world.follower_side.playlists.push_back(own_list("Mix", songs({"asked"})));
	world.follower_side.playlists.push_back(own_list("Mix", songs({"third"})));
	world.main_add("Mix", songs({"a", "b"}));
	add_others(world);
	world.connect();
	world.settle();
	const Id id = leaders_id(world, "Mix");
	const auto asked = world.follower_engine.row_of_waiting(id);
	CHECK(asked.has_value());
	if (!asked) return;
	const std::vector<Entry> content = world.follower_side.playlists[*asked].entries;
	world.user_move(*asked, *asked == 0 ? 2 : 0);
	const auto moved = world.follower_engine.row_of_waiting(id);
	CHECK(moved.has_value());
	if (moved) CHECK(world.follower_side.playlists[*moved].entries == content);
	CHECK(world.follower_engine.resolve_clash(id, ClashChoice::keep_mine));
	const LocalList* renamed = world.follower_side.find("Mix (local)");
	CHECK(renamed && renamed->entries == content);
	CHECK(!world.follower_engine.row_of_waiting(id).has_value());
}

TEST(decision_nothing_is_answered_when_it_is_not_clear_which_playlist_was_asked_about) {
	World world;
	world.follower_side.playlists.push_back(own_list("Mix", songs({"one"})));
	world.follower_side.playlists.push_back(own_list("Mix", songs({"two"})));
	world.main_add("Mix", songs({"a", "b"}));
	add_others(world);
	world.connect();
	world.settle();
	const Id id = leaders_id(world, "Mix");
	world.follower_side.playlists[0].entries = songs({"one", "more"});
	world.follower_side.playlists[1].entries = songs({"two", "more"});
	CHECK(!world.follower_engine.row_of_waiting(id).has_value());
	CHECK(!world.follower_engine.resolve_clash(id, ClashChoice::replace_mine));
	world.settle();
	CHECK(world.follower_side.find("Mix")->entries == songs({"one", "more"}));
	CHECK_EQ(world.follower_side.count_named("Mix"), 2);
	check_clean(world);
}

TEST(detach_leaves_the_playlist_as_it_is_and_stops_following) {
	World world;
	world.main_add("Rock", songs({"a", "b", "c"}));
	add_others(world);
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"a", "c"}));
	world.settle();
	const Id id = leaders_id(world, "Rock");
	CHECK_EQ(world.follower_engine.detach({id}), std::size_t{1});
	CHECK(world.follower_engine.take_not_wanted_changed());
	world.settle();
	leader_sets(world, "Rock", songs({"a", "b", "c", "d"}));
	const LocalList* rock = world.follower_side.find("Rock");
	CHECK(rock && !rock->tag && rock->entries == songs({"a", "c"}));
	CHECK_EQ(world.follower_side.count_named("Rock"), 1);
	CHECK(status_of(world, "Rock") == MirrorStatus::own);
	CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{0});
	CHECK_EQ(world.follower_engine.not_wanted_now().size(), std::size_t{1});
	CHECK_EQ(world.follower_engine.detach({id}), std::size_t{0});
	CHECK(logged(world, "Mirror again undoes that"));
	check_clean(world);
}

TEST(detach_ends_with_mirror_again_which_asks_when_the_tracks_differ) {
	World world;
	world.main_add("Rock", songs({"a", "b", "c"}));
	world.main_add("Same", songs({"s"}));
	add_others(world);
	world.connect();
	world.settle();
	const Id rock = leaders_id(world, "Rock");
	const Id same = leaders_id(world, "Same");
	CHECK_EQ(world.follower_engine.detach({rock, same}), std::size_t{2});
	world.settle();
	world.user_edit("Rock", songs({"a", "mine"}));
	world.settle();
	world.follower_engine.mirror_again(rock);
	world.follower_engine.mirror_again(same);
	world.settle();
	CHECK(mirror(world, "Same") != nullptr);
	CHECK(status_of(world, "Rock") == MirrorStatus::clash);
	CHECK(question(world).name == "Rock");
	CHECK(world.follower_side.find("Rock")->entries == songs({"a", "mine"}));
	CHECK_EQ(world.follower_engine.not_wanted().size(), std::size_t{0});
	check_clean(world);
}

TEST(detach_without_the_leader_holds_when_it_is_back) {
	World world;
	world.main_add("Rock", songs({"a", "b"}));
	add_others(world);
	world.connect();
	world.settle();
	world.disconnect();
	CHECK_EQ(world.follower_engine.detach({leaders_id(world, "Rock")}), std::size_t{1});
	world.settle();
	world.main_side.find("Rock")->entries = songs({"a", "b", "c"});
	world.main_changed("Rock");
	world.connect();
	world.settle();
	CHECK(mirror(world, "Rock") == nullptr);
	CHECK(world.follower_side.find("Rock")->entries == songs({"a", "b"}));
	CHECK_EQ(world.follower_side.count_named("Rock"), 1);
	check_clean(world);
}

TEST(detach_answers_the_question_about_a_deletion_with_keep_it) {
	World world;
	for (const char* name : {"D1", "D2", "D3", "D4", "D5", "D6"}) world.main_add(name, songs({name}));
	add_others(world);
	world.connect();
	world.settle();
	const Id first = leaders_id(world, "D1");
	world.main_side.playlists.erase(world.main_side.playlists.begin(), world.main_side.playlists.begin() + 6);
	world.main_structure_changed();
	world.settle();
	CHECK_EQ(world.follower_engine.pending_deletions().size(), std::size_t{6});
	(void)world.follower_engine.take_question_changed();
	CHECK_EQ(world.follower_engine.detach({first}), std::size_t{1});
	CHECK(world.follower_engine.take_question_changed());
	CHECK_EQ(world.follower_engine.pending_deletions().size(), std::size_t{5});
	CHECK_EQ(world.follower_engine.not_wanted().size(), std::size_t{0});
	world.answer_deletions(true);
	world.settle();
	CHECK(world.follower_side.find("D1") && !world.follower_side.find("D1")->tag);
	CHECK(world.follower_side.find("D2") == nullptr);
	CHECK(!logged(world, "Mirror again undoes that"));
	check_clean(world);
}

TEST(detach_that_foobar2000_refuses_changes_nothing) {
	World world;
	world.main_add("Rock", songs({"a", "b"}));
	add_others(world);
	world.connect();
	world.settle();
	world.follower_side.refuse_tag = true;
	CHECK_EQ(world.follower_engine.detach({leaders_id(world, "Rock")}), std::size_t{0});
	world.follower_side.refuse_tag = false;
	CHECK_EQ(world.follower_engine.not_wanted().size(), std::size_t{0});
	world.settle();
	CHECK(status_of(world, "Rock") == MirrorStatus::synced);
}

TEST(decision_keep_them_asks_again_for_a_mirror_that_could_not_be_released) {
	World world;
	for (const char* name : {"D1", "D2", "D3", "D4", "D5", "D6"}) world.main_add(name, songs({name}));
	add_others(world);
	world.connect();
	world.settle();
	world.main_side.playlists.erase(world.main_side.playlists.begin(), world.main_side.playlists.begin() + 6);
	world.main_structure_changed();
	world.settle();
	world.follower_side.refuse_tag = true;
	world.answer_deletions(false);
	CHECK_EQ(world.follower_engine.pending_deletions().size(), std::size_t{6});
	world.follower_side.refuse_tag = false;
	world.settle();
	CHECK_EQ(world.follower_engine.pending_deletions().size(), std::size_t{6});
	world.answer_deletions(false);
	world.settle();
	CHECK_EQ(world.follower_engine.pending_deletions().size(), std::size_t{0});
	CHECK(world.follower_side.find("D1") && !world.follower_side.find("D1")->tag);
	CHECK_EQ(world.follower_side.removes, 0);
}

TEST(decision_the_list_of_playlists_not_mirrored_names_only_what_the_leader_has) {
	World world;
	world.main_add("Rock", songs({"a"}));
	world.main_add("Gone", songs({"g"}));
	add_others(world);
	world.connect();
	world.settle();
	world.user_remove("Rock");
	world.user_remove("Gone");
	world.settle();
	CHECK_EQ(world.follower_engine.not_wanted_now().size(), std::size_t{2});
	world.main_side.playlists.erase(world.main_side.playlists.begin() + 1);
	world.main_structure_changed();
	world.settle();
	const std::vector<NotWanted> shown = world.follower_engine.not_wanted_now();
	CHECK_EQ(shown.size(), std::size_t{1});
	if (!shown.empty()) CHECK_EQ(shown.front().name, std::string("Rock"));
	CHECK_EQ(world.follower_engine.not_wanted().size(), std::size_t{2});
}
