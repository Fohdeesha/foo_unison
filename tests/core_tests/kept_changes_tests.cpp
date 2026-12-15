#include "test.h"

#include "fakes.h"
#include "host/platform_win.h"
#include "support.h"

#include <algorithm>

using namespace unison;
using fakes::LocalList;
using fakes::World;

namespace {

Entry song(const std::string& name) {
	return Entry{"file://D:\\Music\\Kept\\" + name + ".flac", 0};
}

std::vector<Entry> songs(std::initializer_list<const char*> names) {
	std::vector<Entry> result;
	for (const char* name : names) result.push_back(song(name));
	return result;
}

void keep_everything(World& world, bool order = true, bool removed = true, bool added = true) {
	world.settings.rules = LocalRules{order, removed, added};
	world.reconfigure();
}

LocalList* mirror(World& world, const std::string& name) {
	const auto* source = world.main_side.find(name);
	if (!source || !source->id) return nullptr;
	for (LocalList& local : world.follower_side.playlists) {
		if (local.tag && local.tag->playlist_id == *source->id) return &local;
	}
	return nullptr;
}

void leader_sets(World& world, const std::string& name, std::vector<Entry> entries) {
	world.main_side.find(name)->entries = std::move(entries);
	world.main_changed(name);
	world.settle();
}

void check_clean(World& world) {
	CHECK(world.follower_side.violations.empty());
	if (!world.follower_side.violations.empty()) CHECK_EQ(world.follower_side.violations.front(), std::string());
	CHECK(world.follower_engine.settled());
}

MirrorStatus status_of(World& world, const std::string& name) {
	const auto index = world.follower_side.index_of(name);
	CHECK(index.has_value());
	return index ? world.follower_engine.status_of(*index, world.follower_side.describe(*index)) : MirrorStatus::own;
}

LocalList own_list(const std::string& name, std::vector<Entry> entries) {
	LocalList list;
	list.name = name;
	list.entries = std::move(entries);
	return list;
}

Id id_of(World& world, const std::string& name) {
	const LocalList* list = mirror(world, name);
	CHECK(list != nullptr);
	return list ? list->tag->playlist_id : Id();
}

bool revertible(World& world, const std::string& name) {
	const auto index = world.follower_side.index_of(name);
	CHECK(index.has_value());
	return index && world.follower_engine.revertible(world.follower_side.describe(*index));
}

}

TEST(follower_keeps_its_own_order_in_a_mirror_and_still_takes_the_leaders_changes) {
	World world;
	keep_everything(world);
	world.main_add("Rock", songs({"a", "b", "c", "d"}));
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"d", "c", "b", "a"}));
	world.settle();
	CHECK_EQ(world.follower_side.copies, 0);
	CHECK_EQ(world.counts.kept, 1u);
	LocalList* rock = mirror(world, "Rock");
	CHECK(rock != nullptr);
	if (!rock) return;
	CHECK(rock->entries == songs({"d", "c", "b", "a"}));
	CHECK(rock->tag->local.own_order);
	leader_sets(world, "Rock", songs({"a", "b", "c", "d", "e"}));
	CHECK(mirror(world, "Rock")->entries == songs({"d", "e", "c", "b", "a"}));
	leader_sets(world, "Rock", songs({"a", "c", "d", "e"}));
	CHECK(mirror(world, "Rock")->entries == songs({"d", "e", "c", "a"}));
	leader_sets(world, "Rock", songs({"e", "d", "c", "a"}));
	leader_sets(world, "Rock", songs({"a", "c", "d", "e"}));
	CHECK(mirror(world, "Rock")->entries == songs({"d", "e", "c", "a"}));
	CHECK_EQ(world.follower_side.copies, 0);
	CHECK_EQ(world.counts.split, 0u);
	check_clean(world);
}

