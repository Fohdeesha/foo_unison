#pragma once

#include "core/follower_engine.h"

#include <optional>
#include <string>
#include <vector>

namespace unison::follower_role {

struct Look {
	MirrorStatus status = MirrorStatus::own;
	ChangeCounts changes;
	std::string leader;
};

void start();
void stop();
bool running();
std::string status_text();

void sync_now();
std::size_t use_leader_order();
std::size_t make_exact_copies();
bool can_revert(std::size_t index);
std::size_t revert_to_leader(const std::vector<std::size_t>& indices);
std::vector<Clash> clashes();
std::vector<PendingDeletion> pending_deletions();
std::vector<NotWanted> not_wanted();
void resolve_clash(const Id& id, ClashChoice choice);
void resolve_deletions(bool delete_them, const std::vector<Id>& shown);
void mirror_again(const Id& id);
unsigned decisions_revision();
std::optional<Look> look(std::size_t index);

}
