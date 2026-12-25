#include "test.h"

#include "fakes.h"
#include "host/platform_win.h"
#include "support.h"

#include <algorithm>
#include <cstdio>
#include <functional>
#include <stdexcept>
#include <string>
#include <vector>

using namespace unison;
using fakes::add_others;
using fakes::LocalList;
using fakes::mirror;
using fakes::own_list;
using fakes::song;
using fakes::songs;
using fakes::status_of;
using fakes::World;

namespace {

class EncodedSide : public PlaylistHost {
public:
	struct List {
		std::string name;
		std::vector<Entry> entries;
		Bytes tag;
	};
	std::vector<List> lists;
	std::size_t describes = 0;
	std::size_t reads = 0;

	std::size_t count() override { return lists.size(); }
	LocalPlaylist describe(std::size_t index) override {
		++describes;
		LocalPlaylist result;
		result.name = lists[index].name;
		if (!lists[index].tag.empty()) result.tag = decode_tag(lists[index].tag);
		return result;
	}
	std::vector<Entry> entries(std::size_t index) override {
		++reads;
		return lists[index].entries;
	}
	bool redo_available(std::size_t) override { return false; }
	std::optional<std::size_t> create(std::string_view name, std::size_t) override {
		lists.push_back(List{std::string(name), {}, {}});
		return lists.size() - 1;
	}
	std::optional<std::size_t> create_copy(std::size_t, std::string_view, std::size_t) override { return std::nullopt; }
	bool rename(std::size_t index, std::string_view name) override {
		lists[index].name = std::string(name);
		return true;
	}
	bool remove(std::size_t index) override {
		lists.erase(lists.begin() + static_cast<std::ptrdiff_t>(index));
		return true;
	}
	void prepare(std::span<const Entry>) override {}
	void discard_prepared() override {}
	ReplaceResult change_tracks(std::size_t, const TrackChange&) override { return ReplaceResult::refused_unchanged; }
	bool set_tag(std::size_t index, const MirrorTag* tag) override {
		lists[index].tag = tag ? encode_tag(*tag) : Bytes();
		return true;
	}
	std::optional<std::size_t> active() override { return std::nullopt; }
	void activate(std::size_t) override {}
	std::optional<std::uint64_t> back_up(std::span<const std::size_t>, BackupReason) override { return 1; }
	BackupProgress backup_progress(std::uint64_t) override { return BackupProgress::written; }
};

}

TEST(repair_a_mirror_given_up_then_deleted_comes_back_with_its_tracks) {
	World world;
	world.engine_clock_step = 1;
	world.main_add("Rock", songs({"a", "b", "c"}));
	add_others(world);
	world.connect();
	world.settle();
	for (const char* name : {"Rock one", "Rock two", "Rock three"}) {
		world.user_rename("Rock", name);
		world.settle();
	}
	CHECK_EQ(world.follower_engine.left_alone().size(), std::size_t{1});
	const auto id = world.main_side.find("Rock")->id;
	CHECK(id.has_value());
	world.user_remove("Rock");
	world.settle();
	CHECK_EQ(world.follower_engine.not_wanted().size(), std::size_t{1});
	world.follower_engine.mirror_again(*id);
	world.settle();
	const LocalList* again = mirror(world, "Rock");
	CHECK(again != nullptr);
	if (again) CHECK_EQ(again->entries.size(), std::size_t{3});
}

TEST(repair_replace_mine_answered_while_the_leader_is_away_is_still_done) {
	World world;
	world.follower_side.playlists.push_back(own_list("Rock", songs({"mine"})));
	world.follower_side.allow_user_playlist_changes = true;
	world.main_add("Rock", songs({"a", "b", "c"}));
	add_others(world);
	world.connect();
	world.settle();
	CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{1});
	world.disconnect();
	world.settle();
	CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{1});
	const auto id = world.main_side.find("Rock")->id;
	CHECK(world.follower_engine.resolve_clash(*id, ClashChoice::replace_mine));
	world.settle();
	CHECK_EQ(world.follower_engine.answers_waiting(), std::size_t{1});
	CHECK(world.follower_side.find("Rock")->entries == songs({"mine"}));
	world.connect();
	world.settle();
	CHECK_EQ(world.follower_engine.answers_waiting(), std::size_t{0});
	CHECK_EQ(world.follower_side.backups_of(BackupReason::taking_over), std::size_t{1});
	CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{0});
	const LocalList* replaced = mirror(world, "Rock");
	CHECK(replaced != nullptr);
	if (replaced) CHECK(replaced->entries == songs({"a", "b", "c"}));
}

TEST(repair_a_clash_whose_playlist_was_edited_takes_the_first_answer) {
	World world;
	world.follower_side.playlists.push_back(own_list("Rock", songs({"mine"})));
	world.follower_side.allow_user_playlist_changes = true;
	world.main_add("Rock", songs({"a", "b", "c"}));
	add_others(world);
	world.connect();
	world.settle();
	CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{1});
	world.user_edit("Rock", songs({"mine", "more"}));
	world.settle();
	CHECK_EQ(world.follower_engine.clashes().front().local_entries, std::size_t{2});
	const auto id = world.main_side.find("Rock")->id;
	CHECK(world.follower_engine.resolve_clash(*id, ClashChoice::keep_mine));
	world.settle();
	CHECK(world.follower_side.find("Rock (local)") != nullptr);
}

TEST(repair_an_edit_after_a_revert_without_the_leader_is_kept_without_a_copy) {
	World world;
	world.main_add("Rock", songs({"a", "b", "c", "d"}));
	add_others(world);
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"a", "c", "d"}));
	world.settle();
	CHECK_EQ(world.follower_side.copies, 0);
	world.disconnect();
	world.settle();
	const auto id = world.main_side.find("Rock")->id;
	CHECK_EQ(world.follower_engine.revert_to_leader({*id}), std::size_t{1});
	world.settle();
	world.user_edit("Rock", songs({"a", "d"}));
	world.settle();
	CHECK_EQ(world.follower_side.copies, 0);
}

