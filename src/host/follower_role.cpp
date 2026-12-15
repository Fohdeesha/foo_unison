#include "host/pch.h"

#include "core/follower_engine.h"
#include "host/decisions.h"
#include "host/follower_role.h"
#include "host/log.h"
#include "host/platform_win.h"
#include "host/playlists.h"
#include "host/roles.h"
#include "host/runtime.h"
#include "host/settings.h"
#include "host/sync_status.h"
#include "host/tag_loader.h"
#include "net/client.h"
#include "net/finder.h"
#include "net/resolver.h"

namespace unison::follower_role {

namespace {

constexpr std::uint64_t kEditQuietMs = 1500;
constexpr std::uint64_t kRetryMs = 30000;
constexpr double kSlowStepMs = 15;
constexpr double kSliceMs = 8;
constexpr std::uint64_t kBreathMs = 1;
constexpr std::uint64_t kBackoffMs[] = {2000, 5000, 15000, 30000};

class Watcher;

std::string backup_key(const settings::Follow& follow) {
	if (!follow.main_id.is_zero()) return "main " + to_hex(follow.main_id.view());
	if (!follow.address.empty()) return "address " + follow.address;
	return std::string();
}

class Role {
public:
	Role();
	~Role();
	Role(const Role&) = delete;
	Role& operator=(const Role&) = delete;

	void mirror_touched(std::size_t index);
	void mirrors_removing(const bit_array& mask, std::size_t count);
	void playlists_changed();
	void sync_now();
	std::string status() const;

	FollowerEngine& engine() { return m_engine; }
	void after_decision();
	unsigned revision() const { return m_revision; }
	Look look(std::size_t index);
	bool revertible(std::size_t index);
	std::size_t revert_to_leader(const std::vector<std::size_t>& indices);

private:
	enum class Stage { idle, searching, resolving, connecting, connected, waiting };

	void configure_engine(std::vector<NotWanted> not_wanted);
	void attempt();
	void connect_to(const sockaddr_in& address, const std::string& text);
	void on_resolved(const std::optional<sockaddr_in>& address, const std::string& error);
	void on_established(const Id& id, const std::string& name);
	void on_ended(const net::ClientEnded& ended);
	void look_for_main();
	void on_found(const std::vector<net::FoundMain>& found, const std::string& error);
	void wait_and_retry(std::uint64_t delay);
	std::uint64_t next_backoff();
	void pump();
	void on_step();
	void run_steps();
	void begin();
	void after_engine();
	void save_not_wanted();
	void bump();

	playlists::FollowerSide m_side;
	FollowerEngine m_engine;
	settings::Follow m_follow;
	net::Alive m_alive = net::make_alive();
	std::unique_ptr<net::Client> m_client;
	std::unique_ptr<net::Finder> m_finder;
	std::unique_ptr<net::Resolver> m_resolver;
	std::unique_ptr<Watcher> m_watcher;
	Stage m_stage = Stage::idle;
	std::string m_trying;
	std::string m_problem;
	std::size_t m_backoff = 0;
	bool m_searched = false;
	bool m_step_posted = false;
	bool m_in_step = false;
	bool m_slow_retry = false;
	bool m_backup_at_connect = false;
	SYSTEMTIME m_last_change = {};
	bool m_changed_once = false;
	unsigned m_revision = 0;
	std::size_t m_waiting = 0;
	SyncCounts m_counts;
};

std::unique_ptr<Role> g_role;

class Watcher : public playlist_callback_impl_base {
public:
	Watcher()
		: playlist_callback_impl_base(flag_on_items_added | flag_on_items_reordered | flag_on_items_removed | flag_on_items_replaced | flag_on_playlist_created | flag_on_playlists_removing | flag_on_playlist_renamed | flag_on_playlist_locked) {}

