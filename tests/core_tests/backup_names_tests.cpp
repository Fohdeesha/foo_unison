#include "test.h"

#include "core/backup_names.h"
#include "host/platform_win.h"

#include <algorithm>
#include <string>
#include <vector>

using namespace unison;

namespace {

std::string name_of(const std::string& playlist) {
	BackupFileNames names(windows_platform());
	return names.next(playlist);
}

bool valid_utf8(const std::string& text) {
	std::size_t i = 0;
	while (i < text.size()) {
		const unsigned char lead = static_cast<unsigned char>(text[i]);
		std::size_t length = 1;
		if (lead >= 0xF0) length = 4;
		else if (lead >= 0xE0) length = 3;
		else if (lead >= 0xC0) length = 2;
		else if (lead >= 0x80) return false;
		if (i + length > text.size()) return false;
		for (std::size_t k = 1; k < length; ++k) {
			if ((static_cast<unsigned char>(text[i + k]) & 0xC0) != 0x80) return false;
		}
		i += length;
	}
	return true;
}

}

TEST(backup_file_names_keep_ordinary_names) {
	CHECK_EQ(name_of("Rock"), std::string("Rock.fpl"));
	CHECK_EQ(name_of("Late night (2019 mix)"), std::string("Late night (2019 mix).fpl"));
	CHECK_EQ(name_of("\xC3\x84rger \xE2\x99\xAB"), std::string("\xC3\x84rger \xE2\x99\xAB.fpl"));
}

TEST(backup_file_names_replace_what_windows_refuses) {
	CHECK_EQ(name_of("AC/DC: Live?"), std::string("AC_DC_ Live_.fpl"));
	CHECK_EQ(name_of("a<b>c\"d\\e|f*g"), std::string("a_b_c_d_e_f_g.fpl"));
	CHECK_EQ(name_of(std::string("tab\there\x01")), std::string("tab_here_.fpl"));
}

TEST(backup_file_names_avoid_device_names) {
	CHECK_EQ(name_of("CON"), std::string("_CON.fpl"));
	CHECK_EQ(name_of("con.txt"), std::string("_con.txt.fpl"));
	CHECK_EQ(name_of("COM1"), std::string("_COM1.fpl"));
	CHECK_EQ(name_of("lpt9"), std::string("_lpt9.fpl"));
	CHECK_EQ(name_of("NUL  "), std::string("_NUL.fpl"));
	CHECK_EQ(name_of("COM0"), std::string("_COM0.fpl"));
	CHECK_EQ(name_of("lpt0.x"), std::string("_lpt0.x.fpl"));
	CHECK_EQ(name_of("COM\xC2\xB9"), std::string("_COM\xC2\xB9.fpl"));
	CHECK_EQ(name_of("lpt\xC2\xB3.mix"), std::string("_lpt\xC2\xB3.mix.fpl"));
	CHECK_EQ(name_of("COM\xC2\xB4"), std::string("COM\xC2\xB4.fpl"));
	CHECK_EQ(name_of("COM10"), std::string("COM10.fpl"));
	CHECK_EQ(name_of("CONSOLE"), std::string("CONSOLE.fpl"));
}

TEST(backup_file_names_trim_what_windows_would_drop) {
	CHECK_EQ(name_of("Name. . ."), std::string("Name.fpl"));
	CHECK_EQ(name_of("   Spaced   "), std::string("Spaced.fpl"));
	CHECK_EQ(name_of(""), std::string("Playlist.fpl"));
	CHECK_EQ(name_of("..."), std::string("Playlist.fpl"));
	CHECK_EQ(name_of("   "), std::string("Playlist.fpl"));
}

TEST(backup_file_names_cut_long_names_on_a_character_boundary) {
	const std::string ascii(200, 'x');
	CHECK_EQ(name_of(ascii), std::string(kLongestBackupFileName, 'x') + ".fpl");
	std::string two_byte(79, 'a');
	two_byte += "\xC3\xA9tude";
	const std::string cut_two = name_of(two_byte);
	CHECK_EQ(cut_two, std::string(79, 'a') + ".fpl");
	std::string notes;
	for (int i = 0; i < 30; ++i) notes += "\xE2\x99\xAB";
	const std::string cut_three = name_of(notes);
	CHECK(valid_utf8(cut_three));
	CHECK_EQ(cut_three.size(), std::size_t{78 + 4});
}

TEST(backup_file_names_never_repeat_ignoring_case) {
	BackupFileNames names(windows_platform());
	CHECK_EQ(names.next("Rock"), std::string("Rock.fpl"));
	CHECK_EQ(names.next("rock"), std::string("rock (2).fpl"));
	CHECK_EQ(names.next("ROCK"), std::string("ROCK (3).fpl"));
	CHECK_EQ(names.next("\xC3\x84rger"), std::string("\xC3\x84rger.fpl"));
	CHECK_EQ(names.next("\xC3\xA4rger"), std::string("\xC3\xA4rger (2).fpl"));
	CHECK_EQ(names.next("a/b"), std::string("a_b.fpl"));
	CHECK_EQ(names.next("a:b"), std::string("a_b (2).fpl"));
	CHECK_EQ(names.next(""), std::string("Playlist.fpl"));
	CHECK_EQ(names.next("Playlist"), std::string("Playlist (2).fpl"));
	CHECK_EQ(names.next("Rock (2)"), std::string("Rock (2) (2).fpl"));
}

