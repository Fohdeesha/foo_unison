#include "test.h"

#include "core/local_changes.h"
#include "support.h"

#include <algorithm>
#include <map>
#include <optional>
#include <string>
#include <unordered_map>
#include <vector>

using namespace unison;

namespace reference {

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

void erase_kept_out(std::vector<KeptOut>& list, std::uint64_t key, std::size_t how_many) {
	for (const bool merged_only : {true, false}) {
		for (std::size_t i = list.size(); i > 0 && how_many > 0; --i) {
			if (list[i - 1].key != key || (merged_only && !list[i - 1].merged)) continue;
			list.erase(list.begin() + static_cast<std::ptrdiff_t>(i - 1));
			--how_many;
		}
	}
}

std::uint64_t before_in(std::span<const std::uint64_t> keys, std::size_t position, const std::vector<bool>& skipped) {
	std::size_t i = position;
	while (i > 0) {
		--i;
		if (!skipped[i]) return keys[i];
	}
	return kTopAnchor;
}

bool removed_from_there(std::uint64_t after, std::uint64_t target, const std::vector<KeptOut>& original) {
	for (int step = 0; step < 32; ++step) {
		if (after == target) return true;
		const auto record = std::find_if(original.begin(), original.end(), [after](const KeptOut& item) { return !item.merged && item.key == after; });
		if (record == original.end()) return false;
		after = record->after;
	}
	return false;
}

std::vector<KeptOut>::iterator cancelled(std::vector<KeptOut>& records, const std::vector<KeptOut>& original, std::uint64_t key, std::optional<std::uint64_t> near, std::optional<std::uint64_t> far, bool& moved) {
	moved = false;
	if (!near) return std::find_if(records.begin(), records.end(), [key](const KeptOut& item) { return item.key == key && !item.merged; });
	const auto same = std::find_if(records.begin(), records.end(), [&](const KeptOut& item) { return item.key == key && !item.merged && item.after != 0 && (removed_from_there(item.after, *near, original) || removed_from_there(item.after, *far, original)); });
	if (same != records.end()) return same;
	const auto unknown = std::find_if(records.begin(), records.end(), [key](const KeptOut& item) { return item.key == key && !item.merged && item.after == 0; });
	if (unknown != records.end()) return unknown;
	const auto elsewhere = std::find_if(records.begin(), records.end(), [key](const KeptOut& item) { return item.key == key && !item.merged; });
	moved = elsewhere != records.end();
	return elsewhere;
}

Counts kept_in_counts(const LocalChanges& local) {
	Counts counts;
	for (const KeptIn& item : local.kept_in) ++counts[item.key];
	return counts;
}

void mark_last(std::span<const std::uint64_t> keys, std::uint64_t key, std::size_t how_many, std::vector<bool>& marks) {
	for (std::size_t i = keys.size(); i > 0 && how_many > 0; --i) {
		if (keys[i - 1] != key || marks[i - 1]) continue;
		marks[i - 1] = true;
		--how_many;
	}
}

std::vector<bool> own_rows(std::span<const std::uint64_t> keys, std::vector<KeptIn> records) {
	std::vector<bool> own(keys.size(), false);
	std::uint64_t anchor = 0;
	for (std::size_t i = 0; i < keys.size(); ++i) {
		const auto here = std::find(records.begin(), records.end(), KeptIn{keys[i], anchor});
		if (here == records.end()) {
			anchor = keys[i];
			continue;
		}
		records.erase(here);
		own[i] = true;
	}
	for (const KeptIn& record : records) mark_last(keys, record.key, 1, own);
	return own;
}

std::vector<KeptIn> records_of(std::span<const std::uint64_t> keys, const std::vector<bool>& own) {
	std::vector<KeptIn> records;
	for (std::size_t i = 0; i < keys.size(); ++i) {
		if (!own[i]) continue;
		const std::uint64_t anchor = before_in(keys, i, own);
		records.push_back(KeptIn{keys[i], anchor == kTopAnchor ? 0 : anchor});
	}
	return records;
}

LocalEdit compare_with_shown(std::span<const std::uint64_t> shown, std::span<const std::uint64_t> now) {
	std::unordered_map<std::uint64_t, long long> balance;
	for (const std::uint64_t key : shown) ++balance[key];
	for (const std::uint64_t key : now) --balance[key];
	LocalEdit edit;
	Counts removable;
	Counts addable;
	for (const auto& [key, difference] : balance) {
		if (difference > 0) removable[key] = static_cast<std::size_t>(difference);
		if (difference < 0) addable[key] = static_cast<std::size_t>(-difference);
	}
	for (const auto& [key, how_many] : removable) edit.removed.insert(edit.removed.end(), how_many, key);
	for (const auto& [key, how_many] : addable) edit.added.insert(edit.added.end(), how_many, key);
	std::sort(edit.removed.begin(), edit.removed.end());
	std::sort(edit.added.begin(), edit.added.end());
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

std::vector<std::pair<std::uint64_t, std::optional<std::size_t>>> in_walk_order(const std::vector<std::uint64_t>& keys, const std::vector<std::size_t>& positions, std::span<const std::uint64_t> list) {
	std::vector<std::pair<std::uint64_t, std::optional<std::size_t>>> result;
	Counts left = count(keys);
	for (const std::size_t position : positions) {
		result.emplace_back(list[position], position);
		--left[list[position]];
	}
	for (const std::uint64_t key : keys) {
		if (left[key] == 0) continue;
		--left[key];
		result.emplace_back(key, std::nullopt);
	}
	return result;
}

struct Step {
	std::vector<bool> own_before;
	std::vector<bool> own_after;
	std::vector<KeptOut> out;
	std::size_t cancels = 0;
	bool elsewhere = false;
};

Step take(const LocalChanges& local, const LocalEdit& edit, std::span<const std::uint64_t> shown, std::span<const std::uint64_t> now, bool with_removals) {
	Step step;
	step.out = local.kept_out;
	step.own_before = own_rows(shown, local.kept_in);
	step.own_after.assign(now.size(), false);
	std::vector<KeptIn> left = local.kept_in;
	std::vector<KeptOut> newly_out;
	if (!edit.reordered) {
		for (const std::size_t row : edit.removed_at) {
			std::size_t mine = row;
			while (mine > 0 && !step.own_before[mine] && shown[mine - 1] == shown[row]) --mine;
			if (!step.own_before[mine]) continue;
			step.own_before[mine] = false;
			step.own_before[row] = true;
		}
	}
	for (const auto& [key, position] : in_walk_order(edit.removed, edit.removed_at, shown)) {
		const auto mine = std::find_if(left.begin(), left.end(), [key = key](const KeptIn& item) { return item.key == key; });
		const bool own = edit.reordered ? mine != left.end() : static_cast<bool>(step.own_before[*position]);
		if (own && edit.reordered) left.erase(mine);
		if (!own) newly_out.push_back(KeptOut{key, position ? before_in(shown, *position, step.own_before) : 0, false});
	}
	if (with_removals) step.out.insert(step.out.end(), newly_out.begin(), newly_out.end());
	if (edit.reordered) {
		for (const KeptIn& record : left) mark_last(now, record.key, 1, step.own_after);
	} else {
		std::vector<bool> rows;
		for (std::size_t i = 0; i < shown.size(); ++i) {
			if (std::find(edit.removed_at.begin(), edit.removed_at.end(), i) == edit.removed_at.end()) rows.push_back(step.own_before[i]);
		}
		std::size_t next = 0;
		for (std::size_t j = 0; j < now.size(); ++j) {
			if (std::find(edit.added_at.begin(), edit.added_at.end(), j) == edit.added_at.end()) step.own_after[j] = rows[next++];
		}
	}
	const std::vector<bool> near = step.own_after;
	std::vector<bool> far = near;
	for (const std::size_t row : edit.added_at) far[row] = true;
	const std::vector<KeptOut> original = step.out;
	for (const auto& [key, position] : in_walk_order(edit.added, edit.added_at, now)) {
		bool moved = false;
		const auto found = cancelled(step.out, original, key, position ? std::optional<std::uint64_t>(before_in(now, *position, near)) : std::nullopt, position ? std::optional<std::uint64_t>(before_in(now, *position, far)) : std::nullopt, moved);
		if (found != step.out.end()) {
			step.out.erase(found);
			++step.cancels;
			if (moved) step.elsewhere = true;
		} else if (edit.reordered) {
			mark_last(now, key, 1, step.own_after);
		} else {
			step.own_after[*position] = true;
		}
	}
	return step;
}

LocalEdit compare_with_shown(std::span<const std::uint64_t> shown, std::span<const std::uint64_t> now, const LocalChanges& local) {
	LocalEdit edit = compare_with_shown(shown, now);
	const Step step = take(local, edit, shown, now, false);
	edit.cancels = step.cancels;
	edit.returned_elsewhere = step.elsewhere;
	return edit;
}

void absorb(LocalChanges& local, const LocalEdit& edit, std::span<const std::uint64_t> shown, std::span<const std::uint64_t> now) {
	const Step step = take(local, edit, shown, now, true);
	if (edit.moves()) local.own_order = true;
	local.kept_out = step.out;
	local.kept_in = records_of(now, step.own_after);
}

std::vector<Entry> merge_with_leader(std::span<const Entry> current, std::span<const Entry> leader, LocalChanges& local) {
	const std::vector<std::uint64_t> current_keys = entry_keys(current);
	const std::vector<std::uint64_t> leader_keys = entry_keys(leader);
	const Counts in_current = count(current_keys);
	const Counts in_leader = count(leader_keys);
	Counts kept_in = kept_in_counts(local);
	Counts kept_out;
	for (const KeptOut& item : local.kept_out) ++kept_out[item.key];
	std::vector<std::uint64_t> touched;
	for (const auto& item : kept_in) touched.push_back(item.first);
	for (const auto& item : kept_out) touched.push_back(item.first);
	std::sort(touched.begin(), touched.end());
	touched.erase(std::unique(touched.begin(), touched.end()), touched.end());
	Counts added;
	Counts erased;
	Counts stand_ins;
	for (const KeptOut& item : local.kept_out) {
		if (item.merged) ++stand_ins[item.key];
	}
	for (const std::uint64_t key : touched) {
		const long long before = static_cast<long long>(of(in_current, key)) - static_cast<long long>(of(kept_in, key)) + static_cast<long long>(of(kept_out, key));
		const long long change = static_cast<long long>(of(in_leader, key)) - (std::max)(before, 0LL);
		const std::size_t unpaired = of(kept_in, key) > of(stand_ins, key) ? of(kept_in, key) - of(stand_ins, key) : 0;
		if (change > 0 && unpaired > 0) {
			const std::size_t merged = (std::min)(unpaired, static_cast<std::size_t>(change));
			added[key] += merged;
			kept_out[key] += merged;
		}
		if (change < 0 && of(kept_out, key) > 0) {
			const std::size_t gone = (std::min)(of(kept_out, key), static_cast<std::size_t>(-change));
			erased[key] += gone;
			kept_out[key] -= gone;
		}
		if (of(kept_out, key) > of(in_leader, key)) {
			const std::size_t excess = of(kept_out, key) - of(in_leader, key);
			erased[key] += excess;
			kept_out[key] -= excess;
		}
	}
	for (const std::uint64_t key : touched) {
		for (std::size_t i = 0; i < of(added, key); ++i) local.kept_out.push_back(KeptOut{key, 0, true});
	}
	for (const std::uint64_t key : touched) erase_kept_out(local.kept_out, key, of(erased, key));
	std::unordered_map<std::uint64_t, const Entry*> local_entry;
	for (std::size_t i = 0; i < current.size(); ++i) local_entry.emplace(current_keys[i], &current[i]);
	local.kept_in.erase(std::remove_if(local.kept_in.begin(), local.kept_in.end(), [&local_entry](const KeptIn& item) { return local_entry.find(item.key) == local_entry.end(); }), local.kept_in.end());
	kept_in = kept_in_counts(local);

	if (!local.own_order) {
		std::vector<bool> skipped(leader.size(), false);
		for (const KeptOut& record : local.kept_out) {
			std::size_t anchor_at = leader.size();
			if (record.after > kTopAnchor) {
				for (std::size_t i = 0; i < leader.size(); ++i) {
					if (leader_keys[i] == record.after) {
						anchor_at = i;
						break;
					}
				}
			}
			std::size_t pick = leader.size();
			if (anchor_at < leader.size()) {
				for (std::size_t i = anchor_at + 1; i < leader.size(); ++i) {
					if (leader_keys[i] == record.key && !skipped[i]) {
						pick = i;
						break;
					}
				}
			}
			if (pick == leader.size()) {
				for (std::size_t i = 0; i < leader.size(); ++i) {
					if (leader_keys[i] == record.key && !skipped[i]) {
						pick = i;
						break;
					}
				}
			}
			if (pick < leader.size()) skipped[pick] = true;
		}
		std::vector<Entry> base;
		std::vector<std::uint64_t> base_keys;
		for (std::size_t i = 0; i < leader.size(); ++i) {
			if (skipped[i]) continue;
			base.push_back(leader[i]);
			base_keys.push_back(leader_keys[i]);
		}
		std::unordered_map<std::uint64_t, std::size_t> first_at;
		for (std::size_t i = base_keys.size(); i > 0; --i) first_at[base_keys[i - 1]] = i - 1;
		std::map<long long, std::vector<Entry>> after;
		std::map<long long, std::vector<KeptIn>> records_after;
		for (const KeptIn& item : local.kept_in) {
			long long position = static_cast<long long>(base.size()) - 1;
			if (item.after == 0) {
				position = -1;
			} else {
				const auto found = first_at.find(item.after);
				if (found != first_at.end()) position = static_cast<long long>(found->second);
			}
			after[position].push_back(*local_entry.at(item.key));
			records_after[position].push_back(item);
		}
		local.kept_in.clear();
		for (const auto& [position, records] : records_after) local.kept_in.insert(local.kept_in.end(), records.begin(), records.end());
		std::vector<Entry> result;
		if (const auto start = after.find(-1); start != after.end()) result.insert(result.end(), start->second.begin(), start->second.end());
		for (std::size_t i = 0; i < base.size(); ++i) {
			result.push_back(base[i]);
			if (const auto found = after.find(static_cast<long long>(i)); found != after.end()) result.insert(result.end(), found->second.begin(), found->second.end());
		}
		return result;
	}

	Counts target;
	for (const auto& [key, how_many] : in_leader) target[key] = how_many - (std::min)(how_many, of(kept_out, key));
	for (const auto& [key, how_many] : kept_in) target[key] += how_many;
	Counts surplus;
	for (const auto& [key, how_many] : in_current) {
		const std::size_t wanted = of(target, key);
		if (how_many > wanted) surplus[key] = how_many - wanted;
	}
	std::vector<std::size_t> kept;
	{
		std::vector<bool> keep(current.size(), true);
		for (std::size_t i = current.size(); i > 0; --i) {
			auto found = surplus.find(current_keys[i - 1]);
			if (found != surplus.end() && found->second > 0) {
				--found->second;
				keep[i - 1] = false;
			}
		}
		for (std::size_t i = 0; i < current.size(); ++i) {
			if (keep[i]) kept.push_back(i);
		}
	}
	std::unordered_map<std::uint64_t, std::vector<std::size_t>> occurrences;
	for (std::size_t p = 0; p < kept.size(); ++p) occurrences[current_keys[kept[p]]].push_back(p);
	Counts deficit;
	for (const auto& [key, how_many] : target) {
		const auto found = occurrences.find(key);
		const std::size_t have = found == occurrences.end() ? 0 : found->second.size();
		if (how_many > have) deficit[key] = how_many - have;
	}
	Counts used;
	std::map<long long, std::vector<Entry>> after;
	long long last = -1;
	for (std::size_t i = 0; i < leader.size(); ++i) {
		const std::uint64_t key = leader_keys[i];
		const auto found = occurrences.find(key);
		std::size_t& next = used[key];
		if (found != occurrences.end() && next < found->second.size()) {
			last = static_cast<long long>(found->second[next]);
			++next;
			continue;
		}
		auto missing = deficit.find(key);
		if (missing != deficit.end() && missing->second > 0) {
			--missing->second;
			after[last].push_back(leader[i]);
		}
	}
	std::vector<Entry> result;
	if (const auto start = after.find(-1); start != after.end()) result.insert(result.end(), start->second.begin(), start->second.end());
	for (std::size_t p = 0; p < kept.size(); ++p) {
		result.push_back(current[kept[p]]);
		if (const auto found = after.find(static_cast<long long>(p)); found != after.end()) result.insert(result.end(), found->second.begin(), found->second.end());
	}
	return result;
}

}

namespace {

Entry pick(support::Random& random) {
	static const char* const names[] = {"a", "b", "c", "d", "e", "f", "g"};
	return Entry{std::string("file://D:\\Music\\Ref\\") + names[random.below(7)] + ".flac", random.below(8) == 0 ? 1u : 0u};
}

std::vector<Entry> random_list(support::Random& random, std::uint32_t longest) {
	std::vector<Entry> list;
	const std::uint32_t size = random.below(longest + 1);
	for (std::uint32_t i = 0; i < size; ++i) list.push_back(pick(random));
	return list;
}

std::vector<Entry> random_edit(support::Random& random, std::vector<Entry> list) {
	const std::uint32_t edits = 1 + random.below(3);
	for (std::uint32_t e = 0; e < edits; ++e) {
		const std::uint32_t kind = random.below(6);
		const std::uint32_t size = static_cast<std::uint32_t>(list.size());
		if (kind == 0 && size > 1) {
			const std::uint32_t from = random.below(size);
			const Entry moved = list[from];
			list.erase(list.begin() + from);
			list.insert(list.begin() + random.below(size), moved);
		} else if (kind == 1 && size > 0) {
			list.erase(list.begin() + random.below(size));
		} else if (kind == 2) {
			list.insert(list.begin() + random.below(size + 1), pick(random));
		} else if (kind == 3 && size > 0) {
			list.insert(list.begin() + random.below(size + 1), list[random.below(size)]);
		} else if (kind == 4 && size > 1) {
			std::reverse(list.begin(), list.end());
		} else if (kind == 5) {
			list = random_list(random, 10);
		}
	}
	return list;
}

bool same_edit(const LocalEdit& a, const LocalEdit& b) {
	return a.moves() == b.moves() && a.removed == b.removed && a.added == b.added && a.removed_at == b.removed_at && a.added_at == b.added_at && a.cancels == b.cancels;
}

}

TEST(the_faster_local_change_code_gives_the_same_results_as_the_plain_one) {
	support::Random random(4242);
	int compared = 0;
	int own_order = 0;
	int with_records = 0;
	int anchored = 0;
	int merged_records = 0;
	for (int round = 0; round < 20000; ++round) {
		std::vector<Entry> leader = random_list(random, 10);
		std::vector<Entry> current = leader;
		LocalChanges local;
		LocalChanges local_reference;
		const std::uint32_t edits = random.below(4);
		for (std::uint32_t e = 0; e < edits; ++e) {
			const std::vector<Entry> now = random_edit(random, current);
			const std::vector<std::uint64_t> shown_keys = entry_keys(current);
			const std::vector<std::uint64_t> now_keys = entry_keys(now);
			const LocalEdit edit = compare_with_shown(shown_keys, now_keys, local);
			const LocalEdit edit_reference = reference::compare_with_shown(shown_keys, now_keys, local_reference);
			CHECK(same_edit(edit, edit_reference));
			if (!same_edit(edit, edit_reference)) return;
			absorb(local, edit, shown_keys, now_keys);
			reference::absorb(local_reference, edit_reference, shown_keys, now_keys);
			CHECK(local == local_reference);
			if (!(local == local_reference)) return;
			current = now;
		}
		const std::vector<Entry> next = random.below(3) == 0 ? random_list(random, 10) : random_edit(random, leader);
		if (local.own_order) ++own_order;
		if (!local.kept_in.empty() || !local.kept_out.empty()) ++with_records;
		LocalChanges merged = local;
		LocalChanges merged_reference = local_reference;
		std::vector<std::uint64_t> result_keys;
		const std::vector<Entry> result = merge_with_leader(current, entry_keys(current), next, entry_keys(next), merged, &result_keys);
		const std::vector<Entry> result_reference = reference::merge_with_leader(current, next, merged_reference);
		CHECK(result == result_reference);
		CHECK(merged == merged_reference);
		CHECK(result_keys == entry_keys(result));
		if (!(result == result_reference) || !(merged == merged_reference)) return;
		if (std::any_of(local.kept_out.begin(), local.kept_out.end(), [](const KeptOut& item) { return item.after > kTopAnchor; })) ++anchored;
		if (std::any_of(merged.kept_out.begin(), merged.kept_out.end(), [](const KeptOut& item) { return item.merged; })) ++merged_records;
		LocalChanges plain = local;
		CHECK(support::merged(current, next, plain) == result);
		++compared;
	}
	CHECK_EQ(compared, 20000);
	CHECK(own_order > 1000);
	CHECK(with_records > 1000);
	CHECK(anchored > 500);
	CHECK(merged_records > 100);
}
