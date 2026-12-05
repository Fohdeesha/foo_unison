#include "core/local_changes.h"

#include <algorithm>
#include <cstring>
#include <optional>
#include <unordered_map>

namespace unison {

namespace {

using Counts = std::unordered_map<std::uint64_t, std::size_t>;

Counts count(std::span<const std::uint64_t> keys) {
	Counts counts;
	for (const std::uint64_t key : keys) ++counts[key];
	return counts;
}

std::size_t of(const Counts& counts, std::uint64_t key) {
	const auto found = counts.find(key);
	return found == counts.end() ? 0 : found->second;
}

void erase_kept_out(std::vector<KeptOut>& list, Counts& erasing) {
	if (erasing.empty()) return;
	std::vector<char> gone(list.size(), 0);
	for (const bool merged_round : {true, false}) {
		for (std::size_t i = list.size(); i > 0; --i) {
			if (gone[i - 1] || (merged_round && !list[i - 1].merged)) continue;
			const auto found = erasing.find(list[i - 1].key);
			if (found == erasing.end() || found->second == 0) continue;
			--found->second;
			gone[i - 1] = 1;
		}
	}
	std::size_t kept = 0;
	for (std::size_t i = 0; i < list.size(); ++i) {
		if (!gone[i]) list[kept++] = list[i];
	}
	list.resize(kept);
}

Counts kept_in_counts(const LocalChanges& local) {
	Counts counts;
	for (const KeptIn& item : local.kept_in) ++counts[item.key];
	return counts;
}

Counts kept_out_counts(const LocalChanges& local) {
	Counts counts;
	for (const KeptOut& item : local.kept_out) ++counts[item.key];
	return counts;
}

std::vector<std::uint64_t> anchors_before(std::span<const std::uint64_t> keys, const Counts& skipped) {
	std::vector<std::uint64_t> anchors(keys.size() + 1, kTopAnchor);
	std::uint64_t last = kTopAnchor;
	for (std::size_t i = 0; i < keys.size(); ++i) {
		if (of(skipped, keys[i]) == 0) last = keys[i];
		anchors[i + 1] = last;
	}
	return anchors;
}

std::uint64_t anchor_at(const std::vector<std::uint64_t>& anchors, std::size_t position) {
	return anchors[(std::min)(position, anchors.size() - 1)];
}

std::vector<std::size_t> complete_positions(std::span<const std::size_t> known, std::size_t total) {
	std::vector<std::size_t> positions(known.begin(), known.end());
	while (positions.size() < total) positions.push_back(SIZE_MAX);
	return positions;
}

std::vector<std::uint64_t> keys_in_walk_order(std::span<const std::uint64_t> sorted, std::span<const std::size_t> known, std::span<const std::uint64_t> list) {
	std::vector<std::uint64_t> keys;
	Counts left = count(sorted);
	for (const std::size_t position : known) {
		const std::uint64_t key = list[position];
		keys.push_back(key);
		--left[key];
	}
	for (const std::uint64_t key : sorted) {
		auto found = left.find(key);
		if (found->second == 0) continue;
		--found->second;
		keys.push_back(key);
	}
	return keys;
}

class Cancels {
public:
	explicit Cancels(const std::vector<KeptOut>& records) : m_records(records), m_used(records.size(), 0) {
		for (std::size_t i = 0; i < records.size(); ++i) {
			if (records[i].merged) continue;
			m_by_key[records[i].key].push_back(i);
			m_after.emplace(records[i].key, records[i].after);
		}
	}

	bool pick(std::uint64_t key, std::optional<std::uint64_t> near, std::optional<std::uint64_t> far, bool& moved) {
		moved = false;
		const auto found = m_by_key.find(key);
		if (found == m_by_key.end()) return false;
		std::size_t unknown = SIZE_MAX;
		std::size_t elsewhere = SIZE_MAX;
		for (const std::size_t i : found->second) {
			if (m_used[i]) continue;
			if (!near || !far) return take(i);
			const std::uint64_t after = m_records[i].after;
			if (after == 0) {
				if (unknown == SIZE_MAX) unknown = i;
				continue;
			}
			if (reaches(after, *near) || reaches(after, *far)) return take(i);
			if (elsewhere == SIZE_MAX) elsewhere = i;
		}
		if (unknown != SIZE_MAX) return take(unknown);
		if (elsewhere == SIZE_MAX) return false;
		moved = true;
		return take(elsewhere);
	}