TEST(repair_a_mirror_that_could_not_be_updated_does_not_say_synced) {
	World world;
	world.catch_step_errors = true;
	world.main_add("Rock", songs({"a", "b", "c"}));
	add_others(world);
	world.connect();
	world.settle();
	CHECK(status_of(world, "Rock") == MirrorStatus::synced);
	world.follower_side.throw_on_path = song("bad").path;
	world.main_side.find("Rock")->entries = songs({"a", "b", "c", "bad"});
	world.main_changed("Rock");
	world.settle();
	CHECK_EQ(mirror(world, "Rock")->entries.size(), std::size_t{3});
	CHECK(status_of(world, "Rock") != MirrorStatus::synced);
}

TEST(repair_use_the_leaders_order_leaves_a_never_sync_mirror_as_it_is) {
	World world;
	world.main_add("Rock", songs({"a", "b", "c"}));
	add_others(world);
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"c", "a", "b"}));
	world.settle();
	CHECK(mirror(world, "Rock")->tag->local.own_order);
	world.settings.ignore_names.push_back("Rock");
	world.reconfigure();
	world.settle();
	CHECK_EQ(world.follower_engine.use_leader_order(), std::size_t{0});
	world.settle();
	CHECK(mirror(world, "Rock")->tag->local.own_order);
	CHECK(!mirror(world, "Rock")->tag->refresh);
}

TEST(repair_one_mirror_again_is_enough_when_two_entries_share_a_name) {
	World world;
	world.main_add("Rock", songs({"a"}));
	world.main_add("Rock", songs({"b"}));
	add_others(world);
	world.connect();
	world.settle();
	world.user_remove("Rock");
	world.settle();
	world.user_remove("Rock");
	world.settle();
	CHECK_EQ(world.follower_engine.not_wanted().size(), std::size_t{2});
	world.main_side.playlists.erase(world.main_side.playlists.begin(), world.main_side.playlists.begin() + 2);
	world.main_structure_changed();
	world.settle();
	world.main_add("Rock", songs({"new"}));
	world.settle();
	const auto id = world.main_side.find("Rock")->id;
	world.follower_engine.mirror_again(*id);
	world.settle();
	CHECK(mirror(world, "Rock") != nullptr);
	CHECK_EQ(world.follower_engine.not_wanted().size(), std::size_t{0});
}

TEST(repair_a_pass_looks_at_each_playlist_a_few_times_only) {
	for (const std::size_t lists : {std::size_t{113}, std::size_t{1000}}) {
		Platform& platform = windows_platform();
		EncodedSide side;
		FollowerEngine engine(platform, side);
		FollowerSettings settings;
		settings.main_id = support::id_of(0xA1);
		engine.configure(settings, {});
		Manifest manifest;
		manifest.generation = 1;
		for (std::size_t i = 0; i < lists; ++i) {
			const std::vector<Entry> entries = {song(std::to_string(i))};
			ManifestEntry entry;
			entry.id = random_id(platform);
			entry.hash = content_hash(platform, entries);
			entry.entry_count = 1;
			entry.name = "Playlist " + std::to_string(i);
			MirrorTag tag;
			tag.main_id = settings.main_id;
			tag.playlist_id = entry.id;
			tag.applied_hash = entry.hash;
			tag.applied_name = entry.name;
			side.lists.push_back(EncodedSide::List{entry.name, entries, encode_tag(tag)});
			manifest.entries.push_back(entry);
		}
		engine.connected();
		engine.manifest_received(manifest);
		while (engine.has_work()) engine.step();
		side.describes = 0;
		side.reads = 0;
		engine.manifest_received(manifest);
		while (engine.has_work()) engine.step();
		CHECK(side.describes <= 5 * lists);
		CHECK_EQ(side.reads, std::size_t{0});
	}
}

TEST(repair_playlists_waiting_for_a_decision_are_read_once) {
	World world;
	for (int i = 0; i < 20; ++i) {
		const std::string name = "Same " + std::to_string(i);
		world.main_add(name, songs({"theirs"}));
		world.follower_side.playlists.push_back(own_list(name, songs({"mine"})));
	}
	add_others(world);
	world.connect();
	world.settle();
	CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{20});
	int reads = 0;
	for (int round = 0; round < 6; ++round) {
		if (round == 1) reads = world.follower_side.entry_reads;
		world.main_side.find("Jazz")->entries.push_back(song("round " + std::to_string(round)));
		world.main_changed("Jazz");
		world.settle();
	}
	CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{20});
	CHECK_EQ(world.follower_side.entry_reads - reads, 5);
}

TEST(repair_a_mirror_whose_whole_content_was_replaced_is_kept_as_edits) {
	World world;
	world.main_add("Rock", songs({"a", "b", "c", "d", "e"}));
	add_others(world);
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"album 1", "album 2"}));
	world.settle();
	CHECK_EQ(world.follower_side.copies, 0);
	CHECK(status_of(world, "Rock") == MirrorStatus::edited);
	world.main_side.find("Rock")->entries = songs({"a", "b", "c", "d", "e", "f"});
	world.main_changed("Rock");
	world.settle();
	CHECK_EQ(world.follower_side.copies, 0);
	CHECK_EQ(mirror(world, "Rock")->entries.size(), std::size_t{3});
	CHECK(status_of(world, "Rock") == MirrorStatus::edited);
}

TEST(repair_a_locked_mirror_deleted_on_the_leader_is_backed_up_once) {
	World world;
	world.main_add("Rock", songs({"a", "b"}));
	add_others(world);
	world.connect();
	world.settle();
	mirror(world, "Rock")->locked = true;
	world.main_side.playlists.erase(world.main_side.playlists.begin());
	world.main_structure_changed();
	world.settle();
	for (int i = 0; i < 30; ++i) {
		world.follower_engine.playlists_changed();
		world.settle();
	}
	CHECK_EQ(world.follower_side.backups_of(BackupReason::deleting_mirrors), std::size_t{1});
}

