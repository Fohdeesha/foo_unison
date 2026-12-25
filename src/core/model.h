#pragma once

#include "core/bytes.h"

#include <array>
#include <compare>
#include <cstdint>
#include <string>
#include <vector>

namespace unison {

inline constexpr std::uint8_t kProtocolMajor = 1;
inline constexpr std::uint8_t kProtocolMinor = 0;
inline constexpr std::uint16_t kDefaultPort = 47816;

inline constexpr std::size_t kMaxFramePayload = std::size_t{1} << 20;
inline constexpr std::size_t kMaxPartBytes = std::size_t{256} << 10;
inline constexpr std::size_t kMaxPathBytes = 32768;
inline constexpr std::size_t kMaxNameBytes = 1024;
inline constexpr std::uint32_t kMaxManifestEntries = 16384;
inline constexpr std::uint32_t kMaxPlaylistEntries = 1000000;
inline constexpr std::size_t kMaxPlaylistPathBytes = std::size_t{256} << 20;
inline constexpr std::size_t kFreeExpansionBytes = std::size_t{16} << 20;
inline constexpr std::size_t kMostExpansion = 1024;
inline constexpr std::size_t kMaxFollowers = 16;
inline constexpr std::uint8_t kEntryHeld = 1;
inline constexpr std::uint8_t kEntryNotShared = 2;

struct Id {
	std::array<std::uint8_t, 16> bytes{};

	bool is_zero() const {
		for (std::uint8_t byte : bytes) {
			if (byte != 0) return false;
		}
		return true;
	}
	ByteView view() const { return ByteView(bytes); }
	friend auto operator<=>(const Id&, const Id&) = default;
};

struct ContentHash {
	std::array<std::uint8_t, 16> bytes{};

	ByteView view() const { return ByteView(bytes); }
	friend auto operator<=>(const ContentHash&, const ContentHash&) = default;
};

using Nonce = std::array<std::uint8_t, 16>;
using Proof = std::array<std::uint8_t, 32>;

struct Entry {
	std::string path;
	std::uint32_t subsong = 0;

	friend bool operator==(const Entry&, const Entry&) = default;
};

struct PlaylistContent {
	ContentHash hash;
	std::vector<Entry> entries;
};

struct ManifestEntry {
	Id id;
	ContentHash hash;
	std::uint32_t entry_count = 0;
	Id origin;
	std::string name;
	std::uint8_t flags = 0;

	friend bool operator==(const ManifestEntry&, const ManifestEntry&) = default;
};

struct Manifest {
	std::uint64_t generation = 0;
	std::vector<ManifestEntry> entries;

	friend bool operator==(const Manifest&, const Manifest&) = default;
};

bool store_as_saved(std::span<Entry> entries);
std::string to_hex(ByteView bytes);
bool from_hex(std::string_view text, std::span<std::uint8_t> out);

}
