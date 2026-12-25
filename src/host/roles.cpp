#include "host/pch.h"

#include "host/decisions.h"
#include "host/follower_role.h"
#include "host/log.h"
#include "host/main_role.h"
#include "host/roles.h"
#include "host/runtime.h"
#include "host/settings.h"
#include "host/sync_status.h"

namespace unison::roles {

namespace {

struct Chosen {
	settings::Sync sync;
	std::uint16_t discovery_port = 0;
	Id followed;
	std::string address;
	bool deleted_mirrors_return = false;
	bool read_tags = true;
	bool keep_order = true;
	bool keep_removed = true;
	bool keep_added = true;

	friend bool operator==(const Chosen&, const Chosen&) = default;
};

bool g_started = false;
Chosen g_running;
std::string g_failure;

Chosen chosen() {
	Chosen value;
	value.sync = settings::sync();
	if (value.sync.role == settings::Role::main) value.discovery_port = settings::discovery_port();
	if (value.sync.role != settings::Role::follower) return value;
	value.sync.port = 0;
	const settings::Follow follow = settings::follow();
	value.followed = follow.main_id;
	value.address = follow.address;
	value.deleted_mirrors_return = follow.deleted_mirrors_return;
	value.read_tags = follow.read_tags;
	value.keep_order = follow.keep_order;
	value.keep_removed = follow.keep_removed;
	value.keep_added = follow.keep_added;
	return value;
}

void stop_roles() {
	main_role::stop();
	follower_role::stop();
}

void run() {
	g_failure.clear();
	const settings::Role role = settings::sync().role;
	if (role != settings::Role::follower) settings::set_backed_up_for(std::string());
	try {
		if (role == settings::Role::main) main_role::start();
		else if (role == settings::Role::follower) follower_role::start();
	} catch (const std::exception& error) {
		g_failure = error.what();
		log::line(std::string("the role could not be started: ") + error.what());
		stop_roles();
	}
	g_running = chosen();
	if (!follower_role::running()) decisions::close();
	sync_status::changed();
}

}

void start() {
	if (g_started || core_api::is_quiet_mode_enabled() || !runtime::running()) return;
	g_started = true;
	run();
}

void stop() {
	if (!g_started) return;
	g_started = false;
	stop_roles();
	decisions::close();
}

void settings_changed() {
	if (!g_started) return;
	if (chosen() == g_running && g_failure.empty()) return;
	stop_roles();
	run();
}

void followed_main_learned() {
	if (g_started) g_running = chosen();
}

std::string status_text() {
	if (!g_started) return core_api::is_quiet_mode_enabled() ? "Not used while foobar2000 runs in quiet mode." : "Not running: the background thread could not be started. The console has the reason.";
	if (!g_failure.empty()) return "Could not start: " + g_failure;
	if (g_running.sync.role == settings::Role::main) return main_role::status_text();
	if (g_running.sync.role == settings::Role::follower) return follower_role::status_text();
	return "Off. This foobar2000 neither shares its playlists nor mirrors another PC's.";
}

}