TEST(repair_a_mirror_that_cannot_be_deleted_is_saved_again_once_its_backup_may_have_been_pruned) {
	World world;
	fakes::set_rules(world, true, true, true);
	world.main_add("Rock", songs({"a", "b"}));
	add_others(world);
	world.connect();
	world.settle();
	mirror(world, "Rock")->locked = true;
	world.main_side.playlists.erase(world.main_side.playlists.begin());
	world.main_structure_changed();
	world.settle();
	CHECK_EQ(world.follower_side.backups_of(BackupReason::deleting_mirrors), std::size_t{1});
	for (std::uint64_t other = 1; other <= kTrustedBackups; ++other) {
		world.user_edit("Jazz", songs({"Jazz", "added"}));
		world.settle();
		CHECK_EQ(world.follower_engine.make_exact_copies(), std::size_t{1});
		world.settle();
		CHECK_EQ(world.follower_side.backups_of(BackupReason::making_exact_copies), static_cast<std::size_t>(other));
		CHECK_EQ(world.follower_side.backups_of(BackupReason::deleting_mirrors), std::size_t{other < kTrustedBackups ? 1u : 2u});
	}
}

namespace {

bool somewhere(World& world, const std::vector<Entry>& tracks) {
	for (const LocalList& list : world.follower_side.playlists) if (list.entries == tracks) return true;
	for (const auto& backup : world.follower_side.backups) for (const LocalList& list : backup.playlists) if (list.entries == tracks) return true;
	return false;
}

}

TEST(repair_a_mirror_waiting_for_a_deletion_answer_is_not_overwritten) {
	World world;
	for (const char* name : {"Set", "D1", "D2", "D3", "D4", "D5"}) world.main_add(name, songs({name, "second", "third"}));
	add_others(world);
	world.connect();
	world.settle();
	const std::vector<Entry> before = songs({"Set", "second", "third"});
	world.main_side.playlists.erase(world.main_side.playlists.begin(), world.main_side.playlists.begin() + 6);
	world.main_structure_changed();
	world.settle();
	CHECK_EQ(world.follower_engine.pending_deletions().size(), std::size_t{6});
	CHECK(somewhere(world, before));
	world.main_add("Set", songs({"something else"}));
	world.settle();
	CHECK_EQ(world.follower_engine.pending_deletions().size(), std::size_t{6});
	CHECK(std::any_of(world.follower_side.playlists.begin(), world.follower_side.playlists.end(), [&before](const LocalList& list) { return list.tag && list.entries == before; }));
	CHECK(mirror(world, "Set") && mirror(world, "Set")->entries == songs({"something else"}));
}

TEST(repair_a_playlist_deleted_and_made_again_under_its_name_is_saved_first) {
	World world;
	world.main_add("Set", songs({"one", "two", "three"}));
	add_others(world);
	world.connect();
	world.settle();
	world.disconnect();
	world.main_side.playlists.erase(world.main_side.playlists.begin());
	world.main_add("Set", songs({"something else"}));
	world.connect();
	world.settle();
	CHECK(mirror(world, "Set") && mirror(world, "Set")->entries == songs({"something else"}));
	CHECK(somewhere(world, songs({"one", "two", "three"})));
}

TEST(repair_tracks_added_to_a_new_empty_mirror_are_kept_without_a_copy) {
	World world;
	world.main_add("Empty", {});
	add_others(world);
	world.connect();
	world.settle();
	world.user_edit("Empty", songs({"mine"}));
	world.settle();
	CHECK_EQ(world.follower_side.copies, 0);
}

TEST(repair_an_edit_of_a_mirror_removed_and_restored_is_kept_without_a_copy) {
	World world;
	world.main_add("Rock", songs({"a", "b", "c"}));
	add_others(world);
	world.connect();
	world.settle();
	world.user_remove("Rock");
	world.settle();
	world.user_restore();
	world.settle();
	world.user_edit("Rock", songs({"a", "c"}));
	world.settle();
	CHECK_EQ(world.follower_side.copies, 0);
}

TEST(repair_lost_ids_do_not_swap_a_mirror_with_a_refused_playlist_of_its_name) {
	World world;
	world.main_add("X", songs({"wanted"}));
	world.main_add("X", songs({"refused"}));
	add_others(world);
	world.connect();
	world.settle();
	std::size_t refused = SIZE_MAX;
	for (std::size_t i = 0; i < world.follower_side.playlists.size(); ++i) if (world.follower_side.playlists[i].entries == songs({"refused"})) refused = i;
	CHECK(refused != SIZE_MAX);
	world.follower_engine.playlists_removing({refused});
	world.follower_side.playlists.erase(world.follower_side.playlists.begin() + static_cast<std::ptrdiff_t>(refused));
	world.follower_engine.playlists_changed();
	world.settle();
	for (auto& item : world.main_side.playlists) item.id.reset();
	world.main_structure_changed();
	world.settle();
	int wanted_here = 0;
	int refused_here = 0;
	for (const LocalList& local : world.follower_side.playlists) {
		if (local.entries == songs({"wanted"})) ++wanted_here;
		if (local.entries == songs({"refused"})) ++refused_here;
	}
	CHECK_EQ(wanted_here, 1);
	CHECK_EQ(refused_here, 0);
}

TEST(repair_lost_ids_keep_the_mirror_with_the_same_tracks_when_its_twin_is_gone) {
	World world;
	world.main_add("Twin", songs({"gone"}));
	world.main_add("Twin", songs({"kept", "too"}));
	add_others(world);
	world.connect();
	world.settle();
	const int fetches = world.fetches;
	for (auto& list : world.main_side.playlists) list.id.reset();
	world.main_side.playlists.erase(world.main_side.playlists.begin());
	world.main_structure_changed();
	world.settle();
	CHECK_EQ(world.fetches, fetches);
	CHECK_EQ(world.follower_side.count_named("Twin"), 1);
	CHECK(mirror(world, "Twin") && mirror(world, "Twin")->entries == songs({"kept", "too"}));
	CHECK(world.follower_side.violations.empty());
}

