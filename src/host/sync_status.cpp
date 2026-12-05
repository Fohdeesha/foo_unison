#include "host/pch.h"

#include "host/follower_role.h"
#include "host/main_role.h"
#include "host/settings.h"
#include "host/sync_status.h"

namespace unison::sync_status {

namespace {

constexpr const char* kDecisions = "waiting under Decisions (Preferences > Tools > Unison)";

unsigned g_revision = 1;

Status make(const char* word, const char* symbol, std::string sentence) {
	return Status{word, symbol, std::move(sentence)};
}

std::string changes_text(const ChangeCounts& changes) {
	std::string text;
	const auto add = [&text](const std::string& part) { text += (text.empty() ? "" : ", ") + part; };
	if (changes.removed > 0) add(std::to_string(changes.removed) + " removed here");
	if (changes.added > 0) add(std::to_string(changes.added) + " added here");
	if (changes.own_order) add("own order");
	return text;
}

Status follower_status(const follower_role::Look& look) {
	const std::string mirror = "Mirror of " + (look.leader.empty() ? std::string("the leader") : look.leader) + ": ";
	const std::string changes = changes_text(look.changes);
	switch (look.status) {
	case MirrorStatus::own: return {};
	case MirrorStatus::synced: return make("synced", "\xE2\x87\x84", mirror + "the same as the leader's playlist");
	case MirrorStatus::edited: return make("edited", "\xE2\x9C\x8E", mirror + changes);
	case MirrorStatus::offline: return make("offline", "\xE2\x8F\xB8", mirror + "the leader cannot be reached" + (changes.empty() ? std::string() : "; " + changes));
	case MirrorStatus::locked: return make("held", "\xE2\x9A\xA0", mirror + "locked by another component, so it is left as it is until it is unlocked");
	case MirrorStatus::left_alone: return make("held", "\xE2\x9A\xA0", mirror + "something kept changing it after it was put back, so it is left alone until Sync now or a restart");
	case MirrorStatus::leader_holds: return make("held", "\xE2\x9A\xA0", mirror + "the leader cannot send this playlist (its name is too long, or it has too many tracks), so it is kept as it is");
	case MirrorStatus::never_sync: return make("held", "\xE2\x9A\xA0", mirror + "its name is on the never-sync list, so it is left as it is");
	case MirrorStatus::clash: return make("decision", "?", "The leader has a playlist with this name and other tracks: " + std::string(kDecisions));
	case MirrorStatus::deleted_on_leader: return make("decision", "?", mirror + "deleted on the leader, " + kDecisions);
	}
	return {};
}

Status leader_status(ShareStatus status) {
	switch (status) {
	case ShareStatus::shared: return make("shared", "\xE2\x86\x91", "Followers mirror this playlist");
	case ShareStatus::autoplaylist: return make("not shared", "\xE2\x80\x93", "Not shared: autoplaylists are not sent to followers");
	case ShareStatus::from_follower: return make("not shared", "\xE2\x80\x93", "Not shared: it came from a follower");
	case ShareStatus::never_sync: return make("not shared", "\xE2\x80\x93", "Not shared: its name is on the never-sync list");
	case ShareStatus::name_too_long: return make("not shared", "\xE2\x80\x93", "Not shared: its name is too long to send; followers keep their copy as it is");
	case ShareStatus::cannot_send: return make("not shared", "\xE2\x80\x93", "Not shared: it has too many tracks, or a track location that is too long; followers keep their copy as it is");
	}
	return {};
}

}

Status describe(std::size_t playlist) {
	if (const auto look = follower_role::look(playlist)) return follower_status(*look);
	if (const auto share = main_role::share_status(playlist)) return leader_status(*share);
	return {};
}

bool symbols() {
	return settings::status_symbols();
}

unsigned revision() {
	return g_revision;
}

void changed() {
	++g_revision;
}

}
