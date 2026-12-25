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

void start();
void stop();
std::uint64_t save(BackupReason reason, std::vector<Playlist> playlists, std::function<bool()> wanted, std::function<void()> finished);
BackupProgress progress(std::uint64_t ticket);
std::string folder();
bool open_folder(std::string& error);

struct Saved {
	std::string folder;
	std::size_t playlists = 0;
};

using Restored = std::function<void(std::size_t playlists, const std::string& error)>;

std::vector<Saved> list();
void restore(const std::string& folder, Restored done);

}