TEST(repair_lost_ids_leave_a_mirror_to_the_playlist_it_matches_exactly) {
	World world;
	world.main_add("Twin", songs({"same", "still"}));
	world.main_add("Twin", songs({"old"}));
	add_others(world);
	world.connect();
	world.settle();
	const int fetches = world.fetches;
	for (auto& list : world.main_side.playlists) list.id.reset();
	std::swap(world.main_side.playlists[0], world.main_side.playlists[1]);
	world.main_side.playlists[0].entries = songs({"old", "new"});
	world.main_structure_changed();
	world.settle();
	CHECK_EQ(world.fetches, fetches + 1);
	CHECK_EQ(world.follower_side.count_named("Twin"), 2);
	CHECK_EQ(world.mirrors_differ(), std::string());
	CHECK(world.follower_side.violations.empty());
}

TEST(repair_a_shared_playlist_is_served_when_an_unshared_one_carries_its_id) {
	World world;
	world.main_add("Rock", songs({"a"}));
	add_others(world);
	world.connect();
	world.settle();
	fakes::MainList copy = *world.main_side.find("Rock");
	copy.name = "Selection";
	world.main_side.playlists.insert(world.main_side.playlists.begin(), copy);
	world.main_side.find("Rock")->entries = songs({"a", "b"});
	world.main_changed("Rock");
	world.settle();
	CHECK(mirror(world, "Rock") != nullptr);
	const LocalList* here = world.follower_side.find("Rock");
	CHECK(here && here->entries == songs({"a", "b"}));
}

TEST(repair_a_mirror_in_another_order_does_not_say_synced) {
	World world;
	world.main_add("Rock", songs({"a", "b"}));
	add_others(world);
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"K", "a", "b"}));
	world.settle();
	world.main_side.find("Rock")->entries = songs({"a", "b", "K"});
	world.main_changed("Rock");
	world.settle();
	const bool same = mirror(world, "Rock")->entries == songs({"a", "b", "K"});
	CHECK(same || status_of(world, "Rock") != MirrorStatus::synced);
}

TEST(repair_a_question_about_deletions_outlives_a_new_start) {
	World world;
	for (const char* name : {"D1", "D2", "D3", "D4", "D5", "D6"}) world.main_add(name, songs({name}));
	for (int i = 0; i < 20; ++i) world.main_add("Keep " + std::to_string(i), songs({"k"}));
	world.connect();
	world.settle();
	const std::vector<fakes::MainList> kept(world.main_side.playlists.begin() + 1, world.main_side.playlists.begin() + 6);
	world.main_side.playlists.erase(world.main_side.playlists.begin(), world.main_side.playlists.begin() + 6);
	world.main_structure_changed();
	world.settle();
	CHECK_EQ(world.follower_engine.pending_deletions().size(), std::size_t{6});
	world.main_side.playlists.insert(world.main_side.playlists.begin(), kept.begin(), kept.end());
	world.main_structure_changed();
	world.settle();
	CHECK_EQ(world.follower_engine.pending_deletions().size(), std::size_t{1});
	CHECK(world.follower_engine.take_question_changed());
	FollowerEngine fresh(world.platform, world.follower_side);
	fresh.configure(world.settings, {});
	fresh.open_question(world.follower_engine.pending_deletions());
	CHECK(!fresh.take_question_changed());
	fresh.connected();
	fresh.manifest_received(*world.main_engine.manifest());
	while (fresh.has_work()) fresh.step();
	CHECK_EQ(fresh.pending_deletions().size(), std::size_t{1});
	CHECK(world.follower_side.find("D1") != nullptr);
}

TEST(repair_a_leader_change_undone_before_the_next_list_still_ends_equal) {
	for (const bool undone : {false, true}) {
		World world;
		world.main_add("Rock", songs({"a", "b", "c"}));
		add_others(world);
		world.connect();
		world.settle();
		world.main_side.find("Rock")->entries = songs({"a", "b", "c", "d"});
		world.main_changed("Rock");
		const int before = world.fetches;
		for (int guard = 0; guard < 10000 && world.fetches == before; ++guard) world.turn();
		CHECK(world.fetches > before);
		if (undone) world.main_side.find("Rock")->entries = songs({"a", "b", "c", "d", "e"});
		for (int guard = 0; guard < 20; ++guard) world.turn();
		if (undone) {
			world.main_side.find("Rock")->entries = songs({"a", "b", "c", "d"});
			world.main_changed("Rock");
		}
		world.settle();
		CHECK_EQ(world.mirrors_differ(), std::string());
	}
}

namespace {

class OneBadList : public fakes::MainSide {
public:
	std::vector<Entry> entries(std::size_t index) override {
		if (playlists.at(index).name == "Bad") throw std::runtime_error("this playlist cannot be read");
		return fakes::MainSide::entries(index);
	}
};

}

TEST(repair_a_leader_playlist_that_cannot_be_read_does_not_stop_the_list) {
	OneBadList side;
	for (const char* name : {"Good", "Bad", "Better"}) {
		fakes::MainList list;
		list.name = name;
		list.entries = songs({name});
		side.playlists.push_back(std::move(list));
	}
	MainEngine engine(windows_platform(), side);
	engine.configure({});
	int errors = 0;
	for (int step = 0; step < 1000 && engine.has_work(); ++step) {
		try {
			engine.step();
		} catch (...) {
			++errors;
		}
	}
	CHECK(engine.manifest() != nullptr);
}

TEST(repair_a_failed_backup_before_exact_copies_is_not_reported_for_ever) {
	World world;
	world.main_add("Rock", songs({"a", "b", "c"}));
	add_others(world);
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"a", "c"}));
	world.settle();
	world.follower_side.fail_backups = true;
	CHECK_EQ(world.follower_engine.make_exact_copies(), std::size_t{1});
	world.settle();
	CHECK(!world.follower_engine.backup_failing());
	CHECK(!mirror(world, "Rock")->tag->reset);
	CHECK(mirror(world, "Rock")->entries == songs({"a", "c"}));
	CHECK(std::any_of(world.log.begin(), world.log.end(), [](const std::string& line) { return line.find("could not be saved, so it is not changed") != std::string::npos; }));
	world.follower_side.fail_backups = false;
	CHECK_EQ(world.follower_engine.make_exact_copies(), std::size_t{1});
	world.settle();
	CHECK(mirror(world, "Rock")->entries == songs({"a", "b", "c"}));
}