TEST(backup_folder_names_carry_the_stamp_and_reason) {
	CHECK_EQ(backup_folder_name("2026-11-27 10-00-05", BackupReason::started_following), std::string("2026-11-27 10-00-05 before following"));
	CHECK_EQ(backup_folder_name("2026-11-27 10-00-05", BackupReason::deleting_mirrors), std::string("2026-11-27 10-00-05 before deleting mirrors"));
	CHECK_EQ(backup_folder_name("2026-11-27 10-00-05", BackupReason::taking_over), std::string("2026-11-27 10-00-05 before taking over playlists"));
	CHECK(backup_folder_stamped("2026-11-27 10-00-05 before following"));
	CHECK(backup_folder_stamped("2026-11-27 10-00-05 before following (2)"));
	CHECK(backup_folder_stamped("2026-11-27 10-00-05 before following.writing"));
	CHECK(!backup_folder_stamped("my stuff"));
	CHECK(!backup_folder_stamped("2026-11-27 10-00-05"));
	CHECK(!backup_folder_stamped("2026-11-27 10-00-05 "));
	CHECK(!backup_folder_stamped("2026-1x-27 10-00-05 before following"));
	CHECK(!backup_folder_stamped("2026-11-27_10-00-05 before following"));
	CHECK(!backup_folder_stamped("2026-11-27 10:00:05 before following"));
}

TEST(backup_folders_are_sorted_oldest_first_and_unfinished_ones_apart) {
	const std::vector<std::string> names = {
		"2026-11-27 10-00-05 before following",
		"my stuff",
		"2025-01-01 00-00-00 before deleting mirrors",
		"2026-11-27 10-00-05 before following (2)",
		"2026-11-26 23-59-59 before taking over playlists.writing",
		"2026-11-27 09-00-00 before taking over playlists",
		".",
		"..",
	};
	const BackupFolders folders = sort_backup_folders(names);
	const std::vector<std::string> finished = {
		"2025-01-01 00-00-00 before deleting mirrors",
		"2026-11-27 09-00-00 before taking over playlists",
		"2026-11-27 10-00-05 before following",
		"2026-11-27 10-00-05 before following (2)",
	};
	const std::vector<std::string> unfinished = {"2026-11-26 23-59-59 before taking over playlists.writing"};
	CHECK(folders.finished == finished);
	CHECK(folders.unfinished == unfinished);
}

TEST(the_backup_just_written_is_never_pruned_even_when_the_clock_went_back) {
	std::vector<std::string> names;
	for (int day = 1; day <= 30; ++day) names.push_back("2026-11-" + std::string(day < 10 ? "0" : "") + std::to_string(day) + " 10-00-00 before deleting mirrors");
	const std::string written = "2020-01-01 00-00-12 before deleting mirrors";
	names.push_back(written);
	const BackupFolders folders = sort_backup_folders(names);
	CHECK_EQ(folders.finished.front(), written);
	const std::vector<BackupPrune> plans = plan_backup_prune(folders, written);
	CHECK_EQ(plans.size(), std::size_t{1});
	if (plans.size() != 1) return;
	CHECK_EQ(plans[0].excess, std::size_t{1});
	CHECK(std::find(plans[0].candidates.begin(), plans[0].candidates.end(), written) == plans[0].candidates.end());
	if (!plans[0].candidates.empty()) CHECK_EQ(plans[0].candidates.front(), std::string("2026-11-01 10-00-00 before deleting mirrors"));
	names.pop_back();
	CHECK(plan_backup_prune(sort_backup_folders(names), "").empty());
}

TEST(the_first_backup_before_following_is_never_pruned) {
	std::vector<std::string> names;
	for (int day = 1; day <= 28; ++day) {
		const std::string date = "2026-02-" + std::string(day < 10 ? "0" : "") + std::to_string(day);
		names.push_back(date + " 10-00-00 before following");
		names.push_back(date + " 11-00-00 before following");
	}
	const std::string written = "2026-02-28 11-00-00 before following";
	const std::vector<BackupPrune> plans = plan_backup_prune(sort_backup_folders(names), written);
	CHECK_EQ(plans.size(), std::size_t{1});
	if (plans.size() != 1) return;
	CHECK_EQ(plans[0].excess, std::size_t{56 - 1 - 30});
	CHECK(std::find(plans[0].candidates.begin(), plans[0].candidates.end(), std::string("2026-02-01 10-00-00 before following")) == plans[0].candidates.end());
	CHECK(std::find(plans[0].candidates.begin(), plans[0].candidates.end(), written) == plans[0].candidates.end());
	if (!plans[0].candidates.empty()) CHECK_EQ(plans[0].candidates.front(), std::string("2026-02-01 11-00-00 before following"));
}

