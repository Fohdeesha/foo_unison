#include "test.h"

#include "fakes.h"
#include "support.h"

#include <algorithm>
#include <string>
#include <vector>

using namespace unison;
using fakes::LocalList;
using fakes::World;

namespace {

Entry song(const std::string& name) {
	return Entry{"file://D:\\Music\\Hard\\" + name + ".flac", 0};
}

std::vector<Entry> songs(std::initializer_list<const char*> names) {
	std::vector<Entry> result;
	for (const char* name : names) result.push_back(song(name));
	return result;
}

std::vector<Entry> many(const std::string& prefix, int count) {
	std::vector<Entry> result;
	for (int i = 0; i < count; ++i) result.push_back(song(prefix + " " + std::to_string(i)));
	return result;
}

void split_everything(World& world) {
	world.settings.rules = LocalRules{false, false, false};
	world.reconfigure();
}

void keep_everything(World& world) {
	world.settings.rules = LocalRules{true, true, true};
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

void check_clean(World& world) {
	CHECK(world.follower_side.violations.empty());
	if (!world.follower_side.violations.empty()) CHECK_EQ(world.follower_side.violations.front(), std::string());
}

bool logged(const World& world, const std::string& part) {
	return std::any_of(world.log.begin(), world.log.end(), [&part](const std::string& line) { return line.find(part) != std::string::npos; });
}

}

TEST(follower_keeps_changes_of_its_own_as_a_copy_when_the_leader_deletes_the_mirror) {
	World world;
	keep_everything(world);
	world.main_add("Rock", songs({"a", "b", "c"}));
	for (const char* name : {"Jazz", "Pop", "Folk", "Soul", "Funk"}) world.main_add(name, songs({name}));
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"a", "mine", "b", "c"}));
	world.settle();
	CHECK(mirror(world, "Rock") && !mirror(world, "Rock")->tag->local.empty());
	CHECK_EQ(world.follower_side.copies, 0);
	world.main_side.playlists.erase(world.main_side.playlists.begin());
	world.main_structure_changed();
	world.settle();
	CHECK_EQ(world.counts.deleted, 1u);
	const LocalList* copy = world.follower_side.find("Rock (local)");
	CHECK(copy != nullptr);
	if (copy) {
		CHECK(copy->entries == songs({"a", "mine", "b", "c"}));
		CHECK(!copy->tag.has_value());
	}
	CHECK_EQ(world.follower_side.count_named("Rock"), 0);
	CHECK(world.follower_side.backups_of(BackupReason::deleting_mirrors) == 1);
	check_clean(world);
}

TEST(follower_without_changes_of_its_own_deletes_the_mirror_without_a_copy) {
	World world;
	keep_everything(world);
	world.main_add("Rock", songs({"a", "b", "c"}));
	for (const char* name : {"Jazz", "Pop", "Folk", "Soul", "Funk"}) world.main_add(name, songs({name}));
	world.connect();
	world.settle();
	world.main_side.playlists.erase(world.main_side.playlists.begin());
	world.main_structure_changed();
	world.settle();
	CHECK_EQ(world.counts.deleted, 1u);
	CHECK_EQ(world.follower_side.copies, 0);
	CHECK(world.follower_side.find("Rock (local)") == nullptr);
	check_clean(world);
}

TEST(follower_splits_off_an_edit_made_while_a_change_is_half_done) {
	World world;
	split_everything(world);
	world.main_add("Rock", songs({"a", "b", "c"}));
	world.connect();
	world.settle();
	world.follower_side.break_replace = true;
	world.main_side.find("Rock")->entries = songs({"a", "x", "c", "d"});
	world.main_changed("Rock");
	world.settle();
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->tag->needs_content);
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->entries == songs({"a", "b", "c", "x", "c", "d"}));
	world.follower_side.break_replace = false;
	world.user_edit("Rock", songs({"b", "c"}));
	world.settle();
	const LocalList* copy = world.follower_side.find("Rock (local)");
	CHECK(copy != nullptr);
	if (copy) CHECK(copy->entries == songs({"b", "c"}));
	world.follower_engine.retry_timer_fired();
	world.settle();
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->entries == songs({"a", "x", "c", "d"}));
	check_clean(world);
}

