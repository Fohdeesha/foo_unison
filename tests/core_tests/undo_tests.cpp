#include "test.h"

#include "fakes.h"
#include "support.h"

#include <string>
#include <vector>

using namespace unison;
using fakes::add_others;
using fakes::leader_sets;
using fakes::LocalList;
using fakes::mirror;
using fakes::set_rules;
using fakes::song;
using fakes::songs;
using fakes::status_of;
using fakes::World;

namespace {

struct Scene : World {
	explicit Scene(std::vector<Entry> tracks) {
		set_rules(*this, true, true, true);
		main_add("Rock", std::move(tracks));
		add_others(*this);
		connect();
		settle();
	}
	void edit(std::vector<Entry> tracks) {
		user_edit("Rock", std::move(tracks));
		settle();
	}
	void undo_to(std::vector<Entry> tracks) {
		user_undo("Rock", std::move(tracks));
		settle();
	}
	void redo_to(std::vector<Entry> tracks) {
		user_redo("Rock", std::move(tracks));
		settle();
	}
	std::vector<Entry> shown() {
		const LocalList* rock = mirror(*this, "Rock");
		CHECK(rock != nullptr);
		return rock ? rock->entries : std::vector<Entry>();
	}
};

bool holds(const std::vector<Entry>& tracks, const std::string& name) {
	const Entry wanted = song(name);
	for (const Entry& entry : tracks) if (entry == wanted) return true;
	return false;
}

}

TEST(undo_of_a_removal_also_takes_what_the_leader_changed_since) {
	Scene scene(songs({"a", "b", "c"}));
	scene.edit(songs({"a", "c"}));
	leader_sets(scene, "Rock", songs({"a", "b", "c", "d"}));
	CHECK(scene.shown() == songs({"a", "c", "d"}));
	scene.undo_to(songs({"a", "b", "c"}));
	CHECK(scene.shown() == songs({"a", "b", "c", "d"}));
	CHECK(status_of(scene, "Rock") == MirrorStatus::synced);
	CHECK_EQ(scene.follower_side.copies, 0);
}

TEST(undo_is_told_from_the_same_tracks_put_in_by_hand) {
	Scene scene(songs({"a", "b", "c"}));
	scene.edit(songs({"a", "c"}));
	leader_sets(scene, "Rock", songs({"a", "b", "c", "d"}));
	scene.edit(songs({"a", "b", "c"}));
	CHECK(scene.shown() == songs({"a", "b", "c"}));
	CHECK(status_of(scene, "Rock") == MirrorStatus::edited);
	CHECK_EQ(mirror(scene, "Rock")->tag->local.kept_out.size(), std::size_t{1});
}

TEST(undo_redone_brings_the_removal_back_and_keeps_what_the_leader_changed_since) {
	Scene scene(songs({"a", "b", "c"}));
	scene.edit(songs({"a", "c"}));
	scene.undo_to(songs({"a", "b", "c"}));
	CHECK(status_of(scene, "Rock") == MirrorStatus::synced);
	leader_sets(scene, "Rock", songs({"a", "b", "c", "d"}));
	CHECK(scene.shown() == songs({"a", "b", "c", "d"}));
	scene.redo_to(songs({"a", "c"}));
	CHECK(scene.shown() == songs({"a", "c", "d"}));
	CHECK(status_of(scene, "Rock") == MirrorStatus::edited);
	CHECK_EQ(scene.follower_side.copies, 0);
}

TEST(undo_of_a_move_gives_the_leaders_order_back) {
	Scene scene(songs({"a", "b", "c", "d"}));
	scene.edit(songs({"d", "a", "b", "c"}));
	CHECK(mirror(scene, "Rock")->tag->local.own_order);
	leader_sets(scene, "Rock", songs({"a", "b", "d", "c"}));
	CHECK(scene.shown() == songs({"d", "a", "b", "c"}));
	scene.undo_to(songs({"a", "b", "c", "d"}));
	CHECK(scene.shown() == songs({"a", "b", "d", "c"}));
	CHECK(status_of(scene, "Rock") == MirrorStatus::synced);
	scene.redo_to(songs({"d", "a", "b", "c"}));
	CHECK(scene.shown() == songs({"d", "a", "b", "c"}));
	CHECK(status_of(scene, "Rock") == MirrorStatus::edited);
}

