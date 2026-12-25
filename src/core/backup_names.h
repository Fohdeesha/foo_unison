#pragma once

#include "core/mirror.h"
#include "core/platform.h"

#include <string>
#include <string_view>
#include <vector>

namespace unison {

inline constexpr std::size_t kLongestBackupFileName = 80;
inline constexpr std::size_t kBackupsKept = 30;
inline constexpr std::string_view kBackupWritingSuffix = ".writing";
inline constexpr std::string_view kBackupNamesFile = "names.txt";
inline constexpr std::string_view kBackupPlaylistSuffix = ".fpl";

const char* backup_reason_words(BackupReason reason);
std::string backup_folder_name(std::string_view stamp, BackupReason reason);
bool backup_folder_stamped(std::string_view name);

class BackupFileNames {
public:
	explicit BackupFileNames(Platform& platform) : m_platform(platform) {}
	std::string next(std::string_view playlist_name);

private:
	Platform& m_platform;
	std::vector<std::string> m_taken;
};

struct SavedPlaylist {
	std::string file;
	std::string name;

	friend bool operator==(const SavedPlaylist&, const SavedPlaylist&) = default;
};

std::string encode_backup_names(const std::vector<SavedPlaylist>& playlists);
std::vector<SavedPlaylist> decode_backup_names(std::string_view text);
std::vector<SavedPlaylist> playlists_in_backup(std::string_view names_text, std::vector<std::string> files);

struct BackupFolders {
	std::vector<std::string> finished;
	std::vector<std::string> unfinished;
};

BackupFolders sort_backup_folders(const std::vector<std::string>& names);

struct BackupPrune {
	std::size_t excess = 0;
	std::vector<std::string> candidates;
};

std::string backup_folder_kind(std::string_view name);
std::vector<BackupPrune> plan_backup_prune(const BackupFolders& folders, std::string_view just_written);

}