TEST(follower_keeps_a_track_removed_from_a_mirror_out) {
	World world;
	keep_everything(world);
	world.main_add("Rock", songs({"a", "b", "c"}));
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"a", "c"}));
	world.settle();
	CHECK_EQ(world.follower_side.copies, 0);
	leader_sets(world, "Rock", songs({"a", "b", "c", "d"}));
	LocalList* rock = mirror(world, "Rock");
	CHECK(rock != nullptr);
	if (!rock) return;
	CHECK(rock->entries == songs({"a", "c", "d"}));
	CHECK(!rock->tag->local.kept_out.empty());
	leader_sets(world, "Rock", songs({"a", "c", "d"}));
	CHECK(mirror(world, "Rock")->entries == songs({"a", "c", "d"}));
	CHECK(mirror(world, "Rock")->tag->local.empty());
	leader_sets(world, "Rock", songs({"a", "b", "c", "d"}));
	CHECK(mirror(world, "Rock")->entries == songs({"a", "b", "c", "d"}));
	CHECK(!mirror(world, "Rock")->tag->shown_hash.has_value());
	CHECK_EQ(world.follower_side.copies, 0);
	check_clean(world);
}

TEST(follower_keeps_a_track_added_to_a_mirror_next_to_its_neighbour) {
	World world;
	keep_everything(world);
	world.main_add("Rock", songs({"a", "b", "c"}));
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"a", "mine", "b", "c"}));
	world.settle();
	CHECK_EQ(world.follower_side.copies, 0);
	leader_sets(world, "Rock", songs({"c", "b", "a"}));
	CHECK(mirror(world, "Rock")->entries == songs({"c", "b", "a", "mine"}));
	leader_sets(world, "Rock", songs({"c", "b", "a", "new"}));
	CHECK(mirror(world, "Rock")->entries == songs({"c", "b", "a", "mine", "new"}));
	CHECK_EQ(world.follower_side.copies, 0);
	check_clean(world);
}

TEST(follower_splits_an_edit_whose_setting_is_off) {
	struct Case {
		LocalRules rules;
		std::vector<Entry> edit;
	};
	const Case cases[] = {
		{LocalRules{false, true, true}, songs({"c", "b", "a"})},
		{LocalRules{true, false, true}, songs({"a", "b"})},
		{LocalRules{true, true, false}, songs({"a", "b", "c", "x"})},
		{LocalRules{true, true, false}, songs({"a", "x", "c"})},
	};
	for (const Case& item : cases) {
		World world;
		keep_everything(world, item.rules.keep_order, item.rules.keep_removed, item.rules.keep_added);
		world.main_add("Rock", songs({"a", "b", "c"}));
		world.connect();
		world.settle();
		world.user_edit("Rock", item.edit);
		world.settle();
		CHECK_EQ(world.follower_side.copies, 1);
		CHECK_EQ(world.counts.kept, 0u);
		CHECK(world.follower_side.find("Rock (local)") && world.follower_side.find("Rock (local)")->entries == item.edit);
		CHECK(mirror(world, "Rock") && mirror(world, "Rock")->entries == songs({"a", "b", "c"}));
		CHECK(mirror(world, "Rock") && mirror(world, "Rock")->tag->local.empty());
		check_clean(world);
	}
}

TEST(follower_makes_no_copy_when_an_edit_brings_a_mirror_back_to_the_leaders_tracks) {
	for (int round = 0; round < 2; ++round) {
		World world;
		keep_everything(world, true, true, round == 0 ? false : true);
		world.main_add("Rock", songs({"a", "b", "c"}));
		world.connect();
		world.settle();
		world.user_edit("Rock", round == 0 ? songs({"a", "c"}) : songs({"c", "a", "b"}));
		world.settle();
		CHECK(mirror(world, "Rock") && !mirror(world, "Rock")->tag->local.empty());
		if (round == 1) keep_everything(world, false, true, true);
		world.user_edit("Rock", songs({"a", "b", "c"}));
		world.settle();
		CHECK_EQ(world.follower_side.copies, 0);
		LocalList* rock = mirror(world, "Rock");
		CHECK(rock && rock->entries == songs({"a", "b", "c"}));
		CHECK(rock && rock->tag->local.empty());
		CHECK(rock && !rock->tag->shown_hash.has_value());
		world.disconnect();
		world.connect();
		world.settle();
		CHECK_EQ(world.follower_side.copies, 0);
		world.user_edit("Rock", songs({"a", "c"}));
		world.settle();
		CHECK_EQ(world.follower_side.copies, 0);
		rock = mirror(world, "Rock");
		CHECK(rock && rock->entries == songs({"a", "c"}));
		CHECK(rock && rock->tag->local.kept_out.size() == 1);
		check_clean(world);
	}
}

