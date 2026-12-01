#include "test.h"

#include "fakes.h"
#include "host/platform_win.h"
#include "support.h"

#include <algorithm>
#include <memory>
#include <set>
#include <string>
#include <vector>

using namespace unison;
using fakes::LocalList;
using fakes::World;

namespace {

Entry song(const std::string& name) {
	return Entry{"file://D:\\Music\\Audit\\" + name + ".flac", 0};
}

std::vector<Entry> songs(std::initializer_list<const char*> names) {
	std::vector<Entry> result;
	for (const char* name : names) result.push_back(song(name));
	return result;
}

void keep_everything(World& world) {
	world.settings.rules = LocalRules{true, true, true};
	world.reconfigure();
}

LocalList own(const std::string& name, std::vector<Entry> entries) {
	LocalList list;
	list.name = name;
	list.entries = std::move(entries);
	return list;
}

LocalList* mirror(World& world, const std::string& name) {
	const auto* source = world.main_side.find(name);
	if (!source || !source->id) return nullptr;
	for (LocalList& local : world.follower_side.playlists) {
		if (local.tag && local.tag->main_id == world.settings.main_id && local.tag->playlist_id == *source->id) return &local;
	}
	return nullptr;
}

void leader_sets(World& world, const std::string& name, std::vector<Entry> entries) {
	world.main_side.find(name)->entries = std::move(entries);
	world.main_changed(name);
	world.settle();
}

std::string names_of(const std::vector<Entry>& entries) {
	std::string text;
	for (const Entry& entry : entries) {
		const std::size_t slash = entry.path.rfind('\\');
		text += (text.empty() ? "" : ",") + entry.path.substr(slash == std::string::npos ? 0 : slash + 1);
	}
	return text;
}

void restart_follower(World& world) {
	const std::vector<NotWanted> kept = world.follower_engine.not_wanted();
	world.main_session.reset();
	world.follower_session.reset();
	world.follower_side.prepared.clear();
	std::destroy_at(&world.follower_engine);
	std::construct_at(&world.follower_engine, world.platform, world.follower_side);
	world.follower_engine.configure(world.settings, kept);
	world.follower_engine.verify_all();
}

void settle_fully(World& world) {
	for (int round = 0; round < 4; ++round) {
		world.settle();
		world.follower_engine.retry_timer_fired();
	}
	world.settle();
}

}

TEST(audit_a_track_removed_and_put_back_elsewhere_keeps_its_new_place) {
	World world;
	keep_everything(world);
	world.main_add("Rock", songs({"a", "b", "c"}));
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"a", "c"}));
	world.settle();
	world.user_edit("Rock", songs({"a", "c", "b"}));
	world.settle();
	CHECK_EQ(world.follower_side.copies, 0);
	leader_sets(world, "Rock", songs({"a", "b", "c", "d"}));
	CHECK_EQ(names_of(mirror(world, "Rock")->entries), std::string("a.flac,c.flac,d.flac,b.flac"));
	CHECK(mirror(world, "Rock")->tag->local.own_order);
	CHECK_EQ(world.follower_side.copies, 0);
}

TEST(audit_removing_the_later_of_two_equal_tracks_leaves_the_earlier_in_place) {
	World world;
	keep_everything(world);
	world.main_add("Rock", songs({"a", "b", "a"}));
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"a", "b"}));
	world.settle();
	CHECK_EQ(world.follower_side.copies, 0);
	leader_sets(world, "Rock", songs({"a", "b", "a", "c"}));
	CHECK_EQ(names_of(mirror(world, "Rock")->entries), std::string("a.flac,b.flac,c.flac"));
}

TEST(audit_a_playlist_taken_over_as_a_mirror_keeps_a_later_edit_without_a_copy) {
	World world;
	keep_everything(world);
	world.follower_side.playlists.push_back(own("Rock", songs({"a", "b", "c"})));
	world.main_add("Rock", songs({"a", "b", "c"}));
	world.connect();
	world.settle();
	CHECK(mirror(world, "Rock") != nullptr);
	CHECK_EQ(world.counts.adopted, 1u);
	world.user_edit("Rock", songs({"a", "c"}));
	world.settle();
	CHECK_EQ(world.follower_side.copies, 0);
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->entries == songs({"a", "c"}));
	CHECK(world.follower_side.violations.empty());
}

