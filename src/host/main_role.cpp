#include "host/pch.h"

#include "core/main_engine.h"
#include "host/log.h"
#include "host/main_role.h"
#include "host/platform_win.h"
#include "host/playlists.h"
#include "host/runtime.h"
#include "host/settings.h"
#include "host/sync_status.h"
#include "net/server.h"

namespace unison::main_role {

namespace {

constexpr std::uint64_t kQuietAfterEditMs = 2000;
constexpr std::uint64_t kLongestWaitAfterEditMs = 10000;
constexpr std::uint64_t kRetryMs = 30000;
constexpr double kSlowStepMs = 15;
constexpr double kSliceMs = 8;
constexpr std::uint64_t kBreathMs = 1;

std::uint64_t now_ms() {
	return GetTickCount64();
}

class Watcher;

class Role {
public:
	Role();
	~Role();
	Role(const Role&) = delete;
	Role& operator=(const Role&) = delete;

	void playlist_content_changed(std::size_t index);
	void playlists_changed();
	std::string status() const;
	ShareStatus share_status(std::size_t index);
	std::string serving_problem() const;

private:
	void pump();
	void on_step();
	void run_steps();
	void schedule_scan();
	void open();
	void write_log();
	void on_listening(bool listening, const std::string& error);
	void on_wanted(std::uint32_t peer, const Id& playlist);
	void on_left(const net::PeerLeft& left);

	playlists::MainSide m_side;
	MainEngine m_engine;
	Identity m_identity;
	std::uint16_t m_port = kDefaultPort;
	net::Alive m_alive = net::make_alive();
	std::unique_ptr<net::Server> m_server;
	std::unique_ptr<Watcher> m_watcher;
	std::map<std::uint32_t, std::string> m_followers;
	std::string m_error;
	bool m_listening = false;
	bool m_opening = false;
	bool m_step_posted = false;
	bool m_in_step = false;
	bool m_scan_waiting = false;
	std::uint64_t m_first_edit = 0;
};

std::unique_ptr<Role> g_role;

class Watcher : public playlist_callback_impl_base {
public:
	Watcher()
		: playlist_callback_impl_base(flag_on_items_added | flag_on_items_reordered | flag_on_items_removed | flag_on_items_replaced | flag_on_playlist_created | flag_on_playlists_reorder | flag_on_playlists_removed | flag_on_playlist_renamed | flag_on_playlist_locked) {}