TEST(follower_saves_content_again_once_its_earlier_backup_may_have_been_pruned) {
	World world;
	keep_everything(world);
	world.main_add("Rock", songs({"a", "b"}));
	world.main_add("Jazz", songs({"x"}));
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"b", "a"}));
	world.settle();
	CHECK_EQ(world.follower_engine.make_exact_copies(), std::size_t{1});
	world.settle();
	const std::size_t first = world.follower_side.backups_of(BackupReason::making_exact_copies);
	CHECK_EQ(first, std::size_t{1});
	for (std::uint64_t round = 0; round < kTrustedBackups; ++round) {
		world.user_edit("Jazz", many("x", static_cast<int>(round) + 2));
		world.settle();
		CHECK_EQ(world.follower_engine.make_exact_copies(), std::size_t{1});
		world.settle();
	}
	world.user_edit("Rock", songs({"b", "a"}));
	world.settle();
	CHECK_EQ(world.follower_engine.make_exact_copies(), std::size_t{1});
	world.settle();
	CHECK_EQ(world.follower_side.backups_of(BackupReason::making_exact_copies), first + kTrustedBackups + 1);
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->entries == songs({"a", "b"}));
	check_clean(world);
}

TEST(follower_takes_the_name_foobar_stored_and_never_piles_up_copies) {
	World world;
	world.engine_clock_step = 1000;
	world.follower_side.store_name = [](std::string_view name) {
		std::string stored(name);
		while (!stored.empty() && stored.back() == ' ') stored.pop_back();
		return stored;
	};
	world.main_add("Rock  ", songs({"a", "b"}));
	world.main_add("Jazz", songs({"x"}));
	world.connect();
	world.settle();
	CHECK(world.follower_side.find("Rock") != nullptr);
	CHECK_EQ(world.follower_side.copies, 0);
	world.main_side.find("Jazz")->name = "Jazz  ";
	world.main_engine.rescan();
	world.settle();
	for (int round = 0; round < 3; ++round) {
		world.disconnect();
		world.connect();
		world.settle();
	}
	CHECK_EQ(world.follower_side.copies, 0);
	CHECK(world.follower_side.find("Jazz") != nullptr);
	CHECK(world.follower_side.count_named("Rock") == 1);
	check_clean(world);
}

TEST(follower_leaves_a_locked_mirror_alone_until_it_is_unlocked) {
	World world;
	world.main_add("Rock", songs({"a", "b"}));
	world.connect();
	world.settle();
	LocalList* rock = mirror(world, "Rock");
	CHECK(rock != nullptr);
	if (!rock) return;
	rock->locked = true;
	world.main_side.find("Rock")->entries = songs({"a", "b", "c"});
	world.main_changed("Rock");
	world.settle();
	CHECK(mirror(world, "Rock")->entries == songs({"a", "b"}));
	CHECK(!world.follower_engine.take_retry_wanted());
	CHECK(!logged(world, "did not allow"));
	CHECK(logged(world, "is locked by another component"));
	const int fetches = world.fetches;
	world.main_side.find("Rock")->entries = songs({"a", "b", "c", "d"});
	world.main_changed("Rock");
	world.settle();
	CHECK_EQ(world.fetches, fetches);
	CHECK(mirror(world, "Rock")->entries == songs({"a", "b"}));
	mirror(world, "Rock")->locked = false;
	world.follower_engine.playlists_changed();
	world.settle();
	CHECK(mirror(world, "Rock")->entries == songs({"a", "b", "c", "d"}));
	CHECK_EQ(world.follower_side.copies, 0);
	check_clean(world);
}

TEST(follower_keeps_a_large_mirror_cleared_by_hand_and_takes_it_back) {
	World world;
	keep_everything(world);
	const std::vector<Entry> big = many("big", 30000);
	world.main_add("Big", big);
	world.connect();
	world.settle();
	world.user_edit("Big", {});
	world.settle();
	CHECK_EQ(world.follower_side.copies, 0);
	CHECK(mirror(world, "Big") && mirror(world, "Big")->tag->local.kept_out.size() == big.size());
	std::vector<Entry> grown = big;
	grown.push_back(song("new"));
	world.main_side.find("Big")->entries = grown;
	world.main_changed("Big");
	world.settle();
	CHECK(mirror(world, "Big") && mirror(world, "Big")->entries == songs({"new"}));
	world.user_edit("Big", grown);
	world.settle();
	CHECK(mirror(world, "Big") && mirror(world, "Big")->tag->local.empty());
	CHECK(mirror(world, "Big") && mirror(world, "Big")->entries == grown);
	CHECK_EQ(world.follower_side.copies, 0);
	check_clean(world);
}