namespace {

struct Fuzz {
	explicit Fuzz(std::uint64_t seed) : random(seed) {}

	support::Random random;
	World world;
	std::set<std::string> wanted;
	int serial = 0;
	std::string failure;

	Entry leader_track() { return Entry{"file://D:\\Leader\\" + std::to_string(++serial) + ".flac", 0}; }

	std::vector<std::size_t> mirrors() {
		std::vector<std::size_t> found;
		for (std::size_t i = 0; i < world.follower_side.playlists.size(); ++i) {
			const LocalList& list = world.follower_side.playlists[i];
			if (list.tag && list.tag->main_id == world.settings.main_id) found.push_back(i);
		}
		return found;
	}

	void leader_step() {
		auto& lists = world.main_side.playlists;
		const std::uint32_t kind = random.below(12);
		if (lists.empty() || kind == 0) {
			std::vector<Entry> entries;
			const std::uint32_t count = random.below(12);
			for (std::uint32_t i = 0; i < count; ++i) entries.push_back(leader_track());
			world.main_add("Generated " + std::to_string(++serial), std::move(entries));
			return;
		}
		auto& list = lists[random.below(static_cast<std::uint32_t>(lists.size()))];
		if (kind <= 4) {
			const auto at = list.entries.begin() + random.below(static_cast<std::uint32_t>(list.entries.size() + 1));
			list.entries.insert(at, random.below(6) == 0 && !list.entries.empty() ? list.entries.front() : leader_track());
		} else if (kind <= 6 && !list.entries.empty()) {
			list.entries.erase(list.entries.begin() + random.below(static_cast<std::uint32_t>(list.entries.size())));
		} else if (kind == 7) {
			std::reverse(list.entries.begin(), list.entries.end());
		} else if (kind == 8 && list.entries.size() > 1) {
			std::swap(list.entries[random.below(static_cast<std::uint32_t>(list.entries.size()))], list.entries[random.below(static_cast<std::uint32_t>(list.entries.size()))]);
		} else if (kind == 9) {
			list.name = "Renamed " + std::to_string(++serial);
			world.main_engine.rescan();
			return;
		} else if (kind == 10 && lists.size() > 3) {
			lists.erase(lists.begin() + random.below(static_cast<std::uint32_t>(lists.size())));
			world.main_engine.rescan();
			return;
		}
		if (list.id) world.main_engine.content_changed(*list.id);
		else world.main_engine.rescan();
	}

	void user_step() {
		const std::vector<std::size_t> found = mirrors();
		if (found.empty()) return;
		const std::size_t index = found[random.below(static_cast<std::uint32_t>(found.size()))];
		LocalList& list = world.follower_side.playlists[index];
		const Id id = list.tag->playlist_id;
		const std::uint32_t kind = random.below(20);
		if (kind <= 7) {
			Entry entry{"file://D:\\Mine\\" + std::to_string(++serial) + ".flac", 0};
			wanted.insert(entry.path);
			list.entries.insert(list.entries.begin() + random.below(static_cast<std::uint32_t>(list.entries.size() + 1)), entry);
		} else if (kind <= 12 && !list.entries.empty()) {
			const std::size_t at = random.below(static_cast<std::uint32_t>(list.entries.size()));
			wanted.erase(list.entries[at].path);
			list.entries.erase(list.entries.begin() + static_cast<std::ptrdiff_t>(at));
		} else if (kind <= 16 && list.entries.size() > 1) {
			std::swap(list.entries[random.below(static_cast<std::uint32_t>(list.entries.size()))], list.entries[random.below(static_cast<std::uint32_t>(list.entries.size()))]);
		} else if (kind == 17) {
			list.name = "Mine " + std::to_string(++serial);
		} else if (kind == 18) {
			const LocalList gone = list;
			world.follower_engine.mirror_removed_by_user(*gone.tag);
			for (const Entry& entry : gone.entries) {
				bool elsewhere = false;
				for (std::size_t other = 0; other < world.follower_side.playlists.size(); ++other) {
					if (other == index) continue;
					for (const Entry& item : world.follower_side.playlists[other].entries) elsewhere = elsewhere || item.path == entry.path;
				}
				if (!elsewhere) wanted.erase(entry.path);
			}
			world.follower_side.playlists.erase(world.follower_side.playlists.begin() + static_cast<std::ptrdiff_t>(index));
			if (world.follower_side.active_index) {
				if (*world.follower_side.active_index == index) world.follower_side.active_index.reset();
				else if (*world.follower_side.active_index > index) --*world.follower_side.active_index;
			}
			world.follower_engine.playlists_changed();
			return;
		} else {
			world.follower_side.active_index = index;
			return;
		}
		world.follower_engine.mirror_touched(id);
	}