	void on_items_added(t_size playlist, t_size, metadb_handle_list_cref, const bit_array&) noexcept override { content(playlist); }
	void on_items_reordered(t_size playlist, const t_size*, t_size) noexcept override { content(playlist); }
	void on_items_removed(t_size playlist, const bit_array&, t_size, t_size) noexcept override { content(playlist); }
	void on_items_replaced(t_size playlist, const bit_array&, const pfc::list_base_const_t<t_on_items_replaced_entry>&) noexcept override { content(playlist); }
	void on_playlist_created(t_size, const char*, t_size) noexcept override { structure(); }
	void on_playlists_reorder(const t_size*, t_size) noexcept override { structure(); }
	void on_playlists_removed(const bit_array&, t_size, t_size) noexcept override { structure(); }
	void on_playlist_renamed(t_size, const char*, t_size) noexcept override { structure(); }
	void on_playlist_locked(t_size, bool) noexcept override { structure(); }

private:
	static void content(t_size playlist) noexcept {
		try {
			if (g_role) g_role->playlist_content_changed(playlist);
		} catch (...) {
		}
	}
	static void structure() noexcept {
		try {
			if (g_role) g_role->playlists_changed();
		} catch (...) {
		}
	}
};

Role::Role() : m_engine(windows_platform(), m_side) {
	const settings::Sync sync = settings::sync();
	m_identity = Identity{settings::instance_id(), sync.name, sync.key};
	m_port = sync.port;
	m_engine.configure(settings::ignore_names());
	net::ServerConfig config;
	config.tcp_port = m_port;
	config.udp_port = settings::discovery_port();
	config.identity = m_identity;
	net::ServerEvents events;
	events.listening = [this](bool listening, std::string error, std::uint16_t, std::uint16_t) { on_listening(listening, error); };
	events.follower_joined = [this](std::uint32_t peer, std::string name, std::string address) {
		m_followers[peer] = name;
		log::line("follower \"" + name + "\" connected from " + address);
	};
	events.playlist_wanted = [this](std::uint32_t peer, Id playlist) { on_wanted(peer, playlist); };
	events.peer_left = [this](net::PeerLeft left) { on_left(left); };
	m_server = std::make_unique<net::Server>(runtime::reactor(), windows_platform(), std::move(config), std::move(events));
	m_watcher = std::make_unique<Watcher>();
	pump();
}

Role::~Role() {
	m_alive->store(false);
	runtime::cancel_timer(runtime::Timer::main_scan);
	runtime::cancel_timer(runtime::Timer::main_retry);
	runtime::cancel_timer(runtime::Timer::main_step);
	runtime::cancel_timer(runtime::Timer::main_rescan);
	m_watcher.reset();
	m_server.reset();
}

void Role::pump() {
	if (m_step_posted) return;
	m_step_posted = true;
	runtime::later(m_alive, [this] { on_step(); });
}

void Role::write_log() {
	for (const std::string& line : m_engine.take_log()) log::line(line);
}

void Role::on_step() {
	if (m_in_step) {
		m_step_posted = true;
		runtime::set_timer(runtime::Timer::main_step, kBreathMs, [this] { on_step(); });
		return;
	}
	m_step_posted = false;
	const runtime::Busy busy(m_in_step);
	try {
		run_steps();
	} catch (...) {
		m_step_posted = true;
		runtime::set_timer(runtime::Timer::main_step, kRetryMs, [this] { on_step(); });
		throw;
	}
}

void Role::run_steps() {
	const double slice_started = runtime::precise_ms();
	bool scanned = false;
	while (m_engine.has_work()) {
		const double started = runtime::precise_ms();
		m_engine.step();
		scanned = true;
		const double finished = runtime::precise_ms();
		if (finished - started >= kSlowStepMs && log::detail_enabled()) log::line("a step took " + std::to_string(static_cast<int>(finished - started)) + " ms: reading the playlists");
		write_log();
		if (m_engine.take_retry_wanted()) {
			runtime::set_timer(runtime::Timer::main_rescan, kRetryMs, [this] {
				m_engine.rescan();
				pump();
			});
		}
		if (m_engine.has_work() && finished - slice_started >= kSliceMs) {
			m_step_posted = true;
			runtime::set_timer(runtime::Timer::main_step, kBreathMs, [this] { on_step(); });
			return;
		}
	}
	if (m_engine.take_manifest_changed()) {
		const auto manifest = m_engine.manifest();
		log::detail("playlist list " + std::to_string(manifest->generation) + " holds " + std::to_string(manifest->entries.size()) + " playlists");
		m_server->offer_manifest(manifest);
		sync_status::changed();
	} else if (scanned) {
		sync_status::changed();
	}
	if (m_engine.manifest() && !m_listening && !m_opening && m_error.empty()) open();
}

void Role::schedule_scan() {
	const std::uint64_t now = now_ms();
	if (!m_scan_waiting) {
		m_scan_waiting = true;
		m_first_edit = now;
	}
	const std::uint64_t latest = m_first_edit + kLongestWaitAfterEditMs;
	const std::uint64_t wait = latest > now ? (std::min)(kQuietAfterEditMs, latest - now) : 1;
	runtime::set_timer(runtime::Timer::main_scan, wait, [this] {
		m_scan_waiting = false;
		pump();
	});
}

void Role::playlist_content_changed(std::size_t index) {
	const auto id = playlists::read_main_id(index);
	if (id) m_engine.content_changed(*id);
	else m_engine.rescan();
	schedule_scan();
}

void Role::playlists_changed() {
	m_engine.rescan();
	schedule_scan();
}

void Role::open() {
	m_opening = true;
	m_server->open();
}

void Role::on_listening(bool listening, const std::string& error) {
	m_opening = false;
	m_listening = listening;
	if (listening) {
		m_error.clear();
		log::line("this PC is the leader \"" + m_identity.name + "\", listening on port " + std::to_string(m_port));
		return;
	}
	m_followers.clear();
	if (m_error != error) log::line("cannot serve followers: " + error + "; trying again every 30 seconds");
	m_error = error;
	runtime::set_timer(runtime::Timer::main_retry, kRetryMs, [this] {
		if (!m_listening && !m_opening) open();
	});
}

void Role::on_wanted(std::uint32_t peer, const Id& playlist) {
	std::optional<std::vector<Entry>> entries;
	const double started = runtime::precise_ms();
	try {
		entries = m_engine.read(playlist);
	} catch (const std::exception& error) {
		log::line(std::string("a playlist could not be read for a follower: ") + error.what());
	}
	const double took = runtime::precise_ms() - started;
	if (took >= kSlowStepMs && log::detail_enabled()) log::line("a step took " + std::to_string(static_cast<int>(took)) + " ms: reading a playlist of " + std::to_string(entries ? entries->size() : 0) + " tracks for a follower");
	if (entries) m_server->provide(peer, playlist, std::move(*entries));
	else m_server->missing(peer, playlist);
}

void Role::on_left(const net::PeerLeft& left) {
	if (left.was_follower) {
		m_followers.erase(left.peer);
		log::line("follower \"" + left.name + "\" left" + (left.why.empty() ? std::string() : ": " + left.why));
		return;
	}
	if (left.reason == CloseReason::refused_key) log::line("refused " + left.address + ": it does not have the network key");
	else if (left.reason == CloseReason::refused_version) log::line("refused " + left.address + ": " + left.why);
	else if (left.reason == CloseReason::refused_full) log::line("refused " + left.address + ": " + std::to_string(kMaxFollowers) + " followers are connected already");
	else log::detail("dropped " + left.address + (left.why.empty() ? std::string() : ": " + left.why));
}

ShareStatus Role::share_status(std::size_t index) {
	return m_engine.status_of(m_side.describe(index));
}

std::string Role::serving_problem() const {
	if (!m_error.empty()) return m_error;
	if (!m_listening) return "it is still reading the playlists";
	return std::string();
}

std::string Role::status() const {
	if (!m_error.empty()) return "Not serving followers: " + m_error + ". Trying again every 30 seconds.";
	if (!m_listening) return "Starting: reading the playlists.";
	std::string names;
	std::size_t count = 0;
	for (const auto& follower : m_followers) {
		if (count++ < 4) names += (names.empty() ? "" : ", ") + follower.second;
	}
	std::string text = "Listening on port " + std::to_string(m_port) + ". Followers connected: " + std::to_string(count);
	if (count > 0) text += " (" + names + (count > 4 ? ", ..." : "") + ")";
	const auto manifest = m_engine.manifest();
	if (manifest) text += ". Playlists shared: " + std::to_string(manifest->entries.size());
	return text + ".";
}

}

void start() {
	if (g_role || !runtime::running()) return;
	g_role = std::make_unique<Role>();
	sync_status::changed();
}

void stop() {
	g_role.reset();
	sync_status::changed();
}

bool running() {
	return g_role != nullptr;
}

std::string status_text() {
	return g_role ? g_role->status() : std::string();
}

std::optional<ShareStatus> share_status(std::size_t index) {
	if (!g_role) return std::nullopt;
	return g_role->share_status(index);
}

std::string serving_problem() {
	return g_role ? g_role->serving_problem() : std::string();
}

}