TEST(follower_never_loses_an_edit_when_marking_a_split_is_refused) {
	World world;
	split_everything(world);
	world.main_add("Rock", songs({"a", "b", "c"}));
	world.connect();
	world.settle();
	world.follower_side.refuse_tag = true;
	world.user_edit("Rock", songs({"c", "a"}));
	world.settle();
	const LocalList* early = world.follower_side.find("Rock (local)");
	CHECK(early != nullptr);
	if (early) CHECK(early->entries == songs({"c", "a"}));
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->entries == songs({"c", "a"}));
	for (int round = 0; round < 3; ++round) {
		world.follower_engine.retry_timer_fired();
		world.settle();
	}
	CHECK_EQ(world.follower_side.copies, 1);
	world.follower_side.refuse_tag = false;
	world.follower_engine.retry_timer_fired();
	world.settle();
	CHECK_EQ(world.follower_side.copies, 1);
	CHECK_EQ(world.follower_side.count_named("Rock (local)"), 1);
	const LocalList* copy = world.follower_side.find("Rock (local)");
	if (copy) CHECK(copy->entries == songs({"c", "a"}));
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->entries == songs({"a", "b", "c"}));
	check_clean(world);
}

TEST(follower_leaves_a_mirror_alone_after_three_copies_within_ten_minutes) {
	World world;
	split_everything(world);
	world.engine_clock_step = 1000;
	world.main_add("Rock", songs({"a", "b"}));
	world.main_add("Jazz", songs({"x"}));
	world.connect();
	world.settle();
	for (int round = 1; round <= 4; ++round) {
		world.user_rename("Rock", "Rock [" + std::to_string(round) + "]");
		world.settle();
	}
	CHECK_EQ(world.follower_side.copies, 3);
	CHECK(logged(world, "left alone until Sync now"));
	CHECK(world.follower_engine.left_alone() == std::vector<std::string>{"Rock"});
	LocalList* rock = mirror(world, "Rock");
	CHECK(rock && rock->name == "Rock [4]");
	world.main_side.find("Rock")->entries = songs({"a", "b", "c"});
	world.main_changed("Rock");
	world.settle();
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->entries == songs({"a", "b"}));
	world.main_side.find("Jazz")->entries = songs({"x", "y"});
	world.main_changed("Jazz");
	world.settle();
	CHECK(mirror(world, "Jazz") && mirror(world, "Jazz")->entries == songs({"x", "y"}));
	world.disconnect();
	world.connect();
	world.settle();
	CHECK(world.follower_engine.left_alone().empty());
	CHECK_EQ(world.follower_side.copies, 4);
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->name == "Rock");
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->entries == songs({"a", "b", "c"}));
	check_clean(world);
}

TEST(follower_keeps_splitting_a_mirror_changed_now_and_then) {
	World world;
	split_everything(world);
	world.engine_clock_step = 660000;
	world.main_add("Rock", songs({"a", "b"}));
	world.connect();
	world.settle();
	for (int round = 1; round <= 5; ++round) {
		world.user_rename("Rock", "Rock [" + std::to_string(round) + "]");
		world.settle();
	}
	CHECK_EQ(world.follower_side.copies, 5);
	CHECK(world.follower_engine.left_alone().empty());
	CHECK(!logged(world, "left alone"));
	check_clean(world);
}

TEST(follower_a_playlist_that_cannot_be_applied_does_not_stop_the_others) {
	World world;
	world.catch_step_errors = true;
	world.follower_side.throw_on_path = song("boom").path;
	world.main_add("Bad", songs({"a", "boom"}));
	world.main_add("Good", songs({"b", "c"}));
	world.connect();
	world.settle();
	CHECK(world.step_errors >= 1);
	CHECK(world.step_errors < 100);
	CHECK(mirror(world, "Good") && mirror(world, "Good")->entries == songs({"b", "c"}));
	CHECK(logged(world, "\"Bad\" could not be updated here"));
	world.follower_side.throw_on_path.clear();
	world.main_side.find("Bad")->entries.push_back(song("d"));
	world.main_changed("Bad");
	world.settle();
	CHECK(mirror(world, "Bad") && mirror(world, "Bad")->entries == songs({"a", "boom", "d"}));
	check_clean(world);
}