	void refusals(bool on) {
		auto& side = world.follower_side;
		side.refuse_copy = on && random.below(3) == 0;
		side.refuse_rename = on && random.below(3) == 0;
		side.refuse_replace = on && random.below(3) == 0;
		side.refuse_create = on && random.below(3) == 0;
		side.refuse_remove = on && random.below(3) == 0;
		side.break_replace = on && random.below(4) == 0;
	}

	bool check(const char* when, bool backups_count = false) {
		if (!world.follower_side.violations.empty()) {
			failure = std::string(when) + ": " + world.follower_side.violations.front();
			return false;
		}
		std::set<std::string> present;
		for (const LocalList& list : world.follower_side.playlists) {
			for (const Entry& entry : list.entries) present.insert(entry.path);
		}
		for (const fakes::Backup& backup : world.follower_side.backups) {
			if (!backups_count || backup.reason != BackupReason::making_exact_copies || backup.progress != BackupProgress::written) continue;
			for (const LocalList& list : backup.playlists) {
				for (const Entry& entry : list.entries) present.insert(entry.path);
			}
		}
		for (const std::string& path : wanted) {
			if (present.count(path) == 0) {
				failure = std::string(when) + ": the track the user added, " + path + ", is in no playlist\n" + state();
				return false;
			}
		}
		return true;
	}

	std::string state() {
		std::string text = "leader:";
		for (const fakes::MainList& list : world.main_side.playlists) text += " [" + list.name + " " + (list.id ? to_hex(list.id->view()).substr(0, 6) : std::string("-")) + " n=" + std::to_string(list.entries.size()) + "]";
		text += "\nfollower:";
		for (const LocalList& list : world.follower_side.playlists) {
			text += "\n  [" + list.name + " n=" + std::to_string(list.entries.size());
			if (list.tag) {
				text += " tag=" + to_hex(list.tag->playlist_id.view()).substr(0, 6) + (list.tag->main_id == world.settings.main_id ? "" : " other-main") + " applied_name=" + list.tag->applied_name + (list.tag->needs_content ? " needs" : "") + (list.tag->split_hash ? " split" : "") + (list.tag->local.empty() ? "" : " local") + (list.tag->refresh ? " refresh" : "");
			}
			text += list.locked ? " locked" : "";
			text += "]";
		}
		text += "\nnot wanted:";
		for (const NotWanted& item : world.follower_engine.not_wanted()) text += " [" + item.name + " " + to_hex(item.id.view()).substr(0, 6) + "]";
		text += "\nclashes:";
		for (const Clash& clash : world.follower_engine.clashes()) text += " [" + clash.name + "]";
		text += "\npending deletions: " + std::to_string(world.follower_engine.pending_deletions().size());
		text += "\nsettled: " + std::string(world.follower_engine.settled() ? "yes" : "no") + ", last step: " + world.follower_engine.last_step();
		text += "\nlog tail:";
		const std::size_t from = world.log.size() > 25 ? world.log.size() - 25 : 0;
		for (std::size_t i = from; i < world.log.size(); ++i) text += "\n  " + world.log[i];
		return text;
	}

