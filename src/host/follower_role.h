#pragma once

#include "core/follower_engine.h"

#include <optional>
#include <string>
#include <vector>

namespace unison::follower_role {

struct Look {
	MirrorStatus status = MirrorStatus::own;
	ChangeCounts changes;
	bool reverting = false;
	std::string leader;
	std::string problem;
};

void start();
void stop();
bool running();
std::string status_text();
std::optional<Look> look(std::size_t index);

void sync_now();
std::size_t own_orders();
std::size_t use_leader_order();
std::size_t make_exact_copies();
bool can_revert(std::size_t index);
std::size_t revert_to_leader(const std::vector<std::size_t>& indices);
bool is_mirror(std::size_t index);
std::size_t detach(const std::vector<std::size_t>& indices);

std::size_t decisions_waiting();
std::vector<Clash> clashes();
std::vector<PendingDeletion> pending_deletions();
std::vector<NotWanted> not_wanted();
void compare_waiting(bool wanted);
std::optional<std::size_t> row_of_waiting(const Id& id);
void resolve_clashes(const std::vector<Id>& ids, ClashChoice choice);
void resolve_deletions(bool delete_them, const std::vector<Id>& shown);
void mirror_again(const std::vector<Id>& ids);

}
