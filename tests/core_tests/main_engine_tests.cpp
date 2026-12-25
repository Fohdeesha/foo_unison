#include "test.h"

#include "fakes.h"
#include "host/platform_win.h"
#include "support.h"

#include <algorithm>

using namespace unison;
using fakes::MainList;
using fakes::MainSide;

namespace {

struct Rig {
	MainSide side;
	MainEngine engine;
	int steps = 0;

	Rig() : engine(windows_platform(), side) {
		engine.configure({"Selection", "Library Viewer Selection"});
	}

	void add(const std::string& name, std::size_t count, std::uint64_t seed = 1) {
		MainList list;
		list.name = name;
		list.entries = support::sample_entries(count, seed);
		side.playlists.push_back(std::move(list));
		engine.rescan();
	}

	void run() {
		for (int guard = 0; guard < 100000 && engine.has_work(); ++guard) {
			engine.step();
			++steps;
		}
	}

	const ManifestEntry* entry(const std::string& name) {
		const auto manifest = engine.manifest();
		if (!manifest) return nullptr;
		for (const ManifestEntry& item : manifest->entries) {
			if (item.name == name) return &item;
		}
		return nullptr;
	}
};

}

TEST(main_engine_lists_playlists_in_tab_order_with_ids_and_hashes) {
	Rig rig;
	rig.add("Rock", 10, 1);
	rig.add("Jazz", 0, 2);
	rig.add("Blues", 300, 3);
	CHECK(rig.engine.manifest() == nullptr);
	rig.run();
	const auto manifest = rig.engine.manifest();
	CHECK(manifest != nullptr);
	if (!manifest) return;
	CHECK(rig.engine.take_manifest_changed());
	CHECK(!rig.engine.take_manifest_changed());
	CHECK_EQ(manifest->generation, std::uint64_t{1});
	CHECK_EQ(manifest->entries.size(), std::size_t{3});
	const char* const names[] = {"Rock", "Jazz", "Blues"};
	for (std::size_t i = 0; i < 3 && i < manifest->entries.size(); ++i) {
		const ManifestEntry& entry = manifest->entries[i];
		CHECK_EQ(entry.name, std::string(names[i]));
		CHECK(!entry.id.is_zero());
		CHECK(rig.side.playlists[i].id == std::optional<Id>(entry.id));
		CHECK(entry.hash == content_hash(windows_platform(), rig.side.playlists[i].entries));
		CHECK_EQ(entry.entry_count, static_cast<std::uint32_t>(rig.side.playlists[i].entries.size()));
		CHECK(entry.origin.is_zero());
	}
	CHECK(manifest->entries[0].id != manifest->entries[1].id);
	CHECK_EQ(rig.side.id_writes, 3);
}

TEST(main_engine_skips_ignored_names_and_autoplaylists_and_gives_them_no_id) {
	Rig rig;
	rig.add("selection", 5);
	rig.add("LIBRARY VIEWER SELECTION", 5);
	rig.add("Rock", 5);
	rig.add("Smart", 5);
	rig.side.playlists[3].autoplaylist = true;
	rig.run();
	const auto manifest = rig.engine.manifest();
	CHECK(manifest && manifest->entries.size() == 1 && manifest->entries[0].name == "Rock");
	CHECK(!rig.side.playlists[0].id.has_value());
	CHECK(!rig.side.playlists[1].id.has_value());
	CHECK(!rig.side.playlists[3].id.has_value());
	CHECK_EQ(rig.side.id_writes, 1);
	CHECK(rig.engine.read(support::id_of(1)) == nullptr);
}

TEST(main_engine_keeps_ids_and_hashes_only_what_changed) {
	Rig rig;
	for (int i = 0; i < 20; ++i) rig.add("List " + std::to_string(i), 50, static_cast<std::uint64_t>(i + 1));
	rig.run();
	rig.engine.take_manifest_changed();
	const auto first = rig.engine.manifest();
	const int reads_after_first = rig.side.entry_reads;
	CHECK_EQ(reads_after_first, 20);

	rig.engine.rescan();
	rig.run();
	CHECK(!rig.engine.take_manifest_changed());
	CHECK(rig.engine.manifest() == first);
	CHECK_EQ(rig.side.entry_reads, reads_after_first);
	CHECK_EQ(rig.side.id_writes, 20);

	rig.side.playlists[7].entries.push_back({"file://new", 0});
	rig.engine.content_changed(*rig.side.playlists[7].id);
	rig.run();
	CHECK(rig.engine.take_manifest_changed());
	CHECK_EQ(rig.side.entry_reads, reads_after_first + 1);
	const auto second = rig.engine.manifest();
	CHECK_EQ(second->generation, std::uint64_t{2});
	for (std::size_t i = 0; i < 20; ++i) {
		CHECK(second->entries[i].id == first->entries[i].id);
		CHECK((second->entries[i].hash == first->entries[i].hash) == (i != 7));
	}
	CHECK_EQ(second->entries[7].entry_count, std::uint32_t{51});
}