	bool run(int rounds) {
		world.approve_deletions = true;
		keep_everything(world);
		world.follower_side.playlists.push_back(own("Own A", songs({"o1", "o2", "o3"})));
		for (int i = 0; i < 6; ++i) {
			std::vector<Entry> entries;
			const std::uint32_t count = 4 + random.below(12);
			for (std::uint32_t t = 0; t < count; ++t) entries.push_back(leader_track());
			world.main_add("List " + std::to_string(i), std::move(entries));
		}
		world.connect();
		settle_fully(world);
		if (!check("first sync")) return false;
		for (int round = 0; round < rounds; ++round) {
			const std::uint32_t leader_ops = random.below(3);
			for (std::uint32_t i = 0; i < leader_ops; ++i) leader_step();
			const std::uint32_t user_ops = random.below(3);
			for (std::uint32_t i = 0; i < user_ops; ++i) {
				user_step();
				const int turns = static_cast<int>(random.below(12));
				for (int t = 0; t < turns; ++t) world.turn();
				if (random.below(4) == 0) world.follower_engine.edit_timer_fired();
			}
			const std::uint32_t event = random.below(30);
			if (event == 0) {
				world.disconnect();
				const int turns = static_cast<int>(random.below(20));
				for (int t = 0; t < turns; ++t) world.turn();
				world.connect();
			} else if (event == 1) {
				restart_follower(world);
				const int turns = static_cast<int>(random.below(20));
				for (int t = 0; t < turns; ++t) world.turn();
				world.connect();
			} else if (event == 2) {
				refusals(true);
				const int turns = static_cast<int>(random.below(40));
				for (int t = 0; t < turns; ++t) world.turn();
				world.follower_engine.edit_timer_fired();
				world.run();
				refusals(false);
			} else if (event == 3) {
				world.follower_engine.use_leader_order();
			}
			settle_fully(world);
			if (!check(("round " + std::to_string(round)).c_str())) return false;
		}
		refusals(false);
		const std::vector<NotWanted> skipped = world.follower_engine.not_wanted();
		for (const NotWanted& item : skipped) world.follower_engine.mirror_again(item.id);
		settle_fully(world);
		if (!check("before making exact copies")) return false;
		world.follower_engine.make_exact_copies();
		settle_fully(world);
		if (!check("after making exact copies", true)) return false;
		const std::string difference = world.mirrors_differ();
		if (!difference.empty()) {
			failure = "after making exact copies: " + difference + "\n" + state();
			return false;
		}
		const LocalList* own_list = world.follower_side.find("Own A");
		if (!own_list || own_list->entries != songs({"o1", "o2", "o3"}) || own_list->tag) {
			failure = "the user's own playlist changed";
			return false;
		}
		return true;
	}
};

}

TEST(audit_random_kept_changes_restarts_and_refusals_never_lose_a_track_the_user_added) {
	for (std::uint64_t seed = 1; seed <= 24; ++seed) {
		Fuzz fuzz(seed * 7919);
		const bool passed = fuzz.run(160);
		CHECK(passed);
		if (!passed) {
			CHECK_EQ(fuzz.failure + " (seed " + std::to_string(seed * 7919) + ")", std::string());
			break;
		}
	}
}

TEST(audit_an_edit_made_while_the_first_backup_is_written_is_kept) {
	World world;
	keep_everything(world);
	world.main_add("Rock", songs({"a", "b", "c"}));
	world.connect();
	world.settle();
	restart_follower(world);
	world.follower_side.hold_backups = true;
	world.follower_engine.require_first_backup();
	world.run();
	CHECK_EQ(world.follower_side.backups_of(BackupReason::started_following), std::size_t{0});
	world.user_edit("Rock", songs({"a", "c"}));
	world.follower_engine.edit_timer_fired();
	world.run();
	world.follower_side.finish_backups(true);
	world.connect();
	settle_fully(world);
	CHECK_EQ(world.follower_side.copies, 0);
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->entries == songs({"a", "c"}));
	CHECK(world.follower_side.violations.empty());
}

