#pragma once

#include "core/model.h"

#include <cstdint>
#include <span>
#include <vector>

namespace unison {

inline constexpr std::uint64_t kTopAnchor = 1;

struct KeptIn {
	std::uint64_t key = 0;
	std::uint64_t after = 0;

	friend bool operator==(const KeptIn&, const KeptIn&) = default;
};

struct KeptOut {
	std::uint64_t key = 0;
	std::uint64_t after = 0;
	bool merged = false;

	friend bool operator==(const KeptOut&, const KeptOut&) = default;
};

struct LocalChanges {
	bool own_order = false;
	std::vector<KeptOut> kept_out;
	std::vector<KeptIn> kept_in;

	bool empty() const { return !own_order && kept_out.empty() && kept_in.empty(); }
	friend bool operator==(const LocalChanges&, const LocalChanges&) = default;
};

struct LocalEdit {
	bool reordered = false;
	bool returned_elsewhere = false;
	std::vector<std::uint64_t> removed;
	std::vector<std::uint64_t> added;
	std::vector<std::size_t> removed_at;
	std::vector<std::size_t> added_at;
	std::size_t cancels = 0;

	bool any() const { return reordered || !removed.empty() || !added.empty(); }
	bool moves() const { return reordered || returned_elsewhere; }
};

struct ChangeCounts {
	std::size_t removed = 0;
	std::size_t added = 0;
	bool own_order = false;

	bool any() const { return removed > 0 || added > 0 || own_order; }
};

ChangeCounts count_changes(const LocalChanges& local);

struct LocalRules {
	bool keep_order = true;
	bool keep_removed = true;
	bool keep_added = true;
};

std::uint64_t entry_key(const Entry& entry);
std::vector<std::uint64_t> entry_keys(std::span<const Entry> entries);

LocalEdit compare_with_shown(std::span<const std::uint64_t> shown, std::span<const std::uint64_t> now);
LocalEdit compare_with_shown(std::span<const std::uint64_t> shown, std::span<const std::uint64_t> now, const LocalChanges& local);
bool follows_leader(std::span<const std::uint64_t> current, std::span<const std::uint64_t> leader, const LocalChanges& local);
bool allowed(const LocalEdit& edit, const LocalRules& rules);
void absorb(LocalChanges& local, const LocalEdit& edit, std::span<const std::uint64_t> shown, std::span<const std::uint64_t> now);
std::vector<Entry> merge_with_leader(std::span<const Entry> current, std::span<const std::uint64_t> current_keys, std::span<const Entry> leader, std::span<const std::uint64_t> leader_keys, LocalChanges& local, std::vector<std::uint64_t>* result_keys);

}