TEST(repair_one_unreadable_mirror_does_not_drop_another_ones_revert) {
	World world;
	world.catch_step_errors = true;
	world.main_add("Rock", songs({"a", "b", "c"}));
	add_others(world);
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"a", "c"}));
	world.user_edit("Jazz", songs({"Jazz", "added"}));
	world.settle();
	CHECK_EQ(world.follower_side.copies, 0);
	const std::vector<Id> both = {*world.main_side.find("Rock")->id, *world.main_side.find("Jazz")->id};
	world.follower_side.after_entries = [&world](std::size_t index) {
		if (world.follower_side.playlists.at(index).name == "Jazz") throw std::runtime_error("this playlist cannot be read");
	};
	CHECK_EQ(world.follower_engine.revert_to_leader(both), std::size_t{2});
	world.settle();
	world.follower_side.after_entries = nullptr;
	for (int retry = 0; retry < 3; ++retry) {
		world.follower_engine.retry_timer_fired();
		world.settle();
	}
	CHECK(mirror(world, "Rock")->entries == songs({"a", "b", "c"}));
}

namespace {

class InterruptedSide : public EncodedSide {
public:
	std::function<void()> while_creating;

	std::optional<std::size_t> create(std::string_view name, std::size_t position) override {
		const auto index = EncodedSide::create(name, position);
		const std::function<void()> interruption = std::move(while_creating);
		while_creating = nullptr;
		if (interruption) interruption();
		return index;
	}
};

}

TEST(repair_a_new_list_that_arrives_while_a_playlist_is_made_does_no_harm) {
	Platform& platform = windows_platform();
	InterruptedSide side;
	FollowerEngine engine(platform, side);
	FollowerSettings settings;
	settings.main_id = support::id_of(0xA1);
	engine.configure(settings, {});
	Manifest manifest;
	manifest.generation = 1;
	for (int i = 0; i < 40; ++i) {
		ManifestEntry entry;
		entry.id = random_id(platform);
		entry.hash = content_hash(platform, std::vector<Entry>());
		entry.name = "Playlist " + std::to_string(i);
		manifest.entries.push_back(entry);
	}
	Manifest later = manifest;
	later.generation = 2;
	std::vector<std::vector<ManifestEntry>> reused;
	side.while_creating = [&] {
		engine.manifest_received(later);
		for (int i = 0; i < 200; ++i) reused.emplace_back(manifest.entries.capacity());
		for (int i = 0; i < 200; ++i) reused.emplace_back(manifest.entries.size());
	};
	engine.connected();
	engine.manifest_received(manifest);
	while (engine.has_work()) engine.step();
	int wrong = 0;
	for (const auto& entry : later.entries) {
		int holders = 0;
		for (const auto& list : side.lists) {
			const auto tag = decode_tag(list.tag);
			if (tag && tag->playlist_id == entry.id && list.name == entry.name) ++holders;
		}
		if (holders != 1) ++wrong;
	}
	CHECK_EQ(wrong, 0);
	CHECK_EQ(side.lists.size(), std::size_t{40});
}

TEST(repair_an_answered_replace_mine_outlives_a_failed_backup) {
	World world;
	world.settings.rules = LocalRules{true, true, true};
	world.reconfigure();
	add_others(world);
	world.main_add("Rock", songs({"a", "b"}));
	world.follower_side.playlists.push_back(own_list("Rock", songs({"mine"})));
	world.connect();
	world.settle();
	CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{1});
	if (world.follower_engine.clashes().empty()) return;
	world.follower_side.fail_backups = true;
	CHECK(world.follower_engine.resolve_clash(world.follower_engine.clashes().front().id, ClashChoice::replace_mine));
	world.settle();
	world.follower_side.fail_backups = false;
	world.follower_engine.retry_timer_fired();
	world.settle();
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->entries == songs({"a", "b"}));
}

TEST(repair_a_track_put_back_where_it_was_does_not_leave_another_order_called_synced) {
	World world;
	world.settings.rules = LocalRules{true, true, true};
	world.reconfigure();
	add_others(world);
	world.main_add("Rock", songs({"1", "2", "3", "4", "5", "6"}));
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"1", "2", "3", "4", "5"}));
	world.settle();
	world.main_side.find("Rock")->entries = songs({"1", "6", "2", "3", "4", "5"});
	world.main_changed("Rock");
	world.settle();
	world.user_edit("Rock", songs({"1", "2", "3", "4", "5", "6"}));
	world.settle();
	const LocalList* rock = mirror(world, "Rock");
	CHECK(rock != nullptr);
	if (!rock) return;
	const bool equal = rock->entries == world.main_side.find("Rock")->entries;
	const MirrorStatus status = status_of(world, "Rock");
	CHECK(equal || status != MirrorStatus::synced);
}

TEST(repair_a_track_put_back_in_its_place_does_not_end_the_leaders_order) {
	World world;
	world.settings.rules = LocalRules{true, true, true};
	world.reconfigure();
	add_others(world);
	world.main_add("Rock", songs({"1", "2", "3", "4", "5", "6"}));
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"1", "2", "3", "4", "6"}));
	world.settle();
	world.user_edit("Rock", songs({"1", "2", "3", "6"}));
	world.settle();
	world.main_side.find("Rock")->entries = songs({"1", "2", "3", "8", "4", "5", "7", "6"});
	world.main_changed("Rock");
	world.settle();
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->entries == songs({"1", "2", "3", "8", "7", "6"}));
	world.user_edit("Rock", songs({"1", "2", "3", "8", "5", "7", "6"}));
	world.settle();
	world.main_side.find("Rock")->entries = songs({"6", "1", "2", "3", "8", "4", "5", "7"});
	world.main_changed("Rock");
	world.settle();
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->entries == songs({"6", "1", "2", "3", "8", "5", "7"}));
}

