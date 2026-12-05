#include "test.h"

#include "fakes.h"
#include "support.h"

using namespace unison;
using fakes::LocalList;
using fakes::World;

namespace {

std::vector<Entry> tracks(std::size_t count, std::uint64_t seed) {
	return support::sample_entries(count, seed);
}

LocalList own(const std::string& name, std::vector<Entry> entries) {
	LocalList list;
	list.name = name;
	list.entries = std::move(entries);
	return list;
}

MirrorStatus status_at(World& world, std::size_t index) {
	return world.follower_engine.status_of(index, world.follower_side.describe(index));
}

MirrorStatus status(World& world, const std::string& name) {
	const auto index = world.follower_side.index_of(name);
	CHECK(index.has_value());
	return index ? status_at(world, *index) : MirrorStatus::own;
}

std::optional<std::size_t> mirror_index(World& world, const std::string& main_name) {
	const auto* source = world.main_side.find(main_name);
	if (!source || !source->id) return std::nullopt;
	for (std::size_t i = 0; i < world.follower_side.playlists.size(); ++i) {
		const LocalList& local = world.follower_side.playlists[i];
		if (local.tag && local.tag->playlist_id == *source->id) return i;
	}
	return std::nullopt;
}

ShareStatus share(World& world, const std::string& name) {
	for (std::size_t i = 0; i < world.main_side.playlists.size(); ++i) {
		if (world.main_side.playlists[i].name == name) return world.main_engine.status_of(world.main_side.describe(i));
	}
	CHECK(false);
	return ShareStatus::shared;
}

}

TEST(status_counts_only_the_changes_a_person_made) {
	LocalChanges local;
	CHECK(!count_changes(local).any());
	local.kept_out.push_back(KeptOut{11, 0, false});
	local.kept_out.push_back(KeptOut{12, 0, false});
	local.kept_out.push_back(KeptOut{13, 0, true});
	local.kept_in.push_back(KeptIn{13, 0});
	local.kept_in.push_back(KeptIn{14, 0});
	ChangeCounts counts = count_changes(local);
	CHECK_EQ(counts.removed, std::size_t{2});
	CHECK_EQ(counts.added, std::size_t{1});
	CHECK(!counts.own_order);
	CHECK(counts.any());
	LocalChanges moved;
	moved.own_order = true;
	CHECK(count_changes(moved).any());
	CHECK(count_changes(moved).own_order);
	LocalChanges paired;
	paired.kept_out.push_back(KeptOut{13, 0, true});
	paired.kept_in.push_back(KeptIn{13, 0});
	CHECK(!count_changes(paired).any());
}

TEST(status_follows_a_mirror_through_its_states) {
	World world;
	world.follower_side.playlists.push_back(own("Mine", tracks(5, 50)));
	world.main_add("Rock", tracks(30, 1));
	world.main_add("Jazz", tracks(5, 2));
	world.connect();
	world.settle();
	CHECK(status(world, "Mine") == MirrorStatus::own);
	CHECK(status(world, "Rock") == MirrorStatus::synced);
	CHECK(status(world, "Jazz") == MirrorStatus::synced);
	std::vector<Entry> fewer = world.follower_side.find("Rock")->entries;
	fewer.erase(fewer.begin(), fewer.begin() + 2);
	world.user_edit("Rock", fewer);
	world.settle();
	CHECK_EQ(world.follower_side.copies, 0);
	CHECK(status(world, "Rock") == MirrorStatus::edited);
	CHECK_EQ(count_changes(world.follower_side.find("Rock")->tag->local).removed, std::size_t{2});
	world.disconnect();
	CHECK(status(world, "Rock") == MirrorStatus::offline);
	CHECK(status(world, "Jazz") == MirrorStatus::offline);
	CHECK(status(world, "Mine") == MirrorStatus::own);
	world.connect();
	world.settle();
	CHECK(status(world, "Rock") == MirrorStatus::edited);
	CHECK(status(world, "Jazz") == MirrorStatus::synced);
	world.follower_side.find("Jazz")->locked = true;
	CHECK(status(world, "Jazz") == MirrorStatus::locked);
	world.follower_side.find("Jazz")->locked = false;
	world.user_rename("Jazz", "Selection");
	world.settle();
	CHECK(status(world, "Selection") == MirrorStatus::never_sync);
}