	void on_items_added(t_size playlist, t_size, metadb_handle_list_cref, const bit_array&) noexcept override { touched(playlist); }
	void on_items_reordered(t_size playlist, const t_size*, t_size) noexcept override { touched(playlist); }
	void on_items_removed(t_size playlist, const bit_array&, t_size, t_size) noexcept override { touched(playlist); }
	void on_items_replaced(t_size playlist, const bit_array&, const pfc::list_base_const_t<t_on_items_replaced_entry>&) noexcept override { touched(playlist); }
	void on_playlist_renamed(t_size playlist, const char*, t_size) noexcept override { touched(playlist); }
	void on_playlist_locked(t_size, bool locked) noexcept override {
		if (locked) return;
		try {
			if (g_role) g_role->playlists_changed();
		} catch (...) {
		}
	}
	void on_playlist_created(t_size, const char*, t_size) noexcept override {
		if (playlists::own_change_in_progress()) return;
		try {
			if (g_role) g_role->playlists_changed();
		} catch (...) {
		}
	}
	void on_playlists_removing(const bit_array& mask, t_size old_count, t_size) noexcept override {
		if (playlists::own_change_in_progress()) return;
		try {
			if (g_role) g_role->mirrors_removing(mask, old_count);
		} catch (...) {
		}
	}

private:
	static void touched(t_size playlist) noexcept {
		if (playlists::own_change_in_progress()) return;
		try {
			if (g_role) g_role->mirror_touched(playlist);
		} catch (...) {
		}
	}
};

Role::Role() : m_engine(windows_platform(), m_side) {
	try {
		begin();
	} catch (...) {
		m_alive->store(false);
		runtime::cancel_timer(runtime::Timer::follower_connect);
		runtime::cancel_timer(runtime::Timer::follower_edit);
		runtime::cancel_timer(runtime::Timer::follower_retry);
		runtime::cancel_timer(runtime::Timer::follower_step);
		throw;
	}
}

void Role::begin() {
	const settings::Sync sync = settings::sync();
	m_follow = settings::follow();
	std::vector<NotWanted> not_wanted;
	bool claimed = false;
	for (const settings::NotWantedItem& item : settings::not_wanted()) {
		NotWanted entry{item.id, item.name, item.main_id};
		if (entry.main_id.is_zero() && !m_follow.main_id.is_zero()) {
			entry.main_id = m_follow.main_id;
			claimed = true;
		}
		not_wanted.push_back(std::move(entry));
	}
	MirrorsAtStop away;
	for (const settings::NotWantedItem& item : settings::mirrors_at_stop()) {
		away.main_id = item.main_id;
		away.mirrors.push_back(NotWanted{item.id, item.name, item.main_id});
	}
	settings::set_mirrors_at_stop({});
	std::vector<NotWanted> gone;
	if (!m_follow.deleted_mirrors_return) gone = gone_while_away(away, m_side, m_follow.main_id, not_wanted);
	not_wanted.insert(not_wanted.end(), gone.begin(), gone.end());
	configure_engine(std::move(not_wanted));
	if (!gone.empty()) {
		log::line(std::to_string(gone.size()) + (gone.size() == 1 ? " mirror was" : " mirrors were") + " deleted here while this PC was not following; " + (gone.size() == 1 ? "it stays" : "they stay") + " gone and " + (gone.size() == 1 ? "is" : "are") + " listed under Decisions");
		save_not_wanted();
	} else if (claimed) {
		save_not_wanted();
	}
	net::ClientConfig config;
	config.identity = Identity{settings::instance_id(), sync.name, sync.key};
	net::ClientEvents events;
	events.established = [this](Id id, std::string name, bool, std::string) { on_established(id, name); };
	events.manifest = [this](Manifest manifest) {
		log::detail("playlist list " + std::to_string(manifest.generation) + " with " + std::to_string(manifest.entries.size()) + " playlists arrived");
		m_engine.manifest_received(std::move(manifest));
		pump();
	};
	events.playlist = [this](Id id, ContentHash hash, std::vector<Entry> entries) {
		m_engine.playlist_received(id, hash, std::move(entries));
		pump();
	};
	events.gone = [this](Id id) {
		m_engine.playlist_gone(id);
		pump();
	};
	events.ended = [this](net::ClientEnded ended) { on_ended(ended); };
	m_client = std::make_unique<net::Client>(runtime::reactor(), windows_platform(), std::move(config), std::move(events));
	m_finder = std::make_unique<net::Finder>(runtime::reactor(), windows_platform());
	m_resolver = std::make_unique<net::Resolver>(runtime::reactor());
	m_watcher = std::make_unique<Watcher>();
	m_side.on_backup_finished([alive = m_alive] { return alive->load(); }, [alive = m_alive, this] {
		if (!alive->load()) return;
		bump();
		pump();
	});
	const std::string key = backup_key(m_follow);
	const std::string backed_up = settings::backed_up_for();
	if (!key.empty() && backed_up != key) {
		if (m_follow.main_id.is_zero() && !backed_up.empty()) m_backup_at_connect = true;
		else m_engine.require_first_backup();
	}
	m_engine.verify_all();
	pump();
	attempt();
}

Role::~Role() {
	m_alive->store(false);
	try {
		std::vector<settings::NotWantedItem> record;
		for (const NotWanted& item : mirrors_at_stop(m_side, m_follow.main_id).mirrors) record.push_back(settings::NotWantedItem{item.id, item.name, item.main_id});
		settings::set_mirrors_at_stop(record);
		settings::keep_now();
	} catch (...) {
	}
	runtime::cancel_timer(runtime::Timer::follower_connect);
	runtime::cancel_timer(runtime::Timer::follower_edit);
	runtime::cancel_timer(runtime::Timer::follower_retry);
	runtime::cancel_timer(runtime::Timer::follower_step);
	m_watcher.reset();
	m_resolver.reset();
	m_finder.reset();
	m_client.reset();
	m_side.discard_prepared();
}

void Role::configure_engine(std::vector<NotWanted> not_wanted) {
	FollowerSettings engine_settings;
	engine_settings.main_id = m_follow.main_id;
	engine_settings.ignore_names = settings::ignore_names();
	engine_settings.deleted_mirrors_return = m_follow.deleted_mirrors_return;
	engine_settings.rules = LocalRules{m_follow.keep_order, m_follow.keep_removed, m_follow.keep_added};
	m_engine.configure(engine_settings, std::move(not_wanted));
}

void Role::attempt() {
	runtime::cancel_timer(runtime::Timer::follower_connect);
	m_searched = false;
	if (m_follow.address.empty() && m_follow.main_id.is_zero()) {
		m_stage = Stage::idle;
		m_problem = "No leader is chosen yet.";
		return;
	}
	sockaddr_in address = {};
	if (!m_follow.address.empty() && net::parse_address(m_follow.address, kDefaultPort, address)) {
		connect_to(address, m_follow.address);
		return;
	}
	std::string host;
	std::uint16_t port = kDefaultPort;
	if (!m_follow.address.empty() && net::split_host(m_follow.address, kDefaultPort, host, port)) {
		m_trying = m_follow.address;
		m_stage = Stage::resolving;
		m_resolver->lookup(host, port, [this](std::optional<sockaddr_in> found, std::string error) { on_resolved(found, error); });
		return;
	}
	if (!m_follow.address.empty()) {
		const std::string problem = "the address " + m_follow.address + " is neither an IP address nor a name that can be looked up";
		if (problem != m_problem) log::line(problem);
		m_problem = problem;
		if (m_follow.main_id.is_zero()) {
			bump();
			m_slow_retry = true;
			wait_and_retry(kRetryMs);
			return;
		}
	}
	look_for_main();
}

void Role::on_resolved(const std::optional<sockaddr_in>& address, const std::string& error) {
	if (m_stage != Stage::resolving) return;
	if (address) {
		connect_to(*address, m_follow.address);
		return;
	}
	const std::string problem = "the name " + m_follow.address + " could not be looked up: " + error;
	if (problem != m_problem) log::line(problem);
	m_problem = problem;
	bump();
	if (!m_follow.main_id.is_zero()) {
		look_for_main();
		return;
	}
	wait_and_retry(next_backoff());
}

void Role::connect_to(const sockaddr_in& address, const std::string& text) {
	m_trying = text;
	m_stage = Stage::connecting;
	m_client->connect(address, m_follow.main_id.is_zero() ? std::nullopt : std::optional<Id>(m_follow.main_id));
}

void Role::on_established(const Id& id, const std::string& name) {
	m_stage = Stage::connected;
	m_backoff = 0;
	m_slow_retry = false;
	m_problem.clear();
	const bool adopted = m_follow.main_id.is_zero();
	sockaddr_in literal = {};
	std::string host;
	std::uint16_t port = kDefaultPort;
	const bool typed_name = !m_follow.address.empty() && !net::parse_address(m_follow.address, kDefaultPort, literal) && net::split_host(m_follow.address, kDefaultPort, host, port);
	const std::string address = typed_name ? m_follow.address : m_trying;
	if (adopted || m_follow.main_name != log::printable(name) || m_follow.address != address) {
		const std::string key_before = backup_key(m_follow);
		m_follow.main_id = id;
		m_follow.main_name = log::printable(name);
		m_follow.address = address;
		settings::set_follow(m_follow);
		if (!key_before.empty() && settings::backed_up_for() == key_before) settings::set_backed_up_for(backup_key(m_follow));
		settings::keep_now();
		roles::followed_main_learned();
	}
	if (m_backup_at_connect) {
		m_backup_at_connect = false;
		if (settings::backed_up_for() != backup_key(m_follow)) m_engine.require_first_backup();
	}
	if (adopted) configure_engine(m_engine.not_wanted());
	log::line("connected to the leader \"" + name + "\" at " + m_trying);
	m_engine.connected();
	bump();
	pump();
}

void Role::on_ended(const net::ClientEnded& ended) {
	const bool was_connected = ended.was_established;
	if (was_connected) {
		m_engine.disconnected();
		log::line("lost the leader" + (ended.why.empty() ? std::string() : ": " + ended.why));
	}
	const std::string problem = ended.why.empty() ? std::string("no connection") : ended.why;
	const CloseReason reason = ended.reason;
	const bool final_answer = reason == CloseReason::refused_key || reason == CloseReason::main_failed_key_check || reason == CloseReason::refused_version || reason == CloseReason::version_mismatch || reason == CloseReason::refused_full || reason == CloseReason::refused_not_serving;
	if (!was_connected && problem != m_problem && final_answer) log::line("the leader at " + m_trying + " did not accept this PC: " + problem);
	if (!was_connected && !final_answer && m_slow_retry) {
		bump();
		pump();
		wait_and_retry(kRetryMs);
		return;
	}
	m_problem = problem;
	bump();
	pump();
	if (final_answer) {
		m_slow_retry = true;
		wait_and_retry(kRetryMs);
		return;
	}
	if (!was_connected && !m_searched && !m_follow.main_id.is_zero()) {
		look_for_main();
		return;
	}
	wait_and_retry(next_backoff());
}

std::uint64_t Role::next_backoff() {
	const std::uint64_t delay = kBackoffMs[(std::min)(m_backoff, std::size(kBackoffMs) - 1)];
	++m_backoff;
	return delay;
}

void Role::look_for_main() {
	m_searched = true;
	m_stage = Stage::searching;
	m_finder->query(settings::discovery_port(), [this](std::vector<net::FoundMain> found, std::string error) { on_found(found, error); });
}

void Role::on_found(const std::vector<net::FoundMain>& found, const std::string& error) {
	if (m_stage != Stage::searching) return;
	const net::FoundMain* chosen = nullptr;
	for (const net::FoundMain& main_pc : found) {
		if (m_follow.main_id.is_zero() || main_pc.id != m_follow.main_id) continue;
		if (!chosen || main_pc.address == m_follow.address) chosen = &main_pc;
	}
	if (chosen) {
		connect_to(chosen->endpoint, chosen->address);
		return;
	}
	if (!error.empty()) m_problem = error;
	else if (m_problem.empty()) m_problem = "the leader was not found on the network";
	bump();
	wait_and_retry(next_backoff());
}

void Role::wait_and_retry(std::uint64_t delay) {
	m_stage = Stage::waiting;
	runtime::set_timer(runtime::Timer::follower_connect, delay, [this] { attempt(); });
}

void Role::pump() {
	if (m_step_posted) return;
	m_step_posted = true;
	runtime::later(m_alive, [this] { on_step(); });
}

void Role::on_step() {
	if (m_in_step) {
		m_step_posted = true;
		runtime::set_timer(runtime::Timer::follower_step, kBreathMs, [this] { on_step(); });
		return;
	}
	m_step_posted = false;
	const runtime::Busy busy(m_in_step);
	try {
		run_steps();
	} catch (...) {
		m_step_posted = true;
		runtime::set_timer(runtime::Timer::follower_step, kRetryMs, [this] { on_step(); });
		throw;
	}
}

void Role::run_steps() {
	const double slice_started = runtime::precise_ms();
	for (;;) {
		const double started = runtime::precise_ms();
		if (m_engine.has_work()) {
			const playlists::OwnChange guard;
			m_engine.clock(GetTickCount64());
			m_engine.step();
		}
		const double stepped = runtime::precise_ms();
		const char* const what = m_engine.last_step();
		after_engine();
		const double finished = runtime::precise_ms();
		if (finished - started >= kSlowStepMs && log::detail_enabled()) {
			log::line("a step took " + std::to_string(static_cast<int>(finished - started)) + " ms: " + what + " " + std::to_string(static_cast<int>(stepped - started)) + " ms, the rest " + std::to_string(static_cast<int>(finished - stepped)) + " ms");
		}
		if (!m_engine.has_work()) return;
		if (finished - slice_started >= kSliceMs) break;
	}
	m_step_posted = true;
	runtime::set_timer(runtime::Timer::follower_step, kBreathMs, [this] { on_step(); });
}

void Role::after_engine() {
	if (m_stage == Stage::connected) {
		if (const auto id = m_engine.take_fetch()) m_client->request(*id);
	}
	metadb_handle_list inserted = m_side.take_inserted();
	if (inserted.get_count() > 0 && m_follow.read_tags) tag_loader::add(inserted);
	if (m_engine.take_edit_timer_wanted()) {
		runtime::set_timer(runtime::Timer::follower_edit, kEditQuietMs, [this] {
			m_engine.edit_timer_fired();
			pump();
		});
	}
	if (m_engine.take_retry_wanted()) {
		runtime::set_timer(runtime::Timer::follower_retry, kRetryMs, [this] {
			m_engine.retry_timer_fired();
			pump();
		});
	}
	if (m_engine.take_not_wanted_changed()) save_not_wanted();
	if (m_engine.take_first_backup_written()) {
		settings::set_backed_up_for(backup_key(m_follow));
		settings::keep_now();
		bump();
	}
	for (const std::string& line : m_engine.take_log()) log::line(line);
	const SyncCounts counts = m_engine.take_counts();
	m_counts.created += counts.created;
	m_counts.updated += counts.updated;
	m_counts.renamed += counts.renamed;
	m_counts.deleted += counts.deleted;
	m_counts.adopted += counts.adopted;
	m_counts.split += counts.split;
	m_counts.repaired += counts.repaired;
	m_counts.kept += counts.kept;
	if (counts.any()) {
		GetLocalTime(&m_last_change);
		m_changed_once = true;
	}
	const std::size_t waiting = m_engine.clashes().size() + (m_engine.pending_deletions().empty() ? 0 : 1);
	if (waiting > m_waiting) log::line(std::to_string(waiting) + (waiting == 1 ? " decision is" : " decisions are") + " waiting: Preferences > Tools > Unison > Decisions");
	m_waiting = waiting;
	if (m_engine.settled()) {
		if (m_counts.any()) {
			std::string parts;
			const auto add = [&parts](unsigned count, const char* one, const char* many) {
				if (count == 0) return;
				parts += (parts.empty() ? "" : ", ") + std::to_string(count) + " " + (count == 1 ? one : many);
			};
			add(m_counts.created, "new playlist", "new playlists");
			add(m_counts.updated, "playlist changed", "playlists changed");
			add(m_counts.renamed, "renamed", "renamed");
			add(m_counts.deleted, "deleted", "deleted");
			add(m_counts.adopted, "existing playlist taken over as a mirror", "existing playlists taken over as mirrors");
			add(m_counts.split, "local copy kept", "local copies kept");
			add(m_counts.repaired, "mirror kept under a new id from the leader", "mirrors kept under new ids from the leader");
			add(m_counts.kept, "change of yours kept in a mirror", "changes of yours kept in mirrors");
			log::line("synced: " + parts);
			m_counts = SyncCounts();
		}
		bump();
	}
}

void Role::bump() {
	++m_revision;
	sync_status::changed();
}

Look Role::look(std::size_t index) {
	const LocalPlaylist info = m_side.describe(index);
	Look result;
	result.status = m_engine.status_of(index, info);
	if (info.tag) result.changes = count_changes(info.tag->local);
	result.leader = m_follow.main_name.empty() ? m_follow.address : m_follow.main_name;
	return result;
}

bool Role::revertible(std::size_t index) {
	if (index >= m_side.count()) return false;
	return m_engine.revertible(m_side.describe(index));
}

std::size_t Role::revert_to_leader(const std::vector<std::size_t>& indices) {
	std::vector<Id> ids;
	std::string names;
	const std::size_t count = m_side.count();
	for (const std::size_t index : indices) {
		if (index >= count) continue;
		const LocalPlaylist info = m_side.describe(index);
		if (!m_engine.revertible(info)) continue;
		ids.push_back(info.tag->playlist_id);
		names += (names.empty() ? "\"" : ", \"") + info.name + "\"";
	}
	const std::size_t queued = m_engine.revert_to_leader(ids);
	if (queued > 0) log::line("reverting " + names + " to the leader's " + (queued == 1 ? "playlist" : "playlists") + ", after a backup");
	after_decision();
	return queued;
}

void Role::save_not_wanted() {
	std::vector<settings::NotWantedItem> items;
	for (const NotWanted& item : m_engine.not_wanted()) items.push_back(settings::NotWantedItem{item.id, item.name, item.main_id});
	settings::set_not_wanted(items);
	settings::keep_now();
	bump();
}

void Role::after_decision() {
	if (m_engine.take_not_wanted_changed()) save_not_wanted();
	bump();
	pump();
}

void Role::mirror_touched(std::size_t index) {
	const auto tag = playlists::read_tag(index);
	if (!tag || tag->main_id != m_follow.main_id) return;
	m_engine.mirror_touched(tag->playlist_id);
	pump();
}

void Role::mirrors_removing(const bit_array& mask, std::size_t count) {
	for (std::size_t index = mask.find_first(true, 0, count); index < count; index = mask.find_next(true, index, count)) {
		const auto tag = playlists::read_tag(index);
		if (tag) m_engine.mirror_removed_by_user(*tag);
	}
	pump();
}

void Role::playlists_changed() {
	m_engine.playlists_changed();
	pump();
}

void Role::sync_now() {
	m_backoff = 0;
	const bool was_connected = m_stage == Stage::connected;
	m_client->disconnect();
	m_stage = Stage::idle;
	if (was_connected) m_engine.disconnected();
	m_engine.verify_all();
	pump();
	attempt();
}

std::string Role::status() const {
	std::string text;
	const std::string name = m_follow.main_name.empty() ? m_follow.address : "\"" + m_follow.main_name + "\"";
	switch (m_stage) {
	case Stage::idle: return m_problem;
	case Stage::connected: {
		text = "Connected to " + name + ".";
		if (m_changed_once) {
			char time[16];
			sprintf_s(time, "%02u:%02u", m_last_change.wHour, m_last_change.wMinute);
			text += std::string(" Last change at ") + time + ".";
		}
		break;
	}
	case Stage::resolving: text = "Looking up " + m_trying + "." + (m_problem.empty() ? std::string() : " The last try: " + m_problem + "."); break;
	case Stage::connecting: text = "Connecting to " + m_trying + "." + (m_problem.empty() ? std::string() : " The last try: " + m_problem + "."); break;
	case Stage::searching: text = "Looking for " + name + " on the network."; break;
	case Stage::waiting: text = "Not connected to " + name + ": " + m_problem + (m_problem == net::kNoAnswer ? " (if that PC is on, its firewall may be blocking foobar2000)" : "") + ". " + (m_slow_retry ? "Trying again every 30 seconds." : "Trying again shortly."); break;
	}
	return text;
}

}

void start() {
	if (g_role || !runtime::running()) return;
	tag_loader::start();
	g_role = std::make_unique<Role>();
	sync_status::changed();
}

void stop() {
	decisions::close();
	g_role.reset();
	tag_loader::stop();
	sync_status::changed();
}

bool running() {
	return g_role != nullptr;
}

std::string status_text() {
	if (!g_role) return std::string();
	std::string text = g_role->status();
	const FollowerEngine& engine = g_role->engine();
	if (engine.waiting_for_first_backup()) {
		text = (engine.backup_failing() ? std::string("The backup of this PC's playlists could not be saved, so nothing is changed here yet; trying again every 30 seconds (the console has the reason). ") : std::string("Saving a backup of this PC's playlists before anything is changed. ")) + text;
	} else if (engine.backup_failing()) {
		text += " A backup could not be saved, so playlists to be deleted or taken over are left as they are for now (the console has the reason).";
	}
	const std::size_t mirrors = g_role->engine().mirror_count();
	text += " Playlists mirrored: " + std::to_string(mirrors) + ".";
	const std::size_t waiting = g_role->engine().clashes().size() + (g_role->engine().pending_deletions().empty() ? 0 : 1);
	if (waiting > 0) text += " Waiting for your decision: " + std::to_string(waiting) + ".";
	const std::vector<std::string> left = engine.left_alone();
	if (!left.empty()) {
		text += " Left alone because something keeps changing " + std::string(left.size() == 1 ? "it" : "them") + ":";
		for (std::size_t i = 0; i < left.size(); ++i) text += (i == 0 ? " \"" : ", \"") + left[i] + "\"";
		text += " (Sync now tries again).";
	}
	return text;
}

void sync_now() {
	if (g_role) g_role->sync_now();
}

std::vector<Clash> clashes() {
	return g_role ? g_role->engine().clashes() : std::vector<Clash>();
}

std::vector<PendingDeletion> pending_deletions() {
	return g_role ? g_role->engine().pending_deletions() : std::vector<PendingDeletion>();
}

std::vector<NotWanted> not_wanted() {
	return g_role ? g_role->engine().not_wanted() : std::vector<NotWanted>();
}

void resolve_clash(const Id& id, ClashChoice choice) {
	if (!g_role) return;
	{
		const playlists::OwnChange guard;
		g_role->engine().resolve_clash(id, choice);
	}
	g_role->after_decision();
}

void resolve_deletions(bool delete_them, const std::vector<Id>& shown) {
	if (!g_role) return;
	{
		const playlists::OwnChange guard;
		g_role->engine().resolve_deletions(delete_them, shown);
	}
	g_role->after_decision();
}

std::size_t use_leader_order() {
	if (!g_role) return 0;
	std::size_t changed = 0;
	{
		const playlists::OwnChange guard;
		changed = g_role->engine().use_leader_order();
	}
	if (changed > 0) log::line("putting " + std::to_string(changed) + (changed == 1 ? " mirror" : " mirrors") + " back in the leader's order");
	g_role->after_decision();
	return changed;
}

std::size_t make_exact_copies() {
	if (!g_role) return 0;
	const std::size_t queued = g_role->engine().make_exact_copies();
	if (queued > 0) log::line("making " + std::to_string(queued) + (queued == 1 ? " mirror an exact copy" : " mirrors exact copies") + " of the leader's playlists again, after a backup");
	g_role->after_decision();
	return queued;
}

bool can_revert(std::size_t index) {
	return g_role && g_role->revertible(index);
}

std::size_t revert_to_leader(const std::vector<std::size_t>& indices) {
	return g_role ? g_role->revert_to_leader(indices) : 0;
}

void mirror_again(const Id& id) {
	if (!g_role) return;
	g_role->engine().mirror_again(id);
	g_role->after_decision();
}

unsigned decisions_revision() {
	return g_role ? g_role->revision() : 0;
}

std::optional<Look> look(std::size_t index) {
	if (!g_role) return std::nullopt;
	return g_role->look(index);
}

}