TEST(audit_a_waiting_mirror_edited_again_without_the_leader_is_copied_once_more_at_the_reconnect) {
	World world;
	world.settings.rules = LocalRules{false, false, false};
	world.reconfigure();
	world.main_add("Rock", songs({"a", "b", "c"}));
	world.connect();
	world.settle();
	world.disconnect();
	world.user_edit("Rock", songs({"a", "b"}));
	world.settle();
	CHECK_EQ(world.follower_side.copies, 1);
	world.user_edit("Rock", songs({"a"}));
	world.settle();
	world.user_edit("Rock", songs({"x"}));
	world.settle();
	CHECK_EQ(world.follower_side.copies, 1);
	world.connect();
	settle_fully(world);
	CHECK_EQ(world.follower_side.copies, 2);
	const LocalList* latest = world.follower_side.find("Rock (local 2)");
	CHECK(latest && latest->entries == songs({"x"}));
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->entries == songs({"a", "b", "c"}));
}

TEST(audit_an_edit_after_a_refused_final_mark_is_copied_not_overwritten) {
	World world;
	world.settings.rules = LocalRules{false, false, false};
	world.reconfigure();
	world.main_add("Rock", songs({"a", "b", "c"}));
	world.connect();
	world.settle();
	world.follower_side.refuse_tags_from = world.follower_side.tag_writes + 1;
	world.main_side.find("Rock")->entries = songs({"a", "b", "c", "d"});
	world.main_changed("Rock");
	world.run();
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->entries == songs({"a", "b", "c", "d"}));
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->tag->needs_content && !mirror(world, "Rock")->tag->split_hash);
	world.follower_side.refuse_tags_from = 1 << 30;
	world.user_edit("Rock", songs({"a", "d"}));
	settle_fully(world);
	CHECK_EQ(world.follower_side.copies, 1);
	const LocalList* copy = world.follower_side.find("Rock (local)");
	CHECK(copy && copy->entries == songs({"a", "d"}));
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->entries == songs({"a", "b", "c", "d"}));
}

TEST(audit_a_takeover_counts_as_saved_only_with_the_content_the_backup_read) {
	World world;
	world.follower_side.playlists.push_back(own("Rock", songs({"a", "b", "c"})));
	bool once = true;
	world.follower_side.after_entries = [&world, &once](std::size_t index) {
		if (!once || world.follower_side.playlists.at(index).name != "Rock") return;
		once = false;
		world.follower_side.playlists.at(index).entries = songs({"a", "b", "x"});
	};
	world.main_add("Rock", songs({"a", "b", "c"}));
	world.connect();
	settle_fully(world);
	CHECK(mirror(world, "Rock") == nullptr);
	world.follower_side.find("Rock")->entries = songs({"a", "b", "c"});
	world.follower_engine.playlists_changed();
	settle_fully(world);
	CHECK(mirror(world, "Rock") != nullptr);
	CHECK(world.follower_side.violations.empty());
	if (!world.follower_side.violations.empty()) CHECK_EQ(world.follower_side.violations.front(), std::string());
}

TEST(audit_a_mirror_locked_again_is_reported_again) {
	World world;
	world.main_add("Rock", songs({"a"}));
	world.connect();
	world.settle();
	const auto locked_notes = [&world] { return std::count_if(world.log.begin(), world.log.end(), [](const std::string& line) { return line.find("is locked by another component") != std::string::npos; }); };
	for (int round = 1; round <= 2; ++round) {
		mirror(world, "Rock")->locked = true;
		world.main_side.find("Rock")->entries.push_back(song("n" + std::to_string(round)));
		world.main_changed("Rock");
		world.settle();
		CHECK_EQ(locked_notes(), static_cast<std::ptrdiff_t>(round));
		mirror(world, "Rock")->locked = false;
		world.follower_engine.playlists_changed();
		world.settle();
	}
}

TEST(audit_a_name_foobar_stores_otherwise_is_not_renamed_at_every_pass) {
	World world;
	world.follower_side.store_name = [](std::string_view name) {
		std::string stored(name);
		while (!stored.empty() && stored.back() == ' ') stored.pop_back();
		return stored;
	};
	world.main_add("Rock ", songs({"a"}));
	world.connect();
	world.settle();
	CHECK(world.follower_side.find("Rock") != nullptr);
	const int renames = world.follower_side.renames;
	for (int pass = 0; pass < 5; ++pass) {
		world.main_side.playlists.front().entries.push_back(song("p" + std::to_string(pass)));
		world.main_changed("Rock ");
		world.settle();
	}
	CHECK(world.follower_side.renames - renames <= 1);
}