TEST(follower_shows_a_mirror_moved_back_into_the_leaders_order_as_synced) {
	World world;
	keep_everything(world);
	world.main_add("Rock", songs({"a", "b", "c", "d"}));
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"d", "b", "c", "a"}));
	world.settle();
	CHECK(status_of(world, "Rock") == MirrorStatus::edited);
	world.user_edit("Rock", songs({"b", "d", "c", "a"}));
	world.settle();
	CHECK(status_of(world, "Rock") == MirrorStatus::edited);
	world.user_edit("Rock", songs({"a", "b", "c", "d"}));
	world.settle();
	LocalList* rock = mirror(world, "Rock");
	CHECK(rock != nullptr);
	if (!rock) return;
	CHECK(rock->tag->local.empty());
	CHECK(!rock->tag->shown_hash.has_value());
	CHECK(status_of(world, "Rock") == MirrorStatus::synced);
	leader_sets(world, "Rock", songs({"c", "a", "b", "d"}));
	CHECK(mirror(world, "Rock")->entries == songs({"c", "a", "b", "d"}));
	world.user_edit("Rock", songs({"a", "c", "b", "d"}));
	world.settle();
	leader_sets(world, "Rock", songs({"c", "a", "b", "d", "e"}));
	CHECK(mirror(world, "Rock")->entries == songs({"a", "c", "b", "d", "e"}));
	CHECK(status_of(world, "Rock") == MirrorStatus::edited);
	world.user_edit("Rock", songs({"c", "a", "b", "d", "e"}));
	world.settle();
	CHECK(mirror(world, "Rock")->tag->local.empty());
	CHECK(status_of(world, "Rock") == MirrorStatus::synced);
	world.user_edit("Rock", songs({"c", "b", "d", "e"}));
	world.settle();
	world.user_edit("Rock", songs({"b", "c", "d", "e"}));
	world.settle();
	world.user_edit("Rock", songs({"c", "b", "d", "e"}));
	world.settle();
	CHECK(mirror(world, "Rock")->entries == songs({"c", "b", "d", "e"}));
	CHECK_EQ(mirror(world, "Rock")->tag->local.kept_out.size(), std::size_t{1});
	CHECK(status_of(world, "Rock") == MirrorStatus::edited);
	CHECK_EQ(world.follower_side.copies, 0);
	CHECK_EQ(world.counts.split, 0u);
	check_clean(world);
}

TEST(follower_with_no_record_of_a_mirror_splits_an_edit_instead_of_guessing) {
	World world;
	keep_everything(world);
	world.main_add("Rock", songs({"a", "b", "c"}));
	world.connect();
	world.settle();
	FollowerEngine restarted(world.platform, world.follower_side);
	restarted.configure(world.settings, {});
	world.follower_side.find("Rock")->entries = songs({"c", "b", "a"});
	restarted.mirror_touched(*world.main_side.find("Rock")->id);
	restarted.edit_timer_fired();
	for (int i = 0; i < 100 && restarted.has_work(); ++i) restarted.step();
	CHECK_EQ(world.follower_side.copies, 1);
	CHECK(world.follower_side.find("Rock (local)") != nullptr);
}

TEST(follower_keeps_local_changes_across_a_restart) {
	World world;
	keep_everything(world);
	world.main_add("Rock", songs({"a", "b", "c"}));
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"x", "c", "a"}));
	world.settle();
	world.disconnect();
	FollowerEngine restarted(world.platform, world.follower_side);
	restarted.configure(world.settings, {});
	restarted.verify_all();
	for (int i = 0; i < 100 && restarted.has_work(); ++i) restarted.step();
	CHECK_EQ(world.follower_side.copies, 0);
	CHECK(mirror(world, "Rock")->entries == songs({"x", "c", "a"}));
	world.main_side.find("Rock")->entries = songs({"a", "b", "c", "d"});
	world.main_changed("Rock");
	world.connect();
	world.settle();
	CHECK(mirror(world, "Rock")->entries == songs({"x", "c", "d", "a"}));
	CHECK_EQ(world.follower_side.copies, 0);
	check_clean(world);
}

