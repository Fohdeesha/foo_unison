#pragma once

#include "core/mirror.h"

#include <cstdint>
#include <functional>
#include <string>
#include <vector>

namespace unison::backups {

struct Playlist {
	std::string name;
	metadb_handle_list items;
};

inline constexpr std::size_t kKept = 30;

void start();
void stop();
std::uint64_t save(BackupReason reason, std::vector<Playlist> playlists, std::function<bool()> wanted, std::function<void()> finished);
BackupProgress progress(std::uint64_t ticket);
std::string folder();
bool open_folder(std::string& error);

}