TEST(follower_a_name_not_wanted_from_one_leader_does_not_hide_a_playlist_of_another) {
	World world;
	world.main_add("Rock", songs({"a", "b"}));
	world.main_add("Jazz", songs({"c"}));
	world.connect();
	world.settle();
	world.user_remove("Rock");
	world.settle();
	CHECK_EQ(world.follower_engine.not_wanted().size(), std::size_t{1});
	world.disconnect();
	world.main_id = support::id_of(0xB2);
	world.settings.main_id = world.main_id;
	world.reconfigure();
	for (auto& playlist : world.main_side.playlists) playlist.id.reset();
	world.main_side.find("Rock")->entries = songs({"x", "y"});
	world.main_structure_changed();
	world.connect();
	world.settle();
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->entries == songs({"x", "y"}));
	CHECK(mirror(world, "Jazz") && mirror(world, "Jazz")->entries == songs({"c"}));
	check_clean(world);
}

TEST(follower_a_mirror_deleted_while_not_following_stays_gone) {
	World world;
	world.main_add("Rock", songs({"a"}));
	world.main_add("Jazz", songs({"b"}));
	world.main_add("Pop", songs({"c"}));
	world.connect();
	world.settle();
	const MirrorsAtStop record = mirrors_at_stop(world.follower_side, world.main_id);
	CHECK_EQ(record.mirrors.size(), std::size_t{3});
	world.disconnect();
	const auto jazz = world.follower_side.index_of("Jazz");
	CHECK(jazz.has_value());
	if (!jazz) return;
	world.follower_side.playlists.erase(world.follower_side.playlists.begin() + static_cast<std::ptrdiff_t>(*jazz));
	std::vector<NotWanted> not_wanted = world.follower_engine.not_wanted();
	const std::vector<NotWanted> gone = gone_while_away(record, world.follower_side, world.main_id, not_wanted);
	CHECK_EQ(gone.size(), std::size_t{1});
	if (gone.size() == 1) CHECK_EQ(gone[0].name, std::string("Jazz"));
	not_wanted.insert(not_wanted.end(), gone.begin(), gone.end());
	world.follower_engine.configure(world.settings, not_wanted);
	world.connect();
	world.settle();
	CHECK_EQ(world.follower_side.count_named("Jazz"), 0);
	CHECK(mirror(world, "Rock") != nullptr);
	CHECK(mirror(world, "Pop") != nullptr);
	CHECK(gone_while_away(record, world.follower_side, world.main_id, world.follower_engine.not_wanted()).empty());
	MirrorsAtStop other = record;
	other.main_id = support::id_of(0xB3);
	CHECK(gone_while_away(other, world.follower_side, world.main_id, {}).empty());
	check_clean(world);
}

TEST(follower_a_playlist_the_leader_deletes_during_its_takeover_backup_stays_mine) {
	World world;
	world.main_add("Rock", songs({"a", "b"}));
	world.main_add("Jazz", songs({"c"}));
	world.follower_side.playlists.push_back(LocalList{"Rock", songs({"a", "b"})});
	world.follower_side.hold_backups = true;
	world.connect();
	world.settle();
	CHECK(world.follower_side.find("Rock") && !world.follower_side.find("Rock")->tag);
	auto& lists = world.main_side.playlists;
	lists.erase(std::remove_if(lists.begin(), lists.end(), [](const fakes::MainList& list) { return list.name == "Rock"; }), lists.end());
	world.main_structure_changed();
	world.settle();
	world.follower_side.hold_backups = false;
	world.follower_side.finish_backups(true);
	world.settle();
	const LocalList* mine = world.follower_side.find("Rock");
	CHECK(mine != nullptr);
	CHECK(mine && !mine->tag);
	CHECK(mine && mine->entries == songs({"a", "b"}));
	CHECK_EQ(world.follower_side.backups_of(BackupReason::deleting_mirrors), std::size_t{0});
	CHECK(mirror(world, "Jazz") != nullptr);
	check_clean(world);
}

TEST(follower_a_playlist_that_cannot_be_created_does_not_stop_the_others) {
	World world;
	world.catch_step_errors = true;
	world.follower_side.throw_on_create = "Bad";
	world.main_add("Bad", songs({"a"}));
	world.main_add("Good", songs({"b"}));
	world.connect();
	world.settle();
	CHECK(world.step_errors >= 1);
	CHECK(world.step_errors < 100);
	CHECK(mirror(world, "Good") && mirror(world, "Good")->entries == songs({"b"}));
	CHECK(logged(world, "\"Bad\" could not be checked"));
	world.follower_side.throw_on_create.clear();
	world.main_side.find("Bad")->entries.push_back(song("c"));
	world.main_changed("Bad");
	world.settle();
	CHECK(mirror(world, "Bad") && mirror(world, "Bad")->entries == songs({"a", "c"}));
	check_clean(world);
}
