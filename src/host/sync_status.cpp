#include "host/pch.h"

#include "host/follower_role.h"
#include "host/main_role.h"
#include "host/runtime.h"
#include "host/sync_status.h"

namespace unison::sync_status {

namespace {

constexpr const char* kDecisions = "waiting under Decisions (Preferences > Tools > Unison)";

constexpr std::uint64_t kTellAfterMs = 200;

std::vector<const Listener*>& listeners() {
	static std::vector<const Listener*> instance;
	return instance;
}

bool g_telling_soon = false;

void tell_all() {
	g_telling_soon = false;
	const std::vector<const Listener*> told = listeners();
	for (const Listener* listener : told) {
		if (std::find(listeners().begin(), listeners().end(), listener) != listeners().end()) listener->tell();
	}
}

Status make(const char* word, std::string sentence, bool ordinary = false) {
	return Status{word, std::move(sentence), ordinary};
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
	case MirrorStatus::synced: return make("synced", mirror + "the same as the leader's playlist", true);
	case MirrorStatus::edited: return make("edited", mirror + (changes.empty() ? std::string("in another order than the leader's playlist") : changes));
	case MirrorStatus::updating: return make("updating", mirror + "the leader's changes are on their way" + (changes.empty() ? std::string() : "; " + changes));
	case MirrorStatus::update_failed: return make("held", mirror + "the last update could not be put in here (the console has the reason); it is tried again when the playlist changes on the leader, or with Sync now");
	case MirrorStatus::offline: {
		const std::string why = look.problem.empty() ? std::string("not connected to the leader") : "not connected to the leader: " + look.problem;
		const std::string next = look.reverting ? std::string("; it goes back to the leader's playlist once the leader is reached") : changes.empty() ? std::string() : "; " + changes;
		return make("offline", mirror + why + next);
	}
	case MirrorStatus::locked: return make("held", mirror + "locked by another component, so it is left as it is until it is unlocked");
	case MirrorStatus::left_alone: return make("held", mirror + "something kept changing it after it was put back, so it is left alone until Sync now or a restart");
	case MirrorStatus::leader_holds: return make("held", mirror + "the leader cannot send this playlist (its name is too long, it has too many tracks, or it could not be read), so it is kept as it is");
	case MirrorStatus::never_sync: return make("held", mirror + "its name is on the never-sync list, so it is left as it is");
	case MirrorStatus::clash: return make("decision", "The leader has a playlist with this name and other tracks: " + std::string(kDecisions));
	case MirrorStatus::deleted_on_leader: return make("decision", mirror + "deleted on the leader, " + kDecisions);
	}
	return {};
}

Status leader_status(ShareStatus status) {
	switch (status) {
	case ShareStatus::shared: {
		const std::string problem = main_role::serving_problem();
		return make("shared", problem.empty() ? std::string("Followers mirror this playlist") : "Followers mirror this playlist, but cannot reach this PC right now: " + problem, problem.empty());
	}
	case ShareStatus::autoplaylist: return make("not shared", "Not shared: autoplaylists are not sent to followers");
	case ShareStatus::never_sync: return make("not shared", "Not shared: its name is on the never-sync list");
	case ShareStatus::name_too_long: return make("not shared", "Not shared: its name is too long to send; followers keep their copy as it is");
	case ShareStatus::cannot_send: return make("not shared", "Not shared: it has too many tracks, or a track location that is too long; followers keep their copy as it is");
	}
	return {};
}

}

Status describe(std::size_t playlist) {
	if (playlist >= playlist_manager::get()->get_playlist_count()) return {};
	if (const auto look = follower_role::look(playlist)) return follower_status(*look);
	if (const auto share = main_role::share_status(playlist)) return leader_status(*share);
	return {};
}

void changed() {
	if (g_telling_soon || listeners().empty() || !runtime::running()) return;
	g_telling_soon = true;
	runtime::set_timer(runtime::Timer::status, kTellAfterMs, &tell_all);
}

Listener::Listener(std::function<void()> on_change) : m_on_change(std::move(on_change)) {
	listeners().push_back(this);
}

Listener::~Listener() {
	std::erase(listeners(), this);
}

}