TEST(follower_puts_mirrors_back_in_the_leaders_order_on_request) {
	World world;
	keep_everything(world);
	world.main_add("Rock", songs({"a", "b", "c", "d"}));
	world.main_add("Jazz", songs({"e", "f"}));
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"d", "a", "mine", "c"}));
	world.settle();
	CHECK_EQ(world.follower_engine.use_leader_order(), std::size_t{1});
	world.settle();
	LocalList* rock = mirror(world, "Rock");
	CHECK(rock != nullptr);
	if (!rock) return;
	CHECK(rock->entries == songs({"a", "mine", "c", "d"}));
	CHECK(!rock->tag->local.own_order);
	CHECK(!rock->tag->refresh);
	CHECK(mirror(world, "Jazz")->entries == songs({"e", "f"}));
	CHECK_EQ(world.follower_side.copies, 0);
	check_clean(world);
}

TEST(follower_makes_exact_copies_again_after_saving_a_backup) {
	World world;
	keep_everything(world);
	world.main_add("Rock", songs({"a", "b", "c", "d"}));
	world.main_add("Jazz", songs({"e", "f"}));
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"d", "a", "mine", "c"}));
	world.settle();
	world.follower_side.hold_backups = true;
	CHECK_EQ(world.follower_engine.make_exact_copies(), std::size_t{1});
	world.settle();
	CHECK(mirror(world, "Rock")->entries == songs({"d", "a", "mine", "c"}));
	const auto saved = std::find_if(world.follower_side.backups.begin(), world.follower_side.backups.end(), [](const fakes::Backup& backup) { return backup.reason == BackupReason::making_exact_copies; });
	CHECK(saved != world.follower_side.backups.end());
	if (saved != world.follower_side.backups.end()) {
		CHECK_EQ(saved->playlists.size(), std::size_t{1});
		CHECK(saved->playlists.front().entries == songs({"d", "a", "mine", "c"}));
	}
	world.follower_side.hold_backups = false;
	world.follower_side.finish_backups(true);
	world.settle();
	LocalList* rock = mirror(world, "Rock");
	CHECK(rock->entries == songs({"a", "b", "c", "d"}));
	CHECK(rock->tag->local.empty());
	CHECK(!rock->tag->shown_hash.has_value());
	CHECK(!rock->tag->refresh);
	CHECK_EQ(world.follower_side.copies, 0);
	CHECK_EQ(world.mirrors_differ(), std::string());
	check_clean(world);
}

TEST(follower_saves_a_mirror_changed_during_its_backup_again_before_making_it_an_exact_copy) {
	World world;
	keep_everything(world);
	world.main_add("Rock", songs({"a", "b", "c", "d"}));
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"d", "a", "mine", "c"}));
	world.settle();
	world.follower_side.hold_backups = true;
	CHECK_EQ(world.follower_engine.make_exact_copies(), std::size_t{1});
	world.settle();
	CHECK(world.follower_side.backups.back().reason == BackupReason::making_exact_copies);
	CHECK(world.follower_side.backups.back().progress == BackupProgress::writing);
	world.user_edit("Rock", songs({"d", "a", "mine", "later", "c"}));
	world.follower_side.hold_backups = false;
	world.follower_side.finish_backups(true);
	world.settle();
	CHECK_EQ(world.follower_side.backups_of(BackupReason::making_exact_copies), std::size_t{2});
	const fakes::Backup& last = world.follower_side.backups.back();
	CHECK(last.reason == BackupReason::making_exact_copies);
	CHECK_EQ(last.playlists.size(), std::size_t{1});
	if (!last.playlists.empty()) CHECK(last.playlists.front().entries == songs({"d", "a", "mine", "later", "c"}));
	LocalList* rock = mirror(world, "Rock");
	CHECK(rock->entries == songs({"a", "b", "c", "d"}));
	CHECK(rock->tag->local.empty());
	CHECK_EQ(world.follower_side.copies, 0);
	CHECK_EQ(world.mirrors_differ(), std::string());
	check_clean(world);
}