	std::vector<KeptOut> remaining() const {
		std::vector<KeptOut> left;
		left.reserve(m_records.size());
		for (std::size_t i = 0; i < m_records.size(); ++i) {
			if (!m_used[i]) left.push_back(m_records[i]);
		}
		return left;
	}

private:
	bool reaches(std::uint64_t after, std::uint64_t target) const {
		for (int step = 0; step < kAnchorSteps; ++step) {
			if (after == target) return true;
			const auto next = m_after.find(after);
			if (next == m_after.end()) return false;
			after = next->second;
		}
		return false;
	}

	bool take(std::size_t index) {
		m_used[index] = 1;
		return true;
	}

	static constexpr int kAnchorSteps = 32;
	const std::vector<KeptOut>& m_records;
	std::vector<char> m_used;
	std::unordered_map<std::uint64_t, std::vector<std::size_t>> m_by_key;
	std::unordered_map<std::uint64_t, std::uint64_t> m_after;
};

Counts with_added(const Counts& own, std::span<const std::uint64_t> added) {
	Counts skipped = own;
	for (const std::uint64_t key : added) ++skipped[key];
	return skipped;
}

std::vector<char> skipped_by_records(std::span<const std::uint64_t> leader_keys, const std::vector<KeptOut>& records) {
	std::vector<char> skip(leader_keys.size(), 0);
	if (records.empty()) return skip;
	std::unordered_map<std::uint64_t, std::vector<std::size_t>> places;
	std::unordered_map<std::uint64_t, std::size_t> first;
	for (const KeptOut& record : records) {
		places.emplace(record.key, std::vector<std::size_t>());
		if (record.after > kTopAnchor) first.emplace(record.after, SIZE_MAX);
	}
	for (std::size_t i = 0; i < leader_keys.size(); ++i) {
		const auto place = places.find(leader_keys[i]);
		if (place != places.end()) place->second.push_back(i);
		const auto anchor = first.find(leader_keys[i]);
		if (anchor != first.end() && anchor->second == SIZE_MAX) anchor->second = i;
	}
	for (const KeptOut& record : records) {
		const std::vector<std::size_t>& list = places.at(record.key);
		std::size_t from = SIZE_MAX;
		if (record.after > kTopAnchor) from = first.at(record.after);
		std::size_t pick = SIZE_MAX;
		if (from != SIZE_MAX) {
			for (const std::size_t i : list) {
				if (i > from && !skip[i]) {
					pick = i;
					break;
				}
			}
		}
		if (pick == SIZE_MAX) {
			for (const std::size_t i : list) {
				if (!skip[i]) {
					pick = i;
					break;
				}
			}
		}
		if (pick != SIZE_MAX) skip[pick] = 1;
	}
	return skip;
}

std::vector<KeptIn> place_kept_in(std::span<const std::uint64_t> now, const Counts& local_counts) {
	struct Seen {
		std::size_t total = 0;
		std::size_t seen = 0;
	};
	std::vector<KeptIn> placed;
	std::unordered_map<std::uint64_t, Seen> tracked;
	for (const auto& [key, how_many] : local_counts) {
		if (how_many > 0) tracked.emplace(key, Seen{});
	}
	if (tracked.empty()) return placed;
	for (const std::uint64_t key : now) {
		const auto found = tracked.find(key);
		if (found != tracked.end()) ++found->second.total;
	}
	std::uint64_t anchor = 0;
	for (const std::uint64_t key : now) {
		const auto found = tracked.find(key);
		if (found != tracked.end()) {
			const std::size_t index = found->second.seen++;
			const std::size_t all = found->second.total;
			const std::size_t locals = (std::min)(of(local_counts, key), all);
			if (index >= all - locals) {
				placed.push_back(KeptIn{key, anchor});
				continue;
			}
		}
		anchor = key;
	}
	return placed;
}

struct Touched {
	std::size_t in_current = 0;
	std::size_t in_leader = 0;
	std::size_t first = 0;
};

std::unordered_map<std::uint64_t, Touched> settle_records(std::span<const std::uint64_t> current_keys, std::span<const std::uint64_t> leader_keys, LocalChanges& local, Counts& kept_in, Counts& kept_out) {
	std::unordered_map<std::uint64_t, Touched> touched;
	for (const auto& item : kept_in) touched.emplace(item.first, Touched{});
	for (const auto& item : kept_out) touched.emplace(item.first, Touched{});
	if (touched.empty()) return touched;
	for (std::size_t i = 0; i < current_keys.size(); ++i) {
		const auto found = touched.find(current_keys[i]);
		if (found == touched.end()) continue;
		if (found->second.in_current == 0) found->second.first = i;
		++found->second.in_current;
	}
	for (const std::uint64_t key : leader_keys) {
		const auto found = touched.find(key);
		if (found != touched.end()) ++found->second.in_leader;
	}
	Counts erase_out;
	std::vector<std::uint64_t> merged_keys;
	Counts stand_ins;
	for (const KeptOut& item : local.kept_out) {
		if (item.merged) ++stand_ins[item.key];
	}
	for (const auto& [key, counts] : touched) {
		const long long before = static_cast<long long>(counts.in_current) - static_cast<long long>(of(kept_in, key)) + static_cast<long long>(of(kept_out, key));
		const long long change = static_cast<long long>(counts.in_leader) - (std::max)(before, 0LL);
		const std::size_t unpaired = of(kept_in, key) > of(stand_ins, key) ? of(kept_in, key) - of(stand_ins, key) : 0;
		if (change > 0 && unpaired > 0) {
			const std::size_t merged = (std::min)(unpaired, static_cast<std::size_t>(change));
			merged_keys.insert(merged_keys.end(), merged, key);
			kept_out[key] += merged;
		}
		if (change < 0 && of(kept_out, key) > 0) {
			const std::size_t gone = (std::min)(of(kept_out, key), static_cast<std::size_t>(-change));
			erase_out[key] += gone;
			kept_out[key] -= gone;
		}
		if (of(kept_out, key) > counts.in_leader) {
			const std::size_t excess = of(kept_out, key) - counts.in_leader;
			erase_out[key] += excess;
			kept_out[key] -= excess;
		}
	}
	std::sort(merged_keys.begin(), merged_keys.end());
	for (const std::uint64_t key : merged_keys) local.kept_out.push_back(KeptOut{key, 0, true});
	erase_kept_out(local.kept_out, erase_out);
	local.kept_in.erase(std::remove_if(local.kept_in.begin(), local.kept_in.end(), [&touched](const KeptIn& item) { return touched.at(item.key).in_current == 0; }), local.kept_in.end());
	kept_in = kept_in_counts(local);
	return touched;
}

struct Placed {
	long long position = 0;
	std::size_t index = 0;
};

void sort_placed(std::vector<Placed>& placed) {
	std::stable_sort(placed.begin(), placed.end(), [](const Placed& a, const Placed& b) { return a.position < b.position; });
}

std::vector<Entry> merge_in_leaders_order(std::span<const Entry> current, std::span<const std::uint64_t> current_keys, std::span<const Entry> leader, std::span<const std::uint64_t> leader_keys, const LocalChanges& local, const std::unordered_map<std::uint64_t, Touched>& touched, std::vector<std::uint64_t>* result_keys) {
	const std::vector<char> skip = skipped_by_records(leader_keys, local.kept_out);
	std::vector<std::size_t> base;
	base.reserve(leader.size());
	for (std::size_t i = 0; i < leader.size(); ++i) {
		if (!skip[i]) base.push_back(i);
	}
	std::unordered_map<std::uint64_t, long long> first_at;
	for (const KeptIn& item : local.kept_in) {
		if (item.after != 0) first_at.emplace(item.after, -2);
	}
	if (!first_at.empty()) {
		for (std::size_t p = 0; p < base.size(); ++p) {
			const auto found = first_at.find(leader_keys[base[p]]);
			if (found != first_at.end() && found->second == -2) found->second = static_cast<long long>(p);
		}
	}
	std::vector<Placed> placed;
	placed.reserve(local.kept_in.size());
	for (const KeptIn& item : local.kept_in) {
		long long position = static_cast<long long>(base.size()) - 1;
		if (item.after == 0) {
			position = -1;
		} else {
			const long long at = first_at.at(item.after);
			if (at >= 0) position = at;
		}
		placed.push_back(Placed{position, touched.at(item.key).first});
	}
	sort_placed(placed);
	std::vector<Entry> result;
	result.reserve(base.size() + placed.size());
	if (result_keys) {
		result_keys->clear();
		result_keys->reserve(base.size() + placed.size());
	}
	std::size_t next = 0;
	const auto emit_placed = [&](long long position) {
		while (next < placed.size() && placed[next].position == position) {
			result.push_back(current[placed[next].index]);
			if (result_keys) result_keys->push_back(current_keys[placed[next].index]);
			++next;
		}
	};
	emit_placed(-1);
	for (std::size_t p = 0; p < base.size(); ++p) {
		result.push_back(leader[base[p]]);
		if (result_keys) result_keys->push_back(leader_keys[base[p]]);
		emit_placed(static_cast<long long>(p));
	}
	return result;
}

std::vector<Entry> merge_in_own_order(std::span<const Entry> current, std::span<const std::uint64_t> current_keys, std::span<const Entry> leader, std::span<const std::uint64_t> leader_keys, const Counts& kept_in, const Counts& kept_out, std::vector<std::uint64_t>* result_keys) {
	constexpr std::uint64_t kFromLeader = 1ull << 63;
	struct Item {
		std::uint64_t key = 0;
		std::uint64_t place = 0;
	};
	std::vector<Item> items;
	items.reserve(current.size() + leader.size());
	for (std::size_t i = 0; i < current.size(); ++i) items.push_back(Item{current_keys[i], static_cast<std::uint64_t>(i)});
	for (std::size_t i = 0; i < leader.size(); ++i) items.push_back(Item{leader_keys[i], kFromLeader | static_cast<std::uint64_t>(i)});
	std::sort(items.begin(), items.end(), [](const Item& a, const Item& b) { return a.key != b.key ? a.key < b.key : a.place < b.place; });
	std::vector<char> keep(current.size(), 1);
	constexpr long long kSkip = -2;
	constexpr long long kInsert = -1;
	std::vector<long long> match(leader.size(), kSkip);
	for (std::size_t g = 0; g < items.size();) {
		const std::uint64_t key = items[g].key;
		std::size_t h = g;
		while (h < items.size() && items[h].key == key && (items[h].place & kFromLeader) == 0) ++h;
		const std::size_t in_current = h - g;
		std::size_t end = h;
		while (end < items.size() && items[end].key == key) ++end;
		const std::size_t in_leader = end - h;
		const std::size_t target = in_leader - (std::min)(in_leader, of(kept_out, key)) + of(kept_in, key);
		const std::size_t surplus = in_current > target ? in_current - target : 0;
		const std::size_t kept_count = in_current - surplus;
		for (std::size_t k = kept_count; k < in_current; ++k) keep[static_cast<std::size_t>(items[g + k].place)] = 0;
		const std::size_t deficit = target > kept_count ? target - kept_count : 0;
		for (std::size_t j = 0; j < in_leader; ++j) {
			const std::size_t leader_index = static_cast<std::size_t>(items[h + j].place & ~kFromLeader);
			if (j < kept_count) match[leader_index] = static_cast<long long>(items[g + j].place);
			else if (j - kept_count < deficit) match[leader_index] = kInsert;
		}
		g = end;
	}
	std::vector<std::size_t> kept_position(current.size(), 0);
	std::size_t kept_total = 0;
	for (std::size_t i = 0; i < current.size(); ++i) {
		if (keep[i]) kept_position[i] = kept_total++;
	}
	std::vector<Placed> placed;
	long long last = -1;
	for (std::size_t i = 0; i < leader.size(); ++i) {
		if (match[i] >= 0) last = static_cast<long long>(kept_position[static_cast<std::size_t>(match[i])]);
		else if (match[i] == kInsert) placed.push_back(Placed{last, i});
	}
	sort_placed(placed);
	std::vector<Entry> result;
	result.reserve(kept_total + placed.size());
	if (result_keys) {
		result_keys->clear();
		result_keys->reserve(kept_total + placed.size());
	}
	std::size_t next = 0;
	const auto emit_placed = [&](long long position) {
		while (next < placed.size() && placed[next].position == position) {
			result.push_back(leader[placed[next].index]);
			if (result_keys) result_keys->push_back(leader_keys[placed[next].index]);
			++next;
		}
	};
	emit_placed(-1);
	for (std::size_t i = 0; i < current.size(); ++i) {
		if (!keep[i]) continue;
		result.push_back(current[i]);
		if (result_keys) result_keys->push_back(current_keys[i]);
		emit_placed(static_cast<long long>(kept_position[i]));
	}
	return result;
}

}

std::uint64_t entry_key(const Entry& entry) {
	const auto mix = [](std::uint64_t value) {
		value ^= value >> 33;
		value *= 0xff51afd7ed558ccdull;
		value ^= value >> 33;
		value *= 0xc4ceb9fe1a85ec53ull;
		value ^= value >> 33;
		return value;
	};
	const char* data = entry.path.data();
	std::size_t left = entry.path.size();
	std::uint64_t hash = mix(0x9e3779b97f4a7c15ull ^ static_cast<std::uint64_t>(left));
	while (left >= 8) {
		std::uint64_t word = 0;
		std::memcpy(&word, data, 8);
		hash = mix(hash ^ word) + 0x9e3779b97f4a7c15ull;
		data += 8;
		left -= 8;
	}
	std::uint64_t tail = 0;
	if (left > 0) std::memcpy(&tail, data, left);
	hash = mix(hash ^ tail) + 0x9e3779b97f4a7c15ull;
	hash = mix(hash ^ (static_cast<std::uint64_t>(entry.subsong) | 0x5bd1e99500000000ull));
	return hash <= kTopAnchor ? hash + kTopAnchor + 1 : hash;
}

std::vector<std::uint64_t> entry_keys(std::span<const Entry> entries) {
	std::vector<std::uint64_t> keys;
	keys.reserve(entries.size());
	for (const Entry& entry : entries) keys.push_back(entry_key(entry));
	return keys;
}


LocalEdit compare_with_shown(std::span<const std::uint64_t> shown, std::span<const std::uint64_t> now) {
	LocalEdit edit;
	if (std::equal(shown.begin(), shown.end(), now.begin(), now.end())) return edit;
	std::vector<std::uint64_t> before(shown.begin(), shown.end());
	std::vector<std::uint64_t> after(now.begin(), now.end());
	std::sort(before.begin(), before.end());
	std::sort(after.begin(), after.end());
	for (std::size_t b = 0, a = 0; b < before.size() || a < after.size();) {
		if (a == after.size() || (b < before.size() && before[b] < after[a])) {
			edit.removed.push_back(before[b++]);
		} else if (b == before.size() || after[a] < before[b]) {
			edit.added.push_back(after[a++]);
		} else {
			++b;
			++a;
		}
	}
	Counts removable = count(edit.removed);
	Counts addable = count(edit.added);
	std::size_t i = 0;
	std::size_t j = 0;
	while (i < shown.size() || j < now.size()) {
		if (i < shown.size() && j < now.size() && shown[i] == now[j]) {
			++i;
			++j;
			continue;
		}
		if (i < shown.size()) {
			const auto found = removable.find(shown[i]);
			if (found != removable.end() && found->second > 0) {
				--found->second;
				edit.removed_at.push_back(i);
				++i;
				continue;
			}
		}
		if (j < now.size()) {
			const auto found = addable.find(now[j]);
			if (found != addable.end() && found->second > 0) {
				--found->second;
				edit.added_at.push_back(j);
				++j;
				continue;
			}
		}
		edit.reordered = true;
		break;
	}
	return edit;
}

LocalEdit compare_with_shown(std::span<const std::uint64_t> shown, std::span<const std::uint64_t> now, const LocalChanges& local) {
	LocalEdit edit = compare_with_shown(shown, now);
	if (edit.added.empty() || local.kept_out.empty()) return edit;
	const Counts own = kept_in_counts(local);
	const Counts skipped = with_added(own, edit.added);
	const std::vector<std::uint64_t> own_anchors = anchors_before(now, own);
	const std::vector<std::uint64_t> skipped_anchors = anchors_before(now, skipped);
	Cancels cancels(local.kept_out);
	const std::vector<std::uint64_t> added = keys_in_walk_order(edit.added, edit.added_at, now);
	const std::vector<std::size_t> added_at = complete_positions(edit.added_at, added.size());
	for (std::size_t a = 0; a < added.size(); ++a) {
		const bool known = added_at[a] != SIZE_MAX;
		bool moved = false;
		if (!cancels.pick(added[a], known ? std::optional<std::uint64_t>(anchor_at(own_anchors, added_at[a])) : std::nullopt, known ? std::optional<std::uint64_t>(anchor_at(skipped_anchors, added_at[a])) : std::nullopt, moved)) continue;
		++edit.cancels;
		if (moved) edit.reordered = true;
	}
	return edit;
}

bool allowed(const LocalEdit& edit, const LocalRules& rules) {
	if (edit.reordered && !rules.keep_order) return false;
	if (!edit.removed.empty() && !rules.keep_removed) return false;
	if (edit.added.size() > edit.cancels && !rules.keep_added) return false;
	return true;
}

void absorb(LocalChanges& local, const LocalEdit& edit, std::span<const std::uint64_t> shown, std::span<const std::uint64_t> now) {
	if (edit.reordered) local.own_order = true;
	const Counts own = kept_in_counts(local);
	Counts in = own;
	std::vector<KeptOut> out = local.kept_out;
	const std::vector<std::uint64_t> removed = keys_in_walk_order(edit.removed, edit.removed_at, shown);
	const std::vector<std::size_t> removed_at = complete_positions(edit.removed_at, removed.size());
	const std::vector<std::uint64_t> shown_anchors = removed.empty() ? std::vector<std::uint64_t>{kTopAnchor} : anchors_before(shown, own);
	for (std::size_t r = 0; r < removed.size(); ++r) {
		const std::uint64_t key = removed[r];
		const auto mine = in.find(key);
		if (mine != in.end() && mine->second > 0) {
			--mine->second;
			continue;
		}
		const std::uint64_t anchor = removed_at[r] == SIZE_MAX ? 0 : anchor_at(shown_anchors, removed_at[r]);
		out.push_back(KeptOut{key, anchor, false});
	}
	const Counts skipped = with_added(own, edit.added);
	const bool any_added = !edit.added.empty();
	const std::vector<std::uint64_t> own_anchors = any_added ? anchors_before(now, own) : std::vector<std::uint64_t>{kTopAnchor};
	const std::vector<std::uint64_t> skipped_anchors = any_added ? anchors_before(now, skipped) : std::vector<std::uint64_t>{kTopAnchor};
	Cancels cancels(out);
	const std::vector<std::uint64_t> added = keys_in_walk_order(edit.added, edit.added_at, now);
	const std::vector<std::size_t> added_at = complete_positions(edit.added_at, added.size());
	for (std::size_t a = 0; a < added.size(); ++a) {
		const bool known = added_at[a] != SIZE_MAX;
		bool moved = false;
		if (!cancels.pick(added[a], known ? std::optional<std::uint64_t>(anchor_at(own_anchors, added_at[a])) : std::nullopt, known ? std::optional<std::uint64_t>(anchor_at(skipped_anchors, added_at[a])) : std::nullopt, moved)) ++in[added[a]];
	}
	local.kept_in = place_kept_in(now, in);
	local.kept_out = cancels.remaining();
}

std::vector<Entry> merge_with_leader(std::span<const Entry> current, std::span<const Entry> leader, LocalChanges& local) {
	const std::vector<std::uint64_t> current_keys = entry_keys(current);
	const std::vector<std::uint64_t> leader_keys = entry_keys(leader);
	return merge_with_leader(current, current_keys, leader, leader_keys, local, nullptr);
}

std::vector<Entry> merge_with_leader(std::span<const Entry> current, std::span<const std::uint64_t> current_keys, std::span<const Entry> leader, std::span<const std::uint64_t> leader_keys, LocalChanges& local, std::vector<std::uint64_t>* result_keys) {
	Counts kept_in = kept_in_counts(local);
	Counts kept_out = kept_out_counts(local);
	const std::unordered_map<std::uint64_t, Touched> touched = settle_records(current_keys, leader_keys, local, kept_in, kept_out);
	if (!local.own_order) return merge_in_leaders_order(current, current_keys, leader, leader_keys, local, touched, result_keys);
	return merge_in_own_order(current, current_keys, leader, leader_keys, kept_in, kept_out, result_keys);
}

ChangeCounts count_changes(const LocalChanges& local) {
	ChangeCounts counts;
	std::unordered_map<std::uint64_t, std::size_t> added_by_key;
	for (const KeptIn& item : local.kept_in) ++added_by_key[item.key];
	counts.added = local.kept_in.size();
	for (const KeptOut& item : local.kept_out) {
		if (!item.merged) {
			++counts.removed;
			continue;
		}
		const auto partner = added_by_key.find(item.key);
		if (partner != added_by_key.end() && partner->second > 0) {
			--partner->second;
			--counts.added;
		} else {
			++counts.removed;
		}
	}
	counts.own_order = local.own_order;
	return counts;
}

}