TEST(repair_exact_copies_asked_for_just_before_an_apply_are_still_made) {
	World world;
	world.settings.rules = LocalRules{true, true, true};
	world.reconfigure();
	add_others(world);
	world.main_add("Rock", songs({"a", "b", "c"}));
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"a", "c"}));
	world.settle();
	world.follower_side.hold_backups = true;
	CHECK_EQ(world.follower_engine.make_exact_copies(), std::size_t{1});
	world.run();
	FollowerEngine fresh(world.platform, world.follower_side);
	fresh.configure(world.settings, {});
	fresh.connected();
	fresh.manifest_received(*world.main_engine.manifest());
	world.follower_side.finish_backups(true);
	world.follower_side.hold_backups = false;
	while (fresh.has_work()) fresh.step();
	const LocalList* rock = mirror(world, "Rock");
	CHECK(rock && rock->tag);
	if (!rock || !rock->tag) return;
	CHECK(rock->tag->local.empty());
}

TEST(repair_a_question_about_deletions_can_be_answered_while_the_leader_is_away) {
	World world;
	for (const char* name : {"D1", "D2", "D3", "D4", "D5", "D6"}) world.main_add(name, songs({name}));
	for (int i = 0; i < 20; ++i) world.main_add("Keep " + std::to_string(i), songs({"k"}));
	world.connect();
	world.settle();
	world.main_side.playlists.erase(world.main_side.playlists.begin(), world.main_side.playlists.begin() + 6);
	world.main_structure_changed();
	world.settle();
	const std::size_t before = world.follower_engine.pending_deletions().size();
	world.disconnect();
	world.run();
	const std::size_t away = world.follower_engine.pending_deletions().size();
	world.connect();
	world.settle();
	CHECK_EQ(away, before);
}

TEST(repair_keep_them_pressed_as_the_line_drops_keeps_them) {
	World world;
	for (const char* name : {"D1", "D2", "D3", "D4", "D5", "D6"}) world.main_add(name, songs({name}));
	for (int i = 0; i < 20; ++i) world.main_add("Keep " + std::to_string(i), songs({"k"}));
	world.connect();
	world.settle();
	const std::vector<fakes::MainList> kept(world.main_side.playlists.begin() + 2, world.main_side.playlists.begin() + 6);
	world.main_side.playlists.erase(world.main_side.playlists.begin(), world.main_side.playlists.begin() + 6);
	world.main_structure_changed();
	world.settle();
	std::vector<Id> shown;
	for (const PendingDeletion& item : world.follower_engine.pending_deletions()) shown.push_back(item.id);
	CHECK_EQ(shown.size(), std::size_t{6});
	world.disconnect();
	world.follower_engine.resolve_deletions(false, shown);
	world.main_side.playlists.insert(world.main_side.playlists.begin(), kept.begin(), kept.end());
	world.main_structure_changed();
	world.connect();
	world.settle();
	CHECK(world.follower_side.find("D1") != nullptr);
	CHECK(world.follower_side.find("D2") != nullptr);
}

TEST(repair_the_decision_mark_stays_on_its_playlist_when_the_list_is_rearranged) {
	World world;
	add_others(world);
	world.main_add("Mix", songs({"a", "b"}));
	world.follower_side.playlists.push_back(own_list("Mix", songs({"first"})));
	world.follower_side.playlists.push_back(own_list("Mix", songs({"second"})));
	world.connect();
	world.settle();
	CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{1});
	const auto marked = [&world] {
		std::string result;
		for (std::size_t index = 0; index < world.follower_side.playlists.size(); ++index) {
			const LocalList& list = world.follower_side.playlists[index];
			if (list.name == "Mix" && world.follower_engine.status_of(index, world.follower_side.describe(index)) == MirrorStatus::clash) result += list.entries.front().path.find("first") != std::string::npos ? "first " : "second ";
		}
		return result;
	};
	const std::string before = marked();
	const std::size_t first = *world.follower_side.index_of("Mix");
	world.user_move(first + 1, first);
	CHECK_EQ(marked(), before);
	world.settle();
	CHECK_EQ(marked(), before);
}

TEST(repair_a_playlist_of_mine_is_asked_about_when_the_list_is_rearranged_during_a_pass) {
	for (const bool removed : {false, true}) {
		World world;
		world.main_add("Rock", songs({"a"}));
		world.main_add("New", songs({"n"}));
		world.main_add("Jazz", songs({"b"}));
		world.follower_side.playlists.push_back(own_list("Zero", songs({"z"})));
		world.follower_side.playlists.push_back(own_list("Rock", songs({"my rock"})));
		world.follower_side.playlists.push_back(own_list("Jazz", songs({"my jazz"})));
		world.connect();
		bool done = false;
		while (world.turn()) {
			if (done || !world.follower_side.find("New")) continue;
			done = true;
			if (removed) world.user_remove("Zero");
			else std::swap(world.follower_side.playlists[1], world.follower_side.playlists[2]);
		}
		world.settle();
		CHECK(done);
		CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{2});
		CHECK_EQ(world.follower_side.count_named("Jazz"), 1);
	}
}

TEST(repair_playlists_the_leader_stops_sharing_stay_here_as_own_playlists) {
	World world;
	std::vector<std::string> never = world.settings.ignore_names;
	for (const char* name : {"D1", "D2", "D3", "D4", "D5", "D6"}) {
		world.main_add(name, songs({name}));
		never.emplace_back(name);
	}
	add_others(world);
	world.connect();
	world.settle();
	world.user_edit("D1", songs({"D1", "mine"}));
	world.settle();
	world.main_engine.configure(never);
	world.settle();
	CHECK_EQ(world.follower_engine.pending_deletions().size(), std::size_t{0});
	CHECK_EQ(world.follower_side.removes, 0);
	CHECK_EQ(world.follower_side.copies, 0);
	for (const char* name : {"D1", "D2", "D6"}) {
		const LocalList* here = world.follower_side.find(name);
		CHECK(here && !here->tag);
		CHECK(status_of(world, name) == MirrorStatus::own);
	}
	CHECK(world.follower_side.find("D1")->entries == songs({"D1", "mine"}));
	world.main_side.find("D2")->entries = songs({"D2", "more"});
	world.main_changed("D2");
	world.settle();
	CHECK(world.follower_side.find("D2")->entries == songs({"D2"}));
	CHECK_EQ(world.follower_engine.not_wanted().size(), std::size_t{0});
	world.main_engine.configure(world.settings.ignore_names);
	world.settle();
	CHECK(mirror(world, "D3") != nullptr);
	CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{2});
	CHECK_EQ(world.follower_side.count_named("D3"), 1);
	CHECK(world.follower_side.violations.empty());
}