TEST(audit_a_duplicate_put_before_the_original_on_the_leader_does_not_take_its_mirror) {
	World world;
	world.main_add("Rock", songs({"a", "b"}));
	world.connect();
	world.settle();
	const Id id = *world.main_side.find("Rock")->id;
	fakes::MainList copy;
	copy.name = "Rock copy";
	copy.entries = songs({"a", "b"});
	copy.id = id;
	world.main_side.playlists.insert(world.main_side.playlists.begin(), copy);
	world.main_structure_changed();
	world.settle();
	CHECK(*world.main_side.find("Rock")->id == id);
	CHECK(world.main_side.find("Rock copy")->id && *world.main_side.find("Rock copy")->id != id);
	CHECK(world.follower_side.find("Rock") && world.follower_side.find("Rock")->tag && world.follower_side.find("Rock")->tag->playlist_id == id);
	CHECK_EQ(world.counts.renamed, 0u);
}

TEST(audit_a_duplicated_mirror_moved_before_the_original_does_not_become_the_mirror) {
	World world;
	world.main_add("Rock", songs({"a", "b"}));
	world.connect();
	world.settle();
	world.disconnect();
	LocalList copy = *world.follower_side.find("Rock");
	copy.name = "Rock copy";
	copy.entries.push_back(song("z"));
	copy.made_by_user = true;
	world.follower_side.playlists.insert(world.follower_side.playlists.begin(), copy);
	world.connect();
	settle_fully(world);
	const LocalList* original = world.follower_side.find("Rock");
	const LocalList* duplicate = world.follower_side.find("Rock copy");
	CHECK(original && original->tag);
	CHECK(duplicate && !duplicate->tag);
	CHECK(duplicate && duplicate->entries == songs({"a", "b", "z"}));
	CHECK_EQ(world.follower_side.copies, 0);
	CHECK_EQ(world.follower_side.count_named("Rock"), 1);
}

TEST(audit_approved_deletions_survive_a_dropped_connection) {
	World world;
	for (int i = 0; i < 6; ++i) world.main_add("List " + std::to_string(i), songs({"a"}));
	world.main_add("Kept", songs({"b"}));
	world.connect();
	world.settle();
	world.main_side.playlists.erase(world.main_side.playlists.begin(), world.main_side.playlists.begin() + 6);
	world.main_structure_changed();
	world.settle();
	CHECK_EQ(world.follower_engine.pending_deletions().size(), std::size_t{6});
	world.answer_deletions(true);
	world.disconnect();
	world.connect();
	world.settle();
	CHECK(world.follower_engine.pending_deletions().empty());
	CHECK_EQ(world.follower_side.playlists.size(), std::size_t{1});
}

TEST(audit_a_leader_whose_ids_keep_vanishing_waits_instead_of_spinning) {
	World world;
	world.main_add("Rock", songs({"a"}));
	world.main_side.lose_ids = true;
	world.run();
	CHECK(world.follower_side.violations.empty());
	CHECK(std::any_of(world.log.begin(), world.log.end(), [](const std::string& line) { return line.find("keep disappearing") != std::string::npos; }));
	CHECK(world.main_engine.take_retry_wanted());
}

TEST(audit_control_characters_in_paths_travel_as_foobar_saves_them) {
	World world;
	world.main_add("Rock", {Entry{"file://C:\\Odd\\a\tb.flac", 0}, song("c")});
	world.connect();
	world.settle();
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->entries.front().path == "file://C:\\Odd\\a_b.flac");
	restart_follower(world);
	world.connect();
	settle_fully(world);
	CHECK_EQ(world.follower_side.copies, 0);
	std::vector<Entry> raw = {Entry{"x\x01y", 0}};
	CHECK(store_as_saved(raw));
	CHECK_EQ(raw.front().path, std::string("x_y"));
	std::vector<Entry> plain = {Entry{"x\x7fy\xc3\xa9", 0}};
	CHECK(!store_as_saved(plain));
}