TEST(follower_does_not_make_exact_copies_when_their_backup_fails) {
	World world;
	keep_everything(world);
	world.main_add("Rock", songs({"a", "b", "c"}));
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"c", "b"}));
	world.settle();
	world.follower_side.fail_backups = true;
	CHECK_EQ(world.follower_engine.make_exact_copies(), std::size_t{1});
	world.settle();
	CHECK(mirror(world, "Rock")->entries == songs({"c", "b"}));
	CHECK(!mirror(world, "Rock")->tag->local.empty());
	CHECK(std::any_of(world.log.begin(), world.log.end(), [](const std::string& line) { return line.find("not made an exact copy") != std::string::npos; }));
	check_clean(world);
}

TEST(follower_reverts_only_the_chosen_mirror_to_the_leader_after_a_backup) {
	World world;
	keep_everything(world);
	world.main_add("Rock", songs({"a", "b", "c", "d"}));
	world.main_add("Jazz", songs({"e", "f", "g"}));
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"d", "a", "mine", "c"}));
	world.user_edit("Jazz", songs({"g", "e"}));
	world.settle();
	CHECK(status_of(world, "Rock") == MirrorStatus::edited);
	CHECK(status_of(world, "Jazz") == MirrorStatus::edited);
	world.follower_side.hold_backups = true;
	CHECK_EQ(world.follower_engine.revert_to_leader({id_of(world, "Rock")}), std::size_t{1});
	world.settle();
	CHECK(mirror(world, "Rock")->entries == songs({"d", "a", "mine", "c"}));
	CHECK(!world.follower_side.backups.empty());
	if (!world.follower_side.backups.empty()) {
		const fakes::Backup& saved = world.follower_side.backups.back();
		CHECK(saved.reason == BackupReason::making_exact_copies);
		CHECK_EQ(saved.playlists.size(), std::size_t{1});
		if (saved.playlists.size() == 1) {
			CHECK_EQ(saved.playlists.front().name, std::string("Rock"));
			CHECK(saved.playlists.front().entries == songs({"d", "a", "mine", "c"}));
		}
	}
	world.follower_side.hold_backups = false;
	world.follower_side.finish_backups(true);
	world.settle();
	LocalList* rock = mirror(world, "Rock");
	CHECK(rock->entries == songs({"a", "b", "c", "d"}));
	CHECK(rock->tag->local.empty());
	CHECK(!rock->tag->shown_hash.has_value());
	CHECK(!rock->tag->refresh);
	CHECK(status_of(world, "Rock") == MirrorStatus::synced);
	CHECK(mirror(world, "Jazz")->entries == songs({"g", "e"}));
	CHECK(!mirror(world, "Jazz")->tag->local.empty());
	CHECK(status_of(world, "Jazz") == MirrorStatus::edited);
	leader_sets(world, "Rock", songs({"a", "b", "c", "d", "h"}));
	CHECK(mirror(world, "Rock")->entries == songs({"a", "b", "c", "d", "h"}));
	CHECK(mirror(world, "Jazz")->entries == songs({"g", "e"}));
	world.user_edit("Rock", songs({"a", "c", "d", "h"}));
	world.settle();
	CHECK(status_of(world, "Rock") == MirrorStatus::edited);
	CHECK_EQ(world.follower_engine.revert_to_leader({id_of(world, "Rock")}), std::size_t{1});
	world.settle();
	CHECK(mirror(world, "Rock")->entries == songs({"a", "b", "c", "d", "h"}));
	CHECK(status_of(world, "Rock") == MirrorStatus::synced);
	CHECK_EQ(world.follower_side.backups_of(BackupReason::making_exact_copies), std::size_t{2});
	CHECK_EQ(world.follower_side.copies, 0);
	check_clean(world);
}