TEST(repair_a_playlist_that_becomes_an_autoplaylist_on_the_leader_stays_here) {
	World world;
	world.main_add("Rock", songs({"a", "b"}));
	add_others(world);
	world.connect();
	world.settle();
	world.main_side.find("Rock")->autoplaylist = true;
	world.main_structure_changed();
	world.settle();
	const LocalList* rock = world.follower_side.find("Rock");
	CHECK(rock && !rock->tag && rock->entries == songs({"a", "b"}));
	CHECK_EQ(world.follower_side.removes, 0);
}

TEST(repair_a_track_moved_on_the_leader_is_moved_here_and_not_put_in_anew) {
	World world;
	world.main_add("Rock", songs({"1", "2", "3", "4", "5", "6", "7", "8"}));
	add_others(world);
	world.connect();
	world.settle();
	world.main_side.find("Rock")->entries = songs({"2", "3", "4", "5", "6", "7", "8", "1"});
	world.main_changed("Rock");
	world.settle();
	CHECK_EQ(world.follower_side.reorders, 1);
	CHECK_EQ(world.follower_side.last_removed, std::size_t{0});
	CHECK_EQ(world.follower_side.last_inserted, std::size_t{0});
	CHECK_EQ(world.mirrors_differ(), std::string());
}

TEST(repair_changes_far_apart_leave_the_tracks_between_them_alone) {
	World world;
	world.main_add("Rock", songs({"1", "2", "3", "4", "5", "6", "7", "8"}));
	add_others(world);
	world.connect();
	world.settle();
	world.main_side.find("Rock")->entries = songs({"1", "3", "4", "5", "6", "7", "8", "9"});
	world.main_changed("Rock");
	world.settle();
	CHECK_EQ(world.follower_side.reorders, 0);
	CHECK_EQ(world.follower_side.last_removed, std::size_t{1});
	CHECK_EQ(world.follower_side.last_inserted, std::size_t{1});
	CHECK_EQ(world.mirrors_differ(), std::string());
}

TEST(repair_a_mirror_deleted_during_a_pass_does_not_send_its_new_playlist_to_another_mirror) {
	World world;
	world.main_add("X", songs({"a", "b"}));
	world.main_add("X", songs({"c", "d"}));
	add_others(world);
	world.connect();
	world.settle();
	for (auto& list : world.main_side.playlists) list.id.reset();
	world.main_side.playlists.front().entries = songs({"a", "b", "new"});
	world.follower_side.hold_backups = true;
	world.main_structure_changed();
	world.run();
	std::size_t first = SIZE_MAX;
	for (std::size_t i = 0; i < world.follower_side.playlists.size(); ++i) if (world.follower_side.playlists[i].entries == songs({"a", "b"})) first = i;
	CHECK(first != SIZE_MAX);
	world.follower_engine.playlists_removing({first});
	world.follower_side.playlists.erase(world.follower_side.playlists.begin() + static_cast<std::ptrdiff_t>(first));
	world.follower_engine.playlists_changed();
	world.follower_side.hold_backups = false;
	world.follower_side.finish_backups(true);
	world.settle();
	CHECK(world.follower_side.violations.empty());
	const LocalList* other = world.follower_side.find("X");
	CHECK(other && other->tag && other->tag->playlist_id == *world.main_side.playlists[1].id);
	CHECK(other && other->entries == songs({"c", "d"}));
	CHECK_EQ(world.follower_side.count_named("X"), 1);
}

TEST(repair_use_the_leaders_order_says_beforehand_how_many_mirrors_it_changes) {
	World world;
	world.main_add("Rock", songs({"a", "b", "c"}));
	world.main_add("Disco", songs({"d", "e", "f"}));
	add_others(world);
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"c", "a", "b"}));
	world.user_edit("Disco", songs({"f", "d", "e"}));
	world.settle();
	CHECK_EQ(world.follower_engine.own_orders(), std::size_t{2});
	mirror(world, "Disco")->locked = true;
	CHECK_EQ(world.follower_engine.own_orders(), std::size_t{1});
	CHECK_EQ(world.follower_engine.use_leader_order(), std::size_t{1});
	world.settle();
	CHECK_EQ(world.follower_engine.own_orders(), std::size_t{0});
	CHECK(mirror(world, "Rock")->entries == songs({"a", "b", "c"}));
	CHECK(mirror(world, "Disco")->entries == songs({"f", "d", "e"}));
}

TEST(repair_a_mirror_says_updating_until_the_leaders_tracks_are_in) {
	World world;
	world.catch_step_errors = true;
	world.main_add("Rock", songs({"a", "b"}));
	add_others(world);
	world.connect();
	world.settle();
	world.main_side.find("Rock")->entries = songs({"a", "b", "c"});
	world.main_changed("Rock");
	const int before = world.fetches;
	for (int guard = 0; guard < 10000 && world.fetches == before; ++guard) world.turn();
	CHECK(status_of(world, "Rock") == MirrorStatus::updating);
	world.settle();
	CHECK(status_of(world, "Rock") == MirrorStatus::synced);
	world.follower_side.throw_on_path = song("bad").path;
	world.main_side.find("Rock")->entries = songs({"a", "b", "c", "bad"});
	world.main_changed("Rock");
	world.settle();
	CHECK(status_of(world, "Rock") == MirrorStatus::update_failed);
	const int tries = world.fetches;
	world.follower_engine.playlists_changed();
	world.settle();
	CHECK_EQ(world.fetches, tries);
	world.follower_side.throw_on_path.clear();
	world.main_side.find("Rock")->entries = songs({"a", "b", "c", "bad", "d"});
	world.main_changed("Rock");
	world.settle();
	CHECK(status_of(world, "Rock") == MirrorStatus::synced);
}