TEST(main_engine_sees_renames_reorders_and_removals) {
	Rig rig;
	rig.add("A", 3, 1);
	rig.add("B", 3, 2);
	rig.add("C", 3, 3);
	rig.run();
	const Id a = *rig.side.playlists[0].id;
	const Id b = *rig.side.playlists[1].id;
	const Id c = *rig.side.playlists[2].id;
	const int reads = rig.side.entry_reads;

	rig.side.playlists[1].name = "B renamed";
	std::swap(rig.side.playlists[0], rig.side.playlists[2]);
	rig.engine.rescan();
	rig.run();
	auto manifest = rig.engine.manifest();
	CHECK_EQ(manifest->entries.size(), std::size_t{3});
	CHECK(manifest->entries[0].id == c && manifest->entries[1].id == b && manifest->entries[2].id == a);
	CHECK_EQ(manifest->entries[1].name, std::string("B renamed"));
	CHECK_EQ(rig.side.entry_reads, reads);

	rig.side.playlists.erase(rig.side.playlists.begin() + 1);
	rig.engine.rescan();
	rig.run();
	manifest = rig.engine.manifest();
	CHECK_EQ(manifest->entries.size(), std::size_t{2});
	CHECK(rig.engine.read(b) == nullptr);
	CHECK(rig.engine.read(a) != nullptr);
	CHECK_EQ(manifest->generation, std::uint64_t{3});
}

TEST(main_engine_gives_a_duplicated_playlist_a_new_id_and_the_one_that_had_it_keeps_the_old) {
	Rig rig;
	rig.add("Rock", 5, 1);
	rig.run();
	const Id original = *rig.side.playlists[0].id;
	MainList copy = rig.side.playlists[0];
	copy.name = "Rock copy";
	rig.side.playlists.push_back(copy);
	rig.side.playlists.insert(rig.side.playlists.begin(), copy);
	rig.side.playlists[0].name = "Rock first";
	rig.engine.rescan();
	rig.run();
	CHECK(rig.side.playlists[1].id == std::optional<Id>(original));
	CHECK(rig.side.playlists[0].id.has_value() && *rig.side.playlists[0].id != original);
	CHECK(rig.side.playlists[2].id.has_value() && *rig.side.playlists[2].id != original);
	CHECK(*rig.side.playlists[0].id != *rig.side.playlists[2].id);
	const auto manifest = rig.engine.manifest();
	CHECK_EQ(manifest->entries.size(), std::size_t{3});
}

TEST(main_engine_two_playlists_with_one_name_are_both_listed) {
	Rig rig;
	rig.add("Same", 3, 1);
	rig.add("Same", 4, 2);
	rig.run();
	const auto manifest = rig.engine.manifest();
	CHECK_EQ(manifest->entries.size(), std::size_t{2});
	CHECK(manifest->entries[0].id != manifest->entries[1].id);
	CHECK_EQ(manifest->entries[0].entry_count, std::uint32_t{3});
	CHECK_EQ(manifest->entries[1].entry_count, std::uint32_t{4});
}

TEST(main_engine_reads_a_playlist_by_id_from_its_current_place) {
	Rig rig;
	rig.add("A", 3, 1);
	rig.add("B", 4, 2);
	rig.run();
	const Id b = *rig.side.playlists[1].id;
	std::swap(rig.side.playlists[0], rig.side.playlists[1]);
	rig.side.playlists[0].entries.push_back({"file://later", 0});
	const auto entries = rig.engine.read(b);
	CHECK(entries && entries->entries.size() == 5);
	rig.side.playlists[0].name = "Selection";
	CHECK(rig.engine.read(b) == nullptr);
}

TEST(main_engine_does_not_hand_over_a_playlist_that_is_not_shared_any_more) {
	Rig rig;
	rig.add("Rock", 10, 1);
	rig.run();
	CHECK(rig.side.playlists[0].id.has_value());
	const Id id = *rig.side.playlists[0].id;
	CHECK(rig.engine.read(id) != nullptr);
	rig.engine.configure({"Rock"});
	CHECK(rig.engine.read(id) == nullptr);
	rig.run();
	CHECK(rig.engine.read(id) == nullptr);
	rig.engine.configure({});
	CHECK(rig.engine.read(id) != nullptr);
	rig.side.playlists[0].autoplaylist = true;
	CHECK(rig.engine.read(id) == nullptr);
}

TEST(main_engine_hands_over_nothing_for_a_playlist_it_cannot_send) {
	Rig rig;
	rig.add("Rock", 3, 1);
	rig.run();
	CHECK(rig.side.playlists[0].id.has_value());
	const Id id = *rig.side.playlists[0].id;
	rig.side.playlists[0].entries.push_back(Entry{std::string(kMaxPathBytes + 1, 'x'), 0});
	CHECK(rig.engine.read(id) == nullptr);
	rig.side.playlists[0].entries.back().path.pop_back();
	CHECK(rig.engine.read(id) != nullptr);
}