TEST(follower_reverts_the_chosen_mirrors_with_changes_and_leaves_the_rest) {
	World world;
	keep_everything(world);
	world.follower_side.playlists.push_back(own_list("Mine", songs({"m1", "m2"})));
	world.main_add("Rock", songs({"a", "b", "c"}));
	world.main_add("Jazz", songs({"d", "e", "f"}));
	world.main_add("Pop", songs({"g", "h"}));
	world.main_add("Soul", songs({"i", "j"}));
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"c", "b", "a"}));
	world.user_edit("Jazz", songs({"d", "f"}));
	world.user_edit("Soul", songs({"i", "j", "mine"}));
	world.settle();
	const Id rock = id_of(world, "Rock");
	const Id pop = id_of(world, "Pop");
	const std::size_t before = world.follower_side.backups.size();
	CHECK_EQ(world.follower_engine.revert_to_leader({rock, id_of(world, "Jazz"), pop, support::id_of(0x77)}), std::size_t{2});
	world.settle();
	CHECK_EQ(world.follower_side.backups.size(), before + 1);
	if (world.follower_side.backups.size() == before + 1) {
		const fakes::Backup& saved = world.follower_side.backups.back();
		CHECK(saved.reason == BackupReason::making_exact_copies);
		std::vector<std::string> names;
		for (const LocalList& list : saved.playlists) names.push_back(list.name);
		std::sort(names.begin(), names.end());
		CHECK(names == (std::vector<std::string>{"Jazz", "Rock"}));
	}
	CHECK(mirror(world, "Rock")->entries == songs({"a", "b", "c"}));
	CHECK(mirror(world, "Jazz")->entries == songs({"d", "e", "f"}));
	CHECK(mirror(world, "Pop")->entries == songs({"g", "h"}));
	CHECK(mirror(world, "Soul")->entries == songs({"i", "j", "mine"}));
	CHECK(status_of(world, "Soul") == MirrorStatus::edited);
	const LocalList* mine = world.follower_side.find("Mine");
	CHECK(mine != nullptr && mine->entries == songs({"m1", "m2"}) && !mine->tag);
	CHECK_EQ(world.follower_engine.revert_to_leader({rock, pop}), std::size_t{0});
	world.settle();
	CHECK_EQ(world.follower_side.backups.size(), before + 1);
	CHECK_EQ(world.follower_side.copies, 0);
	check_clean(world);
}

TEST(follower_offers_a_revert_only_for_its_mirrors_with_changes_of_its_own) {
	World world;
	keep_everything(world);
	world.follower_side.playlists.push_back(own_list("Mine", songs({"m1"})));
	world.main_add("Rock", songs({"a", "b", "c"}));
	world.main_add("Jazz", songs({"d", "e"}));
	world.main_add("Private", songs({"f", "g"}));
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"a", "c"}));
	world.user_edit("Private", songs({"g", "f"}));
	world.settle();
	CHECK(revertible(world, "Rock"));
	CHECK(revertible(world, "Private"));
	CHECK(!revertible(world, "Jazz"));
	CHECK(!revertible(world, "Mine"));
	LocalPlaylist other = world.follower_side.describe(*world.follower_side.index_of("Rock"));
	other.tag->main_id = support::id_of(0xEE);
	CHECK(!world.follower_engine.revertible(other));
	world.disconnect();
	world.settle();
	CHECK(status_of(world, "Rock") == MirrorStatus::offline);
	CHECK(revertible(world, "Rock"));
	world.connect();
	world.settle();
	world.settings.ignore_names.push_back("Private");
	world.reconfigure();
	CHECK(!revertible(world, "Private"));
	CHECK(revertible(world, "Rock"));
	CHECK_EQ(world.follower_engine.revert_to_leader({id_of(world, "Private")}), std::size_t{0});
	world.settle();
	CHECK(mirror(world, "Private")->entries == songs({"g", "f"}));
	CHECK(mirror(world, "Rock")->entries == songs({"a", "c"}));
	check_clean(world);
}

TEST(follower_reverts_a_mirror_while_the_leader_is_away_once_it_is_back) {
	World world;
	keep_everything(world);
	world.main_add("Rock", songs({"a", "b", "c"}));
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"c", "a", "mine"}));
	world.settle();
	world.disconnect();
	world.settle();
	CHECK_EQ(world.follower_engine.revert_to_leader({id_of(world, "Rock")}), std::size_t{1});
	world.settle();
	CHECK_EQ(world.follower_side.backups_of(BackupReason::making_exact_copies), std::size_t{1});
	CHECK(mirror(world, "Rock")->entries == songs({"c", "a", "mine"}));
	CHECK(mirror(world, "Rock")->tag->local.empty());
	world.connect();
	world.settle();
	CHECK(mirror(world, "Rock")->entries == songs({"a", "b", "c"}));
	CHECK(status_of(world, "Rock") == MirrorStatus::synced);
	CHECK_EQ(world.follower_side.copies, 0);
	check_clean(world);
}