TEST(audit_a_list_too_long_for_one_frame_is_not_sent_and_the_last_one_stays) {
	World world;
	world.main_add("Rock", songs({"a"}));
	world.connect();
	world.settle();
	const auto first = world.main_engine.manifest();
	CHECK(first != nullptr);
	for (int i = 0; i < 1100; ++i) world.main_add(std::string(1000, 'n') + std::to_string(i), {});
	world.settle();
	CHECK(world.main_engine.manifest() == first);
	CHECK(std::any_of(world.log.begin(), world.log.end(), [](const std::string& line) { return line.find("too many playlists to list in one message") != std::string::npos; }));
	CHECK(mirror(world, "Rock") != nullptr);
	CHECK(world.follower_engine.pending_deletions().empty());
}

TEST(audit_a_playlist_replaced_by_one_of_the_same_name_in_one_update_ends_as_the_new_one) {
	World world;
	world.main_add("Rock", songs({"a", "b"}));
	world.main_add("Jazz", songs({"j"}));
	world.connect();
	world.settle();
	world.main_side.playlists.erase(world.main_side.playlists.begin());
	world.main_add("Rock", songs({"x", "y", "z"}));
	world.settle();
	CHECK_EQ(world.follower_side.count_named("Rock"), 1);
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->entries == songs({"x", "y", "z"}));
	CHECK_EQ(world.follower_side.copies, 0);
	CHECK(world.mirrors_differ().empty());
	CHECK(world.follower_side.violations.empty());
}

TEST(audit_a_mirror_with_kept_changes_is_copied_once_however_often_its_removal_is_refused) {
	World world;
	keep_everything(world);
	world.main_add("Rock", songs({"a", "b"}));
	world.main_add("Jazz", songs({"j"}));
	world.main_add("Pop", songs({"p"}));
	world.main_add("Folk", songs({"f"}));
	world.main_add("Soul", songs({"s"}));
	world.connect();
	world.settle();
	world.user_edit("Rock", songs({"a", "mine", "b"}));
	world.settle();
	CHECK_EQ(world.follower_side.copies, 0);
	world.follower_side.refuse_remove = true;
	world.main_side.playlists.erase(world.main_side.playlists.begin());
	world.main_structure_changed();
	settle_fully(world);
	settle_fully(world);
	CHECK_EQ(world.follower_side.copies, 1);
	CHECK(world.follower_side.find("Rock") != nullptr);
	world.follower_side.refuse_remove = false;
	settle_fully(world);
	CHECK_EQ(world.follower_side.copies, 1);
	const LocalList* copy = world.follower_side.find("Rock (local)");
	CHECK(copy && copy->entries == songs({"a", "mine", "b"}));
	CHECK(mirror(world, "Jazz") != nullptr);
	CHECK(world.follower_side.violations.empty());
	if (!world.follower_side.violations.empty()) CHECK_EQ(world.follower_side.violations.front(), std::string());
}

TEST(audit_content_that_arrived_before_the_connection_dropped_is_not_put_over_a_new_edit) {
	World world;
	world.settings.rules = LocalRules{false, false, false};
	world.reconfigure();
	world.main_add("Rock", songs({"a", "b", "c"}));
	world.connect();
	world.settle();
	world.disconnect();
	world.user_edit("Rock", songs({"a", "b"}));
	world.settle();
	CHECK_EQ(world.follower_side.copies, 1);
	world.follower_engine.connected();
	world.follower_engine.manifest_received(*world.main_engine.manifest());
	world.run();
	const auto id = world.follower_engine.take_fetch();
	CHECK(id.has_value());
	if (!id) return;
	const std::vector<Entry> leader = world.main_side.find("Rock")->entries;
	world.follower_engine.playlist_received(*id, content_hash(world.platform, leader), leader);
	world.follower_engine.disconnected();
	world.user_edit("Rock", songs({"x"}));
	world.follower_engine.edit_timer_fired();
	world.run();
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->entries == songs({"x"}));
	CHECK_EQ(world.follower_side.copies, 1);
	world.connect();
	settle_fully(world);
	CHECK_EQ(world.follower_side.copies, 2);
	const LocalList* latest = world.follower_side.find("Rock (local 2)");
	CHECK(latest && latest->entries == songs({"x"}));
	CHECK(mirror(world, "Rock") && mirror(world, "Rock")->entries == songs({"a", "b", "c"}));
}
