#pragma once

#include "core/follower_engine.h"

#include <string>
#include <vector>

namespace unison::follower_role {

void start();
void stop();
bool running();
std::string status_text();

void sync_now();
std::vector<Clash> clashes();
std::vector<PendingDeletion> pending_deletions();
std::vector<NotWanted> not_wanted();
void resolve_clash(const Id& id, ClashChoice choice);
void resolve_deletions(bool delete_them, const std::vector<Id>& shown);
void mirror_again(const Id& id);
unsigned decisions_revision();

}