TEST(status_marks_only_the_playlist_a_decision_is_about) {
	World world;
	world.follower_side.playlists.push_back(own("Rock", tracks(10, 77)));
	world.follower_side.playlists.push_back(own("Rock", tracks(11, 78)));
	world.follower_side.playlists.push_back(own("Jazz", tracks(4, 79)));
	world.main_add("Rock", tracks(30, 1));
	world.connect();
	world.settle();
	CHECK_EQ(world.follower_engine.clashes().size(), std::size_t{1});
	CHECK(status_at(world, 0) == MirrorStatus::clash);
	CHECK(status_at(world, 1) == MirrorStatus::own);
	CHECK(status_at(world, 2) == MirrorStatus::own);
	world.follower_side.playlists.erase(world.follower_side.playlists.begin() + 1);
	CHECK(status_at(world, 0) == MirrorStatus::clash);
	world.follower_side.playlists[0].locked = true;
	CHECK(status_at(world, 0) == MirrorStatus::own);
	world.follower_side.playlists[0].locked = false;
	CHECK(world.follower_engine.resolve_clash(world.follower_engine.clashes()[0].id, ClashChoice::keep_mine));
	world.settle();
	CHECK(world.follower_engine.clashes().empty());
	CHECK(status(world, "Rock (local)") == MirrorStatus::own);
	CHECK(status(world, "Rock") == MirrorStatus::synced);
}

TEST(status_shows_mirrors_waiting_to_be_deleted) {
	World world;
	for (int i = 0; i < 8; ++i) world.main_add("List " + std::to_string(i), tracks(3, static_cast<std::uint64_t>(i + 1)));
	world.connect();
	world.settle();
	world.main_side.playlists.erase(world.main_side.playlists.begin(), world.main_side.playlists.begin() + 5);
	world.main_structure_changed();
	world.settle();
	CHECK_EQ(world.follower_engine.pending_deletions().size(), std::size_t{5});
	CHECK(status(world, "List 0") == MirrorStatus::deleted_on_leader);
	CHECK(status(world, "List 4") == MirrorStatus::deleted_on_leader);
	CHECK(status(world, "List 7") == MirrorStatus::synced);
	world.disconnect();
	CHECK(status(world, "List 0") == MirrorStatus::offline);
}

TEST(status_shows_a_mirror_left_alone_after_repeated_copies) {
	World world;
	world.settings.rules = LocalRules{false, false, false};
	world.reconfigure();
	world.main_add("Rock", tracks(2, 1));
	world.main_add("Jazz", tracks(1, 2));
	world.connect();
	world.settle();
	for (int round = 1; round <= 4; ++round) {
		world.user_rename("Rock", "Rock [" + std::to_string(round) + "]");
		world.settle();
	}
	CHECK(world.follower_engine.left_alone() == std::vector<std::string>{"Rock"});
	const auto rock = mirror_index(world, "Rock");
	CHECK(rock.has_value());
	if (rock) CHECK(status_at(world, *rock) == MirrorStatus::left_alone);
	CHECK(status(world, "Jazz") == MirrorStatus::synced);
	world.disconnect();
	world.connect();
	world.settle();
	const auto back = mirror_index(world, "Rock");
	CHECK(back.has_value());
	if (back) CHECK(status_at(world, *back) == MirrorStatus::synced);
}

TEST(status_on_the_leader_says_what_is_shared_and_why_not) {
	World world;
	world.main_add("Rock", tracks(3, 1));
	world.main_add("Selection", tracks(2, 2));
	world.main_side.playlists.push_back({"Smart", tracks(3, 4), true, std::nullopt});
	world.main_add(std::string(kMaxNameBytes + 1, 'n'), tracks(1, 5));
	world.main_add("Huge", {Entry{std::string(kMaxPathBytes + 1, 'p'), 0}});
	world.connect();
	world.settle();
	CHECK(share(world, "Rock") == ShareStatus::shared);
	CHECK(share(world, "Selection") == ShareStatus::never_sync);
	CHECK(share(world, "Smart") == ShareStatus::autoplaylist);
	CHECK(share(world, std::string(kMaxNameBytes + 1, 'n')) == ShareStatus::name_too_long);
	CHECK(share(world, "Huge") == ShareStatus::cannot_send);
	const auto huge = mirror_index(world, "Huge");
	CHECK(!huge.has_value());
	world.main_side.find("Rock")->entries = {Entry{std::string(kMaxPathBytes + 1, 'p'), 0}};
	world.main_changed("Rock");
	world.settle();
	CHECK(share(world, "Rock") == ShareStatus::cannot_send);
	const auto rock = mirror_index(world, "Rock");
	CHECK(rock.has_value());
	if (rock) CHECK(status_at(world, *rock) == MirrorStatus::leader_holds);
}
