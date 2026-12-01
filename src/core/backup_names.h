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