TEST(undo_is_not_seen_in_tracks_that_could_be_redone_when_a_hand_put_them_in) {
	Scene scene(songs({"a", "b", "c"}));
	scene.edit(songs({"a", "c"}));
	scene.undo_to(songs({"a", "b", "c"}));
	leader_sets(scene, "Rock", songs({"a", "b", "c", "d"}));
	scene.edit(songs({"a", "c"}));
	CHECK(scene.shown() == songs({"a", "c"}));
	CHECK_EQ(mirror(scene, "Rock")->tag->local.kept_out.size(), std::size_t{2});
}

TEST(undo_and_redo_to_the_same_tracks_are_told_apart) {
	Scene scene(songs({"a", "b", "c"}));
	scene.edit(songs({"a", "b"}));
	leader_sets(scene, "Rock", songs({"a", "b"}));
	CHECK(status_of(scene, "Rock") == MirrorStatus::synced);
	scene.edit(songs({"a", "b", "c"}));
	CHECK(status_of(scene, "Rock") == MirrorStatus::edited);
	scene.undo_to(songs({"a", "b"}));
	CHECK(status_of(scene, "Rock") == MirrorStatus::synced);
	scene.redo_to(songs({"a", "b", "c"}));
	CHECK(scene.shown() == songs({"a", "b", "c"}));
	CHECK(status_of(scene, "Rock") == MirrorStatus::edited);
	scene.undo_to(songs({"a", "b"}));
	scene.undo_to(songs({"a", "b", "c"}));
	CHECK(scene.shown() == songs({"a", "b"}));
	CHECK(status_of(scene, "Rock") == MirrorStatus::synced);
}

TEST(undo_to_tracks_the_leader_had_not_been_asked_about_yet_takes_its_order) {
	Scene scene(songs({"a", "b", "c"}));
	scene.edit(songs({"a", "c"}));
	leader_sets(scene, "Rock", songs({"b", "a", "c"}));
	CHECK(scene.shown() == songs({"a", "c"}));
	scene.disconnect();
	scene.settle();
	scene.edit(songs({"a", "b", "c"}));
	scene.edit(songs({"a", "b"}));
	scene.connect();
	scene.settle();
	CHECK(scene.shown() == songs({"b", "a"}));
	scene.undo_to(songs({"a", "b", "c"}));
	CHECK(scene.shown() == songs({"b", "a", "c"}));
	CHECK(status_of(scene, "Rock") == MirrorStatus::synced);
	CHECK_EQ(scene.follower_side.copies, 0);
}

TEST(undo_without_the_leader_and_an_edit_after_it_leave_no_order_of_ones_own) {
	Scene scene(songs({"a", "b", "c", "d"}));
	scene.edit(songs({"a", "mine", "b", "c", "d"}));
	scene.main_side.find("Rock")->entries = songs({"a", "b", "c", "x", "d"});
	scene.main_changed("Rock");
	scene.undo_to(songs({"a", "b", "c", "d"}));
	CHECK(scene.shown() == songs({"a", "b", "c", "x", "d"}));
	scene.disconnect();
	scene.settle();
	scene.redo_to(songs({"a", "mine", "b", "c", "d"}));
	scene.edit(songs({"a", "b", "c", "d"}));
	CHECK(!mirror(scene, "Rock")->tag->local.own_order);
	leader_sets(scene, "Rock", songs({"a", "b", "c", "d", "x"}));
	scene.connect();
	scene.settle();
	CHECK(scene.shown() == songs({"a", "b", "c", "d", "x"}));
	CHECK(status_of(scene, "Rock") == MirrorStatus::synced);
}