TEST(follower_with_kept_changes_still_splits_a_rename) {
	World world;
	keep_everything(world);
	world.main_add("Rock", songs({"a", "b", "c"}));
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"c", "a"}));
	world.settle();
	world.user_rename("Rock", "My Rock");
	world.settle();
	CHECK_EQ(world.follower_side.copies, 1);
	CHECK(world.follower_side.find("My Rock") && world.follower_side.find("My Rock")->entries == songs({"c", "a"}));
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->entries == songs({"a", "b", "c"}));
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->tag->local.empty());
	check_clean(world);
}

TEST(follower_with_kept_changes_takes_an_edit_made_while_a_large_leader_edit_is_prepared) {
	World world;
	keep_everything(world);
	std::vector<Entry> big;
	for (int i = 0; i < 9000; ++i) big.push_back(song("big " + std::to_string(i)));
	world.main_add("Big", big);
	world.connect();
	world.settle();
	std::vector<Entry> mine = big;
	mine.insert(mine.begin() + 10, song("mine"));
	world.user_edit("Big", mine);
	world.settle();
	CHECK(mirror(world, "Big") && mirror(world, "Big")->tag->local.kept_in.size() == 1);
	std::vector<Entry> leader = big;
	for (int i = 0; i < 6000; ++i) leader.push_back(song("more " + std::to_string(i)));
	world.main_side.find("Big")->entries = leader;
	world.main_changed("Big");
	for (int i = 0; i < 2000 && world.follower_side.prepared.empty(); ++i) world.turn();
	CHECK(!world.follower_side.prepared.empty());
	std::vector<Entry> late = mirror(world, "Big")->entries;
	late.insert(late.begin(), song("late"));
	world.user_edit("Big", late);
	world.settle();
	const LocalList* result = mirror(world, "Big");
	CHECK(result != nullptr);
	if (!result) return;
	CHECK_EQ(result->entries.size(), std::size_t{9000 + 6000 + 2});
	CHECK(!result->entries.empty() && result->entries.front() == song("late"));
	CHECK(result->entries.size() > 11 && result->entries[11] == song("mine"));
	CHECK(result->entries.back() == song("more 5999"));
	CHECK_EQ(world.follower_side.copies, 0);
	check_clean(world);
}

TEST(follower_with_kept_changes_follows_a_large_leader_edit) {
	World world;
	keep_everything(world);
	std::vector<Entry> big;
	for (int i = 0; i < 9000; ++i) big.push_back(song("big " + std::to_string(i)));
	world.main_add("Big", big);
	world.connect();
	world.settle();
	std::vector<Entry> mine = big;
	std::reverse(mine.begin(), mine.end());
	mine.erase(mine.begin() + 10);
	mine.insert(mine.begin() + 500, song("mine"));
	world.user_edit("Big", mine);
	world.settle();
	CHECK_EQ(world.follower_side.copies, 0);
	std::vector<Entry> leader = big;
	for (int i = 0; i < 6000; ++i) leader.push_back(song("more " + std::to_string(i)));
	leader.erase(leader.begin() + 100);
	leader_sets(world, "Big", leader);
	const LocalList* result = mirror(world, "Big");
	CHECK(result != nullptr);
	if (!result) return;
	CHECK_EQ(result->entries.size(), std::size_t{9000 - 1 + 1 - 1 + 6000});
	CHECK(std::count(result->entries.begin(), result->entries.end(), song("mine")) == 1);
	CHECK(std::count(result->entries.begin(), result->entries.end(), big[100]) == 0);
	CHECK(std::count(result->entries.begin(), result->entries.end(), big[9000 - 1 - 10]) == 0);
	CHECK(result->entries.front() == big.back());
	CHECK(world.most_prepares_in_a_step <= 1);
	check_clean(world);
}