TEST(each_kind_of_backup_keeps_its_own_thirty) {
	std::vector<std::string> names;
	names.push_back("2026-10-01 09-00-00 before following");
	names.push_back("2026-10-02 09-00-00 before following");
	names.push_back("2026-10-03 09-00-00 before taking over playlists");
	names.push_back("2026-10-04 09-00-00 before making exact copies");
	names.push_back("2026-10-04 09-00-00 before making exact copies (2)");
	for (int day = 1; day <= 30; ++day) names.push_back("2026-11-" + std::string(day < 10 ? "0" : "") + std::to_string(day) + " 10-00-00 before deleting mirrors");
	const std::string written = "2026-12-01 10-00-00 before deleting mirrors";
	names.push_back(written);
	const std::vector<BackupPrune> plans = plan_backup_prune(sort_backup_folders(names), written);
	CHECK_EQ(plans.size(), std::size_t{1});
	if (plans.size() != 1) return;
	CHECK_EQ(plans[0].excess, std::size_t{1});
	CHECK(!plans[0].candidates.empty());
	if (!plans[0].candidates.empty()) CHECK_EQ(plans[0].candidates[0], std::string("2026-11-01 10-00-00 before deleting mirrors"));
	for (const std::string& kept : {std::string("2026-10-01 09-00-00 before following"), std::string("2026-10-03 09-00-00 before taking over playlists"), std::string("2026-10-04 09-00-00 before making exact copies")}) {
		CHECK(std::find(plans[0].candidates.begin(), plans[0].candidates.end(), kept) == plans[0].candidates.end());
	}
	std::vector<std::string> following;
	for (int day = 1; day <= 31; ++day) following.push_back("2026-08-" + std::string(day < 10 ? "0" : "") + std::to_string(day) + " 10-00-00 before following");
	following.push_back("2026-07-01 10-00-00 before taking over playlists");
	CHECK(plan_backup_prune(sort_backup_folders(following), "2026-08-31 10-00-00 before following").empty());
	following.push_back("2026-09-01 10-00-00 before following");
	const std::vector<BackupPrune> rotated = plan_backup_prune(sort_backup_folders(following), "2026-09-01 10-00-00 before following");
	CHECK_EQ(rotated.size(), std::size_t{1});
	if (rotated.size() == 1 && !rotated[0].candidates.empty()) {
		CHECK_EQ(rotated[0].excess, std::size_t{1});
		CHECK_EQ(rotated[0].candidates.front(), std::string("2026-08-02 10-00-00 before following"));
		CHECK(std::find(rotated[0].candidates.begin(), rotated[0].candidates.end(), std::string("2026-07-01 10-00-00 before taking over playlists")) == rotated[0].candidates.end());
	}
	CHECK_EQ(backup_folder_kind("2026-10-04 09-00-00 before making exact copies (2)"), std::string("before making exact copies"));
	CHECK_EQ(backup_folder_kind("2026-10-04 09-00-00 before following"), std::string("before following"));
	CHECK_EQ(backup_folder_kind("2026-10-04 09-00-00 something (x)"), std::string("something (x)"));
}

TEST(backup_playlists_keep_their_real_names_whatever_is_in_them) {
	const std::vector<SavedPlaylist> playlists = {{"AC_DC.fpl", "AC/DC"}, {"a_b.fpl", "a\tb\\t\r\nc\\"}, {"Playlist.fpl", ""}, {"\xC3\x84rger.fpl", "\xC3\x84rger"}};
	CHECK(decode_backup_names(encode_backup_names(playlists)) == playlists);
	CHECK(decode_backup_names("").empty());
	CHECK(decode_backup_names("no tab here\r\n\tno file\r\n").empty());
	CHECK((decode_backup_names("Rock.fpl\tRock") == std::vector<SavedPlaylist>{{"Rock.fpl", "Rock"}}));
	CHECK((decode_backup_names("Rock.fpl\tRo\\xck\\") == std::vector<SavedPlaylist>{{"Rock.fpl", "Ro\\xck\\"}}));
}

TEST(backup_playlists_are_listed_in_their_order_and_files_without_a_name_after_them) {
	const std::string text = encode_backup_names({{"b.fpl", "Second/b"}, {"gone.fpl", "Gone"}, {"a.fpl", "First/a"}});
	const std::vector<SavedPlaylist> found = playlists_in_backup(text, {"a.fpl", "z.fpl", "b.fpl", "c.fpl"});
	CHECK((found == std::vector<SavedPlaylist>{{"b.fpl", "Second/b"}, {"a.fpl", "First/a"}, {"c.fpl", "c"}, {"z.fpl", "z"}}));
	CHECK((playlists_in_backup("", {"Rock (2).fpl", "Rock.fpl"}) == std::vector<SavedPlaylist>{{"Rock (2).fpl", "Rock (2)"}, {"Rock.fpl", "Rock"}}));
}