TEST(undo_past_an_edit_that_became_a_copy_makes_no_second_copy) {
	Scene scene(songs({"a", "b", "c"}));
	set_rules(scene, true, false, true);
	scene.settle();
	scene.edit(songs({"a", "b", "c", "x"}));
	CHECK_EQ(scene.follower_side.copies, 0);
	scene.edit(songs({"a", "c", "x"}));
	CHECK_EQ(scene.follower_side.copies, 1);
	CHECK(scene.shown() == songs({"a", "b", "c"}));
	leader_sets(scene, "Rock", songs({"a", "b", "c", "d"}));
	scene.undo_to(songs({"a", "b", "c", "x"}));
	CHECK(holds(scene.shown(), "x") && holds(scene.shown(), "d"));
	scene.undo_to(songs({"a", "b", "c"}));
	CHECK(scene.shown() == songs({"a", "b", "c", "d"}));
	CHECK_EQ(scene.follower_side.copies, 1);
}

TEST(undo_finds_its_way_after_more_edits_than_are_remembered) {
	Scene scene(songs({"a", "b"}));
	std::vector<Entry> tracks = songs({"a", "b"});
	std::vector<std::vector<Entry>> before;
	for (int i = 0; i < 40; ++i) {
		before.push_back(tracks);
		tracks.push_back(song("x" + std::to_string(i)));
		scene.edit(tracks);
	}
	leader_sets(scene, "Rock", songs({"a", "b", "c"}));
	for (std::size_t i = 40; i-- > 30;) {
		scene.undo_to(before[i]);
		CHECK(holds(scene.shown(), "c"));
		CHECK_EQ(scene.shown().size(), before[i].size() + 1);
	}
	CHECK_EQ(scene.follower_side.copies, 0);
}

TEST(undo_history_of_a_mirror_moves_on_with_a_new_id_of_its_playlist) {
	Scene scene(songs({"a", "b", "c"}));
	scene.edit(songs({"a", "c"}));
	for (auto& list : scene.main_side.playlists) list.id.reset();
	scene.main_structure_changed();
	scene.settle();
	leader_sets(scene, "Rock", songs({"a", "b", "c", "d"}));
	CHECK(scene.shown() == songs({"a", "c", "d"}));
	scene.undo_to(songs({"a", "b", "c"}));
	CHECK(scene.shown() == songs({"a", "b", "c", "d"}));
	CHECK(status_of(scene, "Rock") == MirrorStatus::synced);
}

TEST(an_edit_is_written_down_before_the_timer_that_makes_copies) {
	Scene scene(songs({"a", "b", "c"}));
	CHECK(scene.follower_engine.quiet());
	scene.user_edit("Rock", songs({"a", "c"}));
	CHECK(scene.follower_engine.take_edit_timer_wanted());
	scene.run();
	CHECK_EQ(mirror(scene, "Rock")->tag->local.kept_out.size(), std::size_t{1});
	CHECK(scene.follower_engine.settled());
	CHECK(!scene.follower_engine.quiet());
	scene.follower_engine.edit_timer_fired();
	scene.run();
	CHECK(scene.follower_engine.quiet());
}

TEST(an_edit_that_needs_a_copy_waits_for_the_timer) {
	Scene scene(songs({"a", "b", "c"}));
	set_rules(scene, false, false, false);
	scene.settle();
	scene.user_edit("Rock", songs({"a", "c"}));
	scene.run();
	CHECK_EQ(scene.follower_side.copies, 0);
	CHECK(scene.shown() == songs({"a", "c"}));
	scene.follower_engine.edit_timer_fired();
	scene.run();
	CHECK_EQ(scene.follower_side.copies, 1);
	CHECK(scene.shown() == songs({"a", "b", "c"}));
}

TEST(an_edit_made_right_before_closing_makes_no_copy_at_the_next_start) {
	Scene scene(songs({"a", "b", "c"}));
	scene.user_edit("Rock", songs({"a", "c"}));
	scene.follower_engine.keep_waiting_edits();
	CHECK_EQ(mirror(scene, "Rock")->tag->local.kept_out.size(), std::size_t{1});
	FollowerEngine next(scene.platform, scene.follower_side);
	next.configure(scene.settings, {});
	next.connected();
	next.manifest_received(*scene.main_engine.manifest());
	while (next.has_work()) next.step();
	CHECK_EQ(scene.follower_side.copies, 0);
	CHECK(scene.shown() == songs({"a", "c"}));
}