TEST(main_engine_lists_what_it_cannot_send_as_held_and_says_so_once) {
	Rig rig;
	rig.add("Fine", 3, 1);
	rig.add("Broken", 3, 2);
	rig.side.playlists[1].entries.push_back({std::string(kMaxPathBytes + 1, 'x'), 0});
	rig.add(std::string(kMaxNameBytes + 1, 'n'), 1, 3);
	rig.run();
	const auto manifest = rig.engine.manifest();
	CHECK(manifest && manifest->entries.size() == 2);
	if (manifest && manifest->entries.size() == 2) {
		CHECK(manifest->entries[0].name == "Fine" && manifest->entries[0].flags == 0);
		CHECK(manifest->entries[1].name == "Broken" && manifest->entries[1].flags == kEntryHeld);
		CHECK(manifest->entries[1].hash == ContentHash() && manifest->entries[1].entry_count == 0);
	}
	CHECK(!rig.side.playlists[2].id.has_value());
	CHECK_EQ(rig.engine.take_log().size(), std::size_t{2});
	rig.engine.rescan();
	rig.run();
	rig.engine.content_changed(*rig.side.playlists[1].id);
	rig.run();
	CHECK(rig.engine.take_log().empty());
	rig.side.playlists[1].entries.pop_back();
	rig.engine.content_changed(*rig.side.playlists[1].id);
	rig.run();
	CHECK_EQ(rig.engine.manifest()->entries.size(), std::size_t{2});
	CHECK_EQ(rig.engine.manifest()->entries[1].flags, std::uint8_t{0});
	CHECK(rig.engine.manifest()->entries[1].hash == content_hash(windows_platform(), rig.side.playlists[1].entries));
}

TEST(main_engine_a_shared_playlist_renamed_to_a_name_too_long_stays_listed_as_held) {
	Rig rig;
	rig.add("Fine", 3, 1);
	rig.run();
	const Id id = *rig.side.playlists[0].id;
	rig.side.playlists[0].name = std::string(kMaxNameBytes - 1, 'a') + "\xE6\xB5\x8B\xE8\xAF\x95";
	rig.engine.rescan();
	rig.run();
	const auto manifest = rig.engine.manifest();
	CHECK(manifest && manifest->entries.size() == 1);
	if (manifest && manifest->entries.size() == 1) {
		CHECK(manifest->entries[0].id == id);
		CHECK_EQ(manifest->entries[0].flags, kEntryHeld);
		CHECK_EQ(manifest->entries[0].name, std::string(kMaxNameBytes - 1, 'a'));
	}
	Bytes frame;
	CHECK(manifest && encode_frame(*manifest, frame));
}

TEST(main_engine_does_one_playlist_per_step) {
	Rig rig;
	for (int i = 0; i < 30; ++i) rig.add("List " + std::to_string(i), 10, static_cast<std::uint64_t>(i + 1));
	int most = 0;
	while (rig.engine.has_work()) {
		const int before = rig.side.entry_reads;
		rig.engine.step();
		most = (std::max)(most, rig.side.entry_reads - before);
	}
	CHECK_EQ(most, 1);
	CHECK_EQ(rig.side.entry_reads, 30);
}

TEST(main_engine_a_playlist_that_cannot_take_an_id_is_left_out_until_it_can) {
	Rig rig;
	rig.side.refuse_ids = true;
	rig.add("Rock", 3, 1);
	rig.run();
	CHECK(rig.engine.manifest() && rig.engine.manifest()->entries.empty());
	CHECK(rig.engine.take_retry_wanted());
	CHECK(!rig.engine.take_retry_wanted());
	rig.side.refuse_ids = false;
	rig.engine.rescan();
	rig.run();
	CHECK_EQ(rig.engine.manifest()->entries.size(), std::size_t{1});
}

TEST(main_engine_a_change_during_hashing_restarts_the_scan_without_losing_work) {
	Rig rig;
	for (int i = 0; i < 10; ++i) rig.add("List " + std::to_string(i), 10, static_cast<std::uint64_t>(i + 1));
	for (int i = 0; i < 5; ++i) rig.engine.step();
	rig.side.playlists.erase(rig.side.playlists.begin());
	rig.engine.rescan();
	rig.run();
	CHECK_EQ(rig.engine.manifest()->entries.size(), std::size_t{9});
	CHECK(rig.side.entry_reads <= 11);
	for (std::size_t i = 0; i < 9; ++i) {
		CHECK(rig.engine.manifest()->entries[i].hash == content_hash(windows_platform(), rig.side.playlists[i].entries));
	}
}

TEST(main_engine_notices_tabs_that_moved_without_being_told) {
	Rig rig;
	for (int i = 0; i < 6; ++i) rig.add("List " + std::to_string(i), 10, static_cast<std::uint64_t>(i + 1));
	rig.engine.step();
	rig.engine.step();
	std::swap(rig.side.playlists[3], rig.side.playlists[5]);
	rig.run();
	const auto manifest = rig.engine.manifest();
	CHECK_EQ(manifest->entries.size(), std::size_t{6});
	for (std::size_t i = 0; i < 6; ++i) {
		CHECK_EQ(manifest->entries[i].name, rig.side.playlists[i].name);
		CHECK(manifest->entries[i].hash == content_hash(windows_platform(), rig.side.playlists[i].entries));
	}
}
