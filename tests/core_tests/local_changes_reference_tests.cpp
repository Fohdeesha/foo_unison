#include "test.h"

#include "core/local_changes.h"
#include "support.h"

#include <algorithm>
#include <map>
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

void erase_last(std::vector<std::uint64_t>& list, std::uint64_t key, std::size_t how_many) {
	for (std::size_t i = list.size(); i > 0 && how_many > 0; --i) {
		if (list[i - 1] != key) continue;
		list.erase(list.begin() + static_cast<std::ptrdiff_t>(i - 1));
		--how_many;
	}
}

void erase_last(std::vector<KeptIn>& list, std::uint64_t key, std::size_t how_many) {
	for (std::size_t i = list.size(); i > 0 && how_many > 0; --i) {
		if (list[i - 1].key != key) continue;
		list.erase(list.begin() + static_cast<std::ptrdiff_t>(i - 1));
		--how_many;
	}
}

Counts kept_in_counts(const LocalChanges& local) {
	Counts counts;
	for (const KeptIn& item : local.kept_in) ++counts[item.key];
	return counts;
}

std::vector<KeptIn> place_kept_in(std::span<const std::uint64_t> now, const Counts& local_counts) {
	const Counts total = count(now);
	Counts seen;
	std::vector<KeptIn> placed;
	std::uint64_t anchor = 0;
	for (const std::uint64_t key : now) {
		const std::size_t index = seen[key]++;
		const std::size_t all = of(total, key);
		const std::size_t locals = (std::min)(of(local_counts, key), all);
		if (locals > 0 && index >= all - locals) placed.push_back(KeptIn{key, anchor});
		else anchor = key;
	}
	return placed;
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
				++i;
				continue;
			}
		}
		if (j < now.size()) {
			const auto found = addable.find(now[j]);
			if (found != addable.end() && found->second > 0) {
				--found->second;
				++j;
				continue;
			}
		}
		edit.reordered = true;
		break;
	}
	return edit;
}

void absorb(LocalChanges& local, const LocalEdit& edit, std::span<const std::uint64_t> now) {
	if (edit.reordered) local.own_order = true;
	for (const std::uint64_t key : edit.removed) {
		const auto own = std::find_if(local.kept_in.begin(), local.kept_in.end(), [key](const KeptIn& item) { return item.key == key; });
		if (own != local.kept_in.end()) local.kept_in.erase(own);
		else local.kept_out.push_back(key);
	}
	Counts local_counts = kept_in_counts(local);
	for (const std::uint64_t key : edit.added) {
		const auto removed = std::find(local.kept_out.begin(), local.kept_out.end(), key);
		if (removed != local.kept_out.end()) local.kept_out.erase(removed);
		else ++local_counts[key];
	}
	local.kept_in = place_kept_in(now, local_counts);
	std::sort(local.kept_out.begin(), local.kept_out.end());
}

std::vector<Entry> merge_with_leader(std::span<const Entry> current, std::span<const Entry> leader, LocalChanges& local) {
	const std::vector<std::uint64_t> current_keys = entry_keys(current);
	const std::vector<std::uint64_t> leader_keys = entry_keys(leader);
	const Counts in_current = count(current_keys);
	const Counts in_leader = count(leader_keys);
	Counts kept_in = kept_in_counts(local);
	Counts kept_out = count(local.kept_out);
	std::vector<std::uint64_t> touched;
	for (const auto& item : kept_in) touched.push_back(item.first);
	for (const auto& item : kept_out) touched.push_back(item.first);
	std::sort(touched.begin(), touched.end());
	touched.erase(std::unique(touched.begin(), touched.end()), touched.end());
	for (const std::uint64_t key : touched) {
		const long long before = static_cast<long long>(of(in_current, key)) - static_cast<long long>(of(kept_in, key)) + static_cast<long long>(of(kept_out, key));
		const long long change = static_cast<long long>(of(in_leader, key)) - (std::max)(before, 0LL);
		if (change > 0 && of(kept_in, key) > 0) {
			const std::size_t merged = (std::min)(of(kept_in, key), static_cast<std::size_t>(change));
			erase_last(local.kept_in, key, merged);
			kept_in[key] -= merged;
		}
		if (change < 0 && of(kept_out, key) > 0) {
			const std::size_t gone = (std::min)(of(kept_out, key), static_cast<std::size_t>(-change));
			erase_last(local.kept_out, key, gone);
			kept_out[key] -= gone;
		}
		if (of(kept_out, key) > of(in_leader, key)) {
			const std::size_t excess = of(kept_out, key) - of(in_leader, key);
			erase_last(local.kept_out, key, excess);
			kept_out[key] -= excess;
		}
	}
	std::unordered_map<std::uint64_t, const Entry*> local_entry;
	for (std::size_t i = 0; i < current.size(); ++i) local_entry.emplace(current_keys[i], &current[i]);
	local.kept_in.erase(std::remove_if(local.kept_in.begin(), local.kept_in.end(), [&local_entry](const KeptIn& item) { return local_entry.find(item.key) == local_entry.end(); }), local.kept_in.end());
	kept_in = kept_in_counts(local);

	if (!local.own_order) {
		Counts skip = kept_out;
		std::vector<Entry> base;
		std::vector<std::uint64_t> base_keys;
		for (std::size_t i = 0; i < leader.size(); ++i) {
			auto found = skip.find(leader_keys[i]);
			if (found != skip.end() && found->second > 0) {
				--found->second;
				continue;
			}
			base.push_back(leader[i]);
			base_keys.push_back(leader_keys[i]);
		}
		std::unordered_map<std::uint64_t, std::size_t> first_at;
		for (std::size_t i = base_keys.size(); i > 0; --i) first_at[base_keys[i - 1]] = i - 1;
		std::map<long long, std::vector<Entry>> after;
		for (const KeptIn& item : local.kept_in) {
			long long position = static_cast<long long>(base.size()) - 1;
			if (item.after == 0) {
				position = -1;
			} else {
				const auto found = first_at.find(item.after);
				if (found != first_at.end()) position = static_cast<long long>(found->second);
			}
			after[position].push_back(*local_entry.at(item.key));
		}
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
	return a.reordered == b.reordered && a.removed == b.removed && a.added == b.added;
}

}

TEST(the_faster_local_change_code_gives_the_same_results_as_the_plain_one) {
	support::Random random(4242);
	int compared = 0;
	int own_order = 0;
	int with_records = 0;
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
			const LocalEdit edit = compare_with_shown(shown_keys, now_keys);
			const LocalEdit edit_reference = reference::compare_with_shown(shown_keys, now_keys);
			CHECK(same_edit(edit, edit_reference));
			if (!same_edit(edit, edit_reference)) return;
			absorb(local, edit, now_keys);
			reference::absorb(local_reference, edit_reference, now_keys);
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
		LocalChanges plain = local;
		CHECK(merge_with_leader(current, next, plain) == result);
		++compared;
	}
	CHECK_EQ(compared, 20000);
	CHECK(own_order > 1000);
	CHECK(with_records > 1000);
}