TEST(repair_a_refused_playlist_goes_by_the_name_it_has_on_the_leader) {
	World world;
	world.main_add("Rock", songs({"a", "b"}));
	add_others(world);
	world.connect();
	world.settle();
	world.user_remove("Rock");
	world.settle();
	world.main_side.find("Rock")->name = "Rock 2";
	world.main_structure_changed();
	world.settle();
	CHECK_EQ(world.follower_engine.not_wanted().size(), std::size_t{1});
	CHECK_EQ(world.follower_engine.not_wanted().front().name, std::string("Rock 2"));
	for (auto& list : world.main_side.playlists) list.id.reset();
	world.main_structure_changed();
	world.settle();
	CHECK_EQ(world.follower_side.count_named("Rock 2"), 0);
	CHECK_EQ(world.follower_engine.not_wanted_now().size(), std::size_t{1});
}

TEST(repair_an_edit_of_a_new_mirror_whose_tracks_are_still_on_their_way_is_kept) {
	World world;
	add_others(world);
	world.connect();
	world.settle();
	world.main_add("Rock", songs({"a", "b"}));
	for (int guard = 0; guard < 400 && !world.follower_side.find("Rock"); ++guard) world.turn();
	CHECK(world.follower_side.find("Rock") != nullptr);
	world.disconnect();
	world.settle();
	world.user_edit("Rock", songs({"mine"}));
	world.settle();
	world.connect();
	world.settle();
	CHECK_EQ(world.follower_side.copies, 0);
	const LocalList* rock = mirror(world, "Rock");
	CHECK(rock != nullptr);
	if (rock) CHECK(rock->entries == songs({"mine", "a", "b"}));
	CHECK(status_of(world, "Rock") == MirrorStatus::edited);
}

TEST(repair_answers_given_without_the_leader_outlive_a_new_start) {
	World world;
	world.follower_side.playlists.push_back(own_list("Rock", songs({"mine"})));
	world.follower_side.allow_user_playlist_changes = true;
	for (const char* name : {"D1", "D2", "D3", "D4", "D5", "D6"}) world.main_add(name, songs({name}));
	world.main_add("Rock", songs({"a", "b"}));
	add_others(world);
	world.connect();
	world.settle();
	world.main_side.playlists.erase(world.main_side.playlists.begin(), world.main_side.playlists.begin() + 6);
	world.main_structure_changed();
	world.settle();
	CHECK_EQ(world.follower_engine.pending_deletions().size(), std::size_t{6});
	CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{1});
	CHECK(world.follower_engine.answers().empty());
	world.disconnect();
	world.settle();
	CHECK(world.follower_engine.resolve_clash(world.follower_engine.clashes().front().id, ClashChoice::replace_mine));
	world.answer_deletions(true);
	world.settle();
	const std::vector<Answer> given = world.follower_engine.answers();
	CHECK_EQ(given.size(), std::size_t{7});
	FollowerEngine fresh(world.platform, world.follower_side);
	fresh.configure(world.settings, {});
	fresh.open_answers(given);
	CHECK(fresh.answers() == given);
	CHECK_EQ(fresh.answers_waiting(), std::size_t{1});
	fresh.connected();
	fresh.manifest_received(*world.main_engine.manifest());
	for (int guard = 0; guard < 2000 && fresh.has_work(); ++guard) {
		fresh.step();
		world.follower_side.finish_backups(true);
	}
	CHECK(fresh.pending_deletions().empty() && fresh.clashes().empty());
	CHECK(world.follower_side.find("D1") == nullptr);
	CHECK(world.follower_side.find("Rock") != nullptr && world.follower_side.find("Rock")->tag.has_value());
	CHECK_EQ(world.follower_side.backups_of(BackupReason::taking_over), std::size_t{1});
	CHECK_EQ(world.follower_side.backups_of(BackupReason::deleting_mirrors), std::size_t{1});
	CHECK(fresh.answers().empty());
}

TEST(repair_very_many_mirrors_that_take_new_ids_are_saved_once) {
	World world;
	for (std::size_t i = 0; i < kSavedRemembered + 50; ++i) world.main_add("P" + std::to_string(i), {song("a" + std::to_string(i))});
	world.connect();
	world.settle();
	for (auto& list : world.main_side.playlists) {
		list.id.reset();
		list.entries.push_back(song("new"));
	}
	world.main_structure_changed();
	for (int guard = 0; guard < 40000 && world.follower_side.backups.size() < 4 && world.turn(); ++guard) {}
	CHECK_EQ(world.follower_side.backups.size(), std::size_t{1});
}

TEST(repair_a_mirror_in_another_order_never_says_synced) {
	for (const bool may_move : {true, false}) {
		World world;
		world.main_add("Rock", songs({"c", "a", "b", "c", "d", "a"}));
		add_others(world);
		set_rules(world, may_move, true, true);
		world.connect();
		world.settle();
		world.user_edit("Rock", songs({"c", "a", "b", "c", "a", "d", "a"}));
		world.settle();
		world.user_edit("Rock", songs({"c", "b", "c", "a", "d", "a"}));
		world.settle();
		CHECK_EQ(world.follower_side.copies, may_move ? 0 : 1);
		CHECK(status_of(world, "Rock") == (may_move ? MirrorStatus::edited : MirrorStatus::synced));
		leader_sets(world, "Rock", songs({"c", "a", "b", "c", "d", "a", "e"}));
		CHECK(mirror(world, "Rock")->entries == (may_move ? songs({"c", "b", "c", "a", "d", "a", "e"}) : songs({"c", "a", "b", "c", "d", "a", "e"})));
	}
}
