#pragma once

#include "core/model.h"

#include <cstdint>
#include <span>
#include <vector>

namespace unison {

struct KeptIn {
	std::uint64_t key = 0;
	std::uint64_t after = 0;

	friend bool operator==(const KeptIn&, const KeptIn&) = default;
};

struct LocalChanges {
	bool own_order = false;
	std::vector<std::uint64_t> kept_out;
	std::vector<KeptIn> kept_in;

	bool empty() const { return !own_order && kept_out.empty() && kept_in.empty(); }
	friend bool operator==(const LocalChanges&, const LocalChanges&) = default;
};

struct LocalEdit {
	bool reordered = false;
	std::vector<std::uint64_t> removed;
	std::vector<std::uint64_t> added;

	bool any() const { return reordered || !removed.empty() || !added.empty(); }
};

struct LocalRules {
	bool keep_order = true;
	bool keep_removed = true;
	bool keep_added = true;
};

std::uint64_t entry_key(const Entry& entry);
std::vector<std::uint64_t> entry_keys(std::span<const Entry> entries);

LocalEdit compare_with_shown(std::span<const std::uint64_t> shown, std::span<const std::uint64_t> now);
bool allowed(const LocalEdit& edit, const LocalRules& rules);
void absorb(LocalChanges& local, const LocalEdit& edit, std::span<const std::uint64_t> now);
std::vector<Entry> merge_with_leader(std::span<const Entry> current, std::span<const Entry> leader, LocalChanges& local);
std::vector<Entry> merge_with_leader(std::span<const Entry> current, std::span<const std::uint64_t> current_keys, std::span<const Entry> leader, std::span<const std::uint64_t> leader_keys, LocalChanges& local, std::vector<std::uint64_t>* result_keys);

}
