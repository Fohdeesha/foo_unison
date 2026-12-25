#include "host/pch.h"

#include "core/follower_engine.h"
#include "host/autosave.h"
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
constexpr std::uint64_t kLongRetryMs = 300000;
constexpr std::uint64_t kSteadyMs = 60000;
constexpr std::uint64_t kBackoffMs[] = {2000, 5000, 15000, 30000};
constexpr double kSlowStepMs = 15;
constexpr int kRefusalsBeforeNewIdentity = 3;
constexpr std::size_t kNamesShown = 3;

class Watcher;

std::string backup_key(const settings::Follow& follow) {
	if (!follow.main_id.is_zero()) return "main " + to_hex(follow.main_id.view());
	if (!follow.address.empty()) return "address " + follow.address;
	return std::string();
}

std::string counted(std::size_t count, const char* one, const char* many) {
	return std::to_string(count) + " " + (count == 1 ? one : many);
}

void add_part(std::string& parts, unsigned count, const char* one, const char* many) {
	if (count > 0) parts += (parts.empty() ? "" : ", ") + counted(count, one, many);
}

class Role {
public:
	Role();
	~Role();
	Role(const Role&) = delete;
	Role& operator=(const Role&) = delete;

	void edited(std::size_t index, EditBy by);
	void renamed(std::size_t index);
	void removing(const bit_array& mask, std::size_t count);
	void rearranged();
	void sync_now();
	std::string status() const;

	FollowerEngine& engine() { return m_engine; }
	void after_decision();
	std::size_t decisions_waiting() const { return m_engine.clashes().size() + m_engine.pending_deletions().size(); }
	Look look(std::size_t index);
	template <typename Test>
	std::vector<Id> mirrors_among(const std::vector<std::size_t>& indices, Test test, std::string* names = nullptr);
	std::size_t revert_to_leader(const std::vector<std::size_t>& indices);
	std::size_t detach(const std::vector<std::size_t>& indices);
	bool can_revert(std::size_t index) { return index < m_side.count() && m_engine.revertible(m_side.describe(index)); }
	bool is_mirror(std::size_t index) { return index < m_side.count() && m_engine.is_mirror(m_side.describe(index)); }

private:
	enum class Stage { idle, searching, resolving, connecting, connected, waiting };

	void begin();
	void make_client();
	void configure_engine(std::vector<NotWanted> not_wanted);
	void read_waiting_tags();
	void attempt();
	void connect_to(const sockaddr_in& address, const std::string& text, const Id& expected);
	void on_resolved(const std::optional<sockaddr_in>& address, const std::string& error);
	void on_established(const Id& id, const std::string& name);
	void learn_leader(const Id& id, const std::string& name);
	void on_ended(const net::ClientEnded& ended);
	std::string why(const net::ClientEnded& ended) const;
	void look_for_leader();
	void on_found(const std::vector<net::FoundMain>& found, const std::string& error);
	void stay(Stage stage, const std::string& problem);
	void wait_and_retry(std::uint64_t delay);
	std::uint64_t next_backoff();
	std::string leader_text() const;
	bool step();
	void after_engine();
	void say_counts();

	playlists::FollowerSide m_side;
	FollowerEngine m_engine;
	settings::Follow m_follow;
	Id m_leader;
	std::string m_name;
	std::string m_key;
	net::Alive m_alive = net::make_alive();
	runtime::Stepper m_stepper{runtime::Timer::follower_step, [this] { return step(); }};
	std::unique_ptr<net::Client> m_client;
	std::unique_ptr<net::Finder> m_finder;
	std::unique_ptr<net::Resolver> m_resolver;
	std::unique_ptr<Watcher> m_watcher;
	Stage m_stage = Stage::idle;
	std::string m_trying;
	std::string m_problem;
	std::string m_problem_told;
	std::size_t m_backoff = 0;
	std::uint64_t m_connected_at = 0;
	int m_identity_refusals = 0;
	bool m_searched = false;
	bool m_slow_retry = false;
	bool m_backup_at_connect = false;
	bool m_backup_failed_before = false;
	bool m_changed_once = false;
	SYSTEMTIME m_last_change = {};
	std::size_t m_waiting = 0;
	SyncCounts m_counts;
};

std::unique_ptr<Role> g_role;

class Watcher : public playlist_callback_impl_base {
public:
	Watcher()
		: playlist_callback_impl_base(flag_on_items_added | flag_on_items_reordered | flag_on_items_removed | flag_on_items_replaced | flag_on_playlist_created | flag_on_playlists_reorder | flag_on_playlists_removing | flag_on_playlists_removed | flag_on_playlist_renamed | flag_on_playlist_locked) {}

	void on_items_added(t_size playlist, t_size start, metadb_handle_list_cref items, const bit_array&) noexcept override {
		edited(playlist, start == 0 && items.get_count() == playlist_manager::get()->playlist_get_item_count(playlist));
	}
	void on_items_reordered(t_size playlist, const t_size*, t_size) noexcept override { edited(playlist, false); }
	void on_items_removed(t_size playlist, const bit_array&, t_size, t_size left) noexcept override { edited(playlist, left == 0); }
	void on_items_replaced(t_size playlist, const bit_array&, const pfc::list_base_const_t<t_on_items_replaced_entry>&) noexcept override { edited(playlist, false); }
	void on_playlist_renamed(t_size playlist, const char*, t_size) noexcept override {
		tell([playlist](Role& role) { role.renamed(playlist); });
	}
	void on_playlist_locked(t_size, bool locked) noexcept override {
		if (!locked) rearranged();
	}
	void on_playlist_created(t_size, const char*, t_size) noexcept override { rearranged(); }
	void on_playlists_reorder(const t_size*, t_size) noexcept override { rearranged(); }
	void on_playlists_removing(const bit_array& mask, t_size old_count, t_size) noexcept override {
		tell([&mask, old_count](Role& role) { role.removing(mask, old_count); });
	}
	void on_playlists_removed(const bit_array&, t_size, t_size) noexcept override { rearranged(); }

private:
	template <typename Work>
	static void tell(Work work) noexcept {
		if (playlists::own_change_in_progress()) return;
		try {
			if (g_role) work(*g_role);
		} catch (...) {
		}
	}

	static void edited(t_size playlist, bool all_at_once) noexcept {
		tell([playlist, all_at_once](Role& role) {
			const bool undo_or_redo = all_at_once && playlist_manager::get()->playlist_is_redo_available(playlist);
			role.edited(playlist, undo_or_redo ? EditBy::undo_or_redo : EditBy::hand);
		});
	}

	static void rearranged() noexcept {
		tell([](Role& role) { role.rearranged(); });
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
		throw;
	}
}

void Role::begin() {
	const settings::Sync sync = settings::sync();
	m_name = sync.name;
	m_key = sync.key;
	m_follow = settings::follow();
	MirrorsAtStop away;
	away.mirrors = settings::mirrors_at_stop();
	if (!away.mirrors.empty()) away.main_id = away.mirrors.front().main_id;
	m_leader = !m_follow.main_id.is_zero() ? m_follow.main_id : !settings::last_leader().is_zero() ? settings::last_leader() : away.main_id;
	settings::set_mirrors_at_stop({});
	std::vector<NotWanted> not_wanted = settings::not_wanted();
	std::vector<NotWanted> gone;
	if (!m_follow.deleted_mirrors_return) gone = gone_while_away(away, m_side, m_leader, not_wanted);
	not_wanted.insert(not_wanted.end(), gone.begin(), gone.end());
	configure_engine(std::move(not_wanted));
	settings::set_not_wanted(m_engine.not_wanted());
	if (!gone.empty()) log::line(counted(gone.size(), "mirror was", "mirrors were") + " deleted here while this PC was not following; " + (gone.size() == 1 ? "it stays gone and is" : "they stay gone and are") + " listed under Decisions");
	std::vector<PendingDeletion> question;
	for (const NotWanted& item : settings::deletions_waiting()) {
		if (item.main_id == m_leader) question.push_back(PendingDeletion{item.id, item.name});
	}
	m_engine.open_question(std::move(question));
	m_engine.open_answers(settings::answers(m_leader));
	make_client();
	m_finder = std::make_unique<net::Finder>(runtime::reactor(), windows_platform());
	m_resolver = std::make_unique<net::Resolver>(runtime::reactor());
	m_watcher = std::make_unique<Watcher>();
	m_side.on_backup_finished([alive = m_alive] { return alive->load(); }, [alive = m_alive, this] {
		if (alive->load()) m_stepper.wake();
	});
	const std::string key = backup_key(m_follow);
	const std::string backed_up = settings::backed_up_for();
	if (key.empty() || (m_follow.main_id.is_zero() && !backed_up.empty() && backed_up != key)) m_backup_at_connect = true;
	else if (backed_up != key) m_engine.require_first_backup();
	read_waiting_tags();
	m_engine.verify_all();
	m_stepper.wake();
	attempt();
}

Role::~Role() {
	m_alive->store(false);
	m_watcher.reset();
	try {
		const playlists::OwnChange guard;
		m_engine.keep_waiting_edits();
		if (!core_api::is_shutting_down()) settings::set_mirrors_at_stop(mirrors_at_stop(m_side, m_leader).mirrors);
	} catch (...) {
	}
	runtime::cancel_timer(runtime::Timer::follower_connect);
	runtime::cancel_timer(runtime::Timer::follower_edit);
	runtime::cancel_timer(runtime::Timer::follower_retry);
	m_resolver.reset();
	m_finder.reset();
	m_client.reset();
	m_side.discard_prepared();
}

void Role::make_client() {
	net::ClientConfig config;
	config.identity = Identity{settings::instance_id(), m_name, m_key};
	net::ClientEvents events;
	events.established = [this](Id id, std::string name) { on_established(id, name); };
	events.manifest = [this](Manifest manifest) {
		log::detail("playlist list " + std::to_string(manifest.generation) + " with " + std::to_string(manifest.entries.size()) + " playlists arrived");
		m_engine.manifest_received(std::move(manifest));
		m_stepper.wake();
	};
	events.playlist = [this](Id id, ContentHash hash, std::vector<Entry> entries) {
		m_engine.playlist_received(id, hash, std::move(entries));
		m_stepper.wake();
	};
	events.gone = [this](Id id) {
		m_engine.playlist_gone(id);
		m_stepper.wake();
	};
	events.ended = [this](net::ClientEnded ended) { on_ended(ended); };
	m_client = std::make_unique<net::Client>(runtime::reactor(), windows_platform(), std::move(config), std::move(events));
}

void Role::configure_engine(std::vector<NotWanted> not_wanted) {
	for (NotWanted& item : not_wanted) {
		if (item.main_id.is_zero()) item.main_id = m_leader;
	}
	FollowerSettings engine_settings;
	engine_settings.main_id = m_leader;
	engine_settings.ignore_names = settings::ignore_names();
	engine_settings.deleted_mirrors_return = m_follow.deleted_mirrors_return;
	engine_settings.rules = LocalRules{m_follow.keep_order, m_follow.keep_removed, m_follow.keep_added};
	m_engine.configure(engine_settings, std::move(not_wanted));
}

void Role::read_waiting_tags() {
	if (!m_follow.read_tags || !settings::tags_waiting()) return;
	for (std::size_t index = 0; index < m_side.count(); ++index) {
		if (!is_mirror(index)) continue;
		metadb_handle_list items;
		playlist_manager::get()->playlist_get_all_items(index, items);
		tag_loader::add(items);
	}
}

void Role::attempt() {
	runtime::cancel_timer(runtime::Timer::follower_connect);
	m_searched = false;
	if (m_follow.address.empty()) {
		look_for_leader();
		return;
	}
	const std::optional<net::Target> target = net::read_target(m_follow.address, kDefaultPort);
	if (target && target->address) {
		connect_to(*target->address, m_follow.address, m_follow.main_id);
	} else if (target) {
		m_trying = m_follow.address;
		stay(Stage::resolving, m_problem);
		m_resolver->lookup(target->host, target->port, [this](std::optional<sockaddr_in> found, std::string error) { on_resolved(found, error); });
	} else if (!m_follow.main_id.is_zero()) {
		look_for_leader();
	} else {
		stay(Stage::idle, "The address " + m_follow.address + " is neither an IP address nor a name that can be looked up.");
	}
}

void Role::on_resolved(const std::optional<sockaddr_in>& address, const std::string& error) {
	if (m_stage != Stage::resolving) return;
	if (address) {
		connect_to(*address, m_follow.address, m_follow.main_id);
		return;
	}
	m_problem = "the name " + m_follow.address + " could not be looked up: " + error;
	if (m_follow.main_id.is_zero()) wait_and_retry(next_backoff());
	else look_for_leader();
}

void Role::connect_to(const sockaddr_in& address, const std::string& text, const Id& expected) {
	m_trying = text;
	stay(Stage::connecting, m_problem);
	m_client->connect(address, expected.is_zero() ? std::nullopt : std::optional<Id>(expected));
}

void Role::on_established(const Id& id, const std::string& name) {
	m_connected_at = GetTickCount64();
	m_slow_retry = false;
	m_identity_refusals = 0;
	m_problem_told.clear();
	stay(Stage::connected, std::string());
	learn_leader(id, log::printable(name));
	if (m_backup_at_connect) {
		m_backup_at_connect = false;
		if (settings::backed_up_for() != backup_key(m_follow)) m_engine.require_first_backup();
	}
	if (id != m_leader) {
		m_leader = id;
		configure_engine(m_engine.not_wanted());
	}
	log::line("connected to the leader \"" + name + "\" at " + m_trying);
	m_engine.connected();
	m_stepper.wake();
}

void Role::learn_leader(const Id& id, const std::string& name) {
	settings::set_last_leader(id);
	const std::optional<net::Target> stored = net::read_target(m_follow.address, kDefaultPort);
	const std::string address = stored && !stored->address ? m_follow.address : m_trying;
	if (m_follow.main_id == id && m_follow.main_name == name && m_follow.address == address) return;
	const std::string key_before = backup_key(m_follow);
	m_follow.main_id = id;
	m_follow.main_name = name;
	m_follow.address = address;
	settings::set_follow(m_follow);
	autosave::keep_settings();
	if (!key_before.empty() && settings::backed_up_for() == key_before) settings::set_backed_up_for(backup_key(m_follow));
	roles::followed_main_learned();
}

std::string Role::why(const net::ClientEnded& ended) const {
	if (ended.reason == CloseReason::refused_key && m_key.empty()) return "the leader asks for a network key";
	return ended.why.empty() ? std::string("no connection") : ended.why;
}

void Role::on_ended(const net::ClientEnded& ended) {
	const CloseReason reason = ended.reason;
	if (ended.was_established) {
		m_engine.disconnected();
		m_stepper.wake();
		m_problem_told = why(ended);
		log::line("lost the leader: " + m_problem_told);
		if (GetTickCount64() - m_connected_at >= kSteadyMs) m_backoff = 0;
	}
	const bool closed_in_silence = ended.was_reached && !ended.was_established && reason == CloseReason::none;
	if (closed_in_silence && m_slow_retry) {
		wait_and_retry(kRetryMs);
		return;
	}
	m_problem = why(ended);
	m_slow_retry = reason == CloseReason::refused_key || reason == CloseReason::main_failed_key_check || reason == CloseReason::refused_version || reason == CloseReason::version_mismatch || reason == CloseReason::refused_full;
	if (m_slow_retry) {
		wait_and_retry(kRetryMs);
		return;
	}
	if (reason == CloseReason::refused_same_identity && ++m_identity_refusals >= kRefusalsBeforeNewIdentity) {
		m_identity_refusals = 0;
		log::line("another foobar2000 with the same identity stays connected to the leader (was this one copied from it?), so this one takes a new identity");
		settings::new_instance_id();
		make_client();
	}
	if (!ended.was_established && !m_searched && !m_follow.main_id.is_zero() && reason != CloseReason::refused_same_identity) look_for_leader();
	else wait_and_retry(next_backoff());
}

std::uint64_t Role::next_backoff() {
	const std::uint64_t delay = kBackoffMs[(std::min)(m_backoff, std::size(kBackoffMs) - 1)];
	++m_backoff;
	return delay;
}

void Role::look_for_leader() {
	m_searched = true;
	stay(Stage::searching, m_problem);
	m_finder->query(settings::discovery_port(), [this](std::vector<net::FoundMain> found, std::string error) { on_found(found, error); });
}

void Role::on_found(const std::vector<net::FoundMain>& found, const std::string& error) {
	if (m_stage != Stage::searching) return;
	const bool any_will_do = m_follow.main_id.is_zero();
	const std::optional<net::Target> stored = net::read_target(m_follow.address, kDefaultPort);
	const auto stored_place = [&stored](const net::FoundMain& leader) { return stored && stored->address && stored->address->sin_addr.s_addr == leader.endpoint.sin_addr.s_addr && stored->address->sin_port == leader.endpoint.sin_port; };
	const net::FoundMain* chosen = nullptr;
	for (const net::FoundMain& leader : found) {
		if (!any_will_do && leader.id != m_follow.main_id) continue;
		if (chosen && chosen->id != leader.id) {
			m_problem = "more than one was found. Pick one under Leader to follow and press Apply";
			wait_and_retry(kRetryMs);
			return;
		}
		if (!chosen || stored_place(leader)) chosen = &leader;
	}
	if (chosen) {
		connect_to(chosen->endpoint, chosen->address, chosen->id);
		return;
	}
	if (!error.empty()) m_problem = error;
	else if (m_problem.empty() || any_will_do) m_problem = any_will_do ? "no leader was found on this network" : "the leader was not found on this network";
	wait_and_retry(any_will_do ? kRetryMs : next_backoff());
}

void Role::stay(Stage stage, const std::string& problem) {
	m_stage = stage;
	m_problem = problem;
	sync_status::changed();
}

void Role::wait_and_retry(std::uint64_t delay) {
	stay(Stage::waiting, m_problem);
	if (m_problem != m_problem_told) log::line("not connected to " + leader_text() + ": " + m_problem);
	m_problem_told = m_problem;
	runtime::set_timer(runtime::Timer::follower_connect, delay, [this] { attempt(); });
}

bool Role::step() {
	const double started = runtime::precise_ms();
	if (m_engine.has_work()) {
		const playlists::OwnChange guard;
		m_engine.clock(GetTickCount64());
		m_engine.step();
	}
	sync_status::changed();
	const double stepped = runtime::precise_ms();
	const char* const what = m_engine.last_step();
	after_engine();
	const double finished = runtime::precise_ms();
	if (finished - started >= kSlowStepMs && log::detail_enabled()) {
		log::line("a step took " + std::to_string(static_cast<int>(finished - started)) + " ms: " + what + " " + std::to_string(static_cast<int>(stepped - started)) + " ms, the rest " + std::to_string(static_cast<int>(finished - stepped)) + " ms");
	}
	return m_engine.has_work();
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
			m_stepper.wake();
		});
	}
	const bool backup_failing = m_engine.backup_failing();
	if (m_engine.take_retry_wanted()) {
		runtime::set_timer(runtime::Timer::follower_retry, backup_failing && m_backup_failed_before ? kLongRetryMs : kRetryMs, [this] {
			m_engine.retry_timer_fired();
			m_stepper.wake();
		});
		m_backup_failed_before = backup_failing;
	}
	if (!backup_failing) m_backup_failed_before = false;
	if (m_engine.take_not_wanted_changed()) settings::set_not_wanted(m_engine.not_wanted());
	if (m_engine.take_question_changed()) {
		std::vector<NotWanted> question;
		for (const PendingDeletion& item : m_engine.pending_deletions()) question.push_back(NotWanted{item.id, item.name, m_leader});
		settings::set_deletions_waiting(question);
	}
	settings::set_answers(m_leader, m_engine.answers());
	if (m_engine.take_first_backup_written()) {
		settings::set_backed_up_for(backup_key(m_follow));
		sync_status::changed();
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
	if (counts.created + counts.updated + counts.renamed + counts.deleted + counts.adopted > 0) {
		GetLocalTime(&m_last_change);
		m_changed_once = true;
	}
	const std::size_t waiting = decisions_waiting();
	if (waiting > m_waiting) log::line(counted(waiting, "decision is", "decisions are") + " waiting: Preferences > Tools > Unison > Decisions");
	m_waiting = waiting;
	if (m_engine.quiet() && m_counts.any()) say_counts();
}

void Role::say_counts() {
	std::string synced;
	add_part(synced, m_counts.created, "new playlist", "new playlists");
	add_part(synced, m_counts.updated, "playlist changed", "playlists changed");
	add_part(synced, m_counts.renamed, "renamed", "renamed");
	add_part(synced, m_counts.deleted, "deleted", "deleted");
	add_part(synced, m_counts.adopted, "existing playlist taken over as a mirror", "existing playlists taken over as mirrors");
	add_part(synced, m_counts.repaired, "mirror kept under a new id from the leader", "mirrors kept under new ids from the leader");
	if (!synced.empty()) log::line("synced: " + synced);
	std::string kept;
	add_part(kept, m_counts.kept, "change of yours in a mirror", "changes of yours in mirrors");
	add_part(kept, m_counts.split, "local copy", "local copies");
	if (!kept.empty()) log::line("kept: " + kept);
	m_counts = SyncCounts();
}

Look Role::look(std::size_t index) {
	const LocalPlaylist info = m_side.describe(index);
	Look result;
	result.status = m_engine.status_of(index, info);
	if (info.tag) result.changes = count_changes(info.tag->local);
	result.reverting = info.tag && (info.tag->reset || (info.tag->refresh && info.tag->local.empty()));
	result.leader = m_follow.main_name.empty() ? m_follow.address : m_follow.main_name;
	result.problem = m_problem;
	return result;
}

template <typename Test>
std::vector<Id> Role::mirrors_among(const std::vector<std::size_t>& indices, Test test, std::string* names) {
	std::vector<Id> ids;
	const std::size_t count = m_side.count();
	for (const std::size_t index : indices) {
		if (index >= count) continue;
		const LocalPlaylist info = m_side.describe(index);
		if (!test(info)) continue;
		ids.push_back(info.tag->playlist_id);
		if (names) *names += (names->empty() ? "\"" : ", \"") + info.name + "\"";
	}
	return ids;
}

std::size_t Role::revert_to_leader(const std::vector<std::size_t>& indices) {
	std::string names;
	const std::vector<Id> ids = mirrors_among(indices, [this](const LocalPlaylist& info) { return m_engine.revertible(info); }, &names);
	std::size_t queued = 0;
	{
		const playlists::OwnChange guard;
		queued = m_engine.revert_to_leader(ids);
	}
	if (queued > 0) log::line("reverting " + names + " to the leader's " + (queued == 1 ? "playlist" : "playlists") + ", after a backup");
	after_decision();
	return queued;
}

std::size_t Role::detach(const std::vector<std::size_t>& indices) {
	const std::vector<Id> ids = mirrors_among(indices, [this](const LocalPlaylist& info) { return m_engine.is_mirror(info); });
	std::size_t detached = 0;
	{
		const playlists::OwnChange guard;
		detached = m_engine.detach(ids);
	}
	after_decision();
	return detached;
}

void Role::after_decision() {
	after_engine();
	sync_status::changed();
	m_stepper.wake();
}

void Role::edited(std::size_t index, EditBy by) {
	m_engine.playlist_edited(index, by);
	m_stepper.wake();
}

void Role::renamed(std::size_t index) {
	m_engine.playlist_renamed(index);
	m_stepper.wake();
}

void Role::removing(const bit_array& mask, std::size_t count) {
	std::vector<std::size_t> indices;
	for (std::size_t index = mask.find_first(true, 0, count); index < count; index = mask.find_next(true, index, count)) indices.push_back(index);
	m_engine.playlists_removing(indices);
	m_stepper.wake();
}

void Role::rearranged() {
	m_engine.playlists_changed();
	m_stepper.wake();
}

void Role::sync_now() {
	m_backoff = 0;
	m_slow_retry = false;
	m_identity_refusals = 0;
	m_problem.clear();
	m_problem_told.clear();
	const bool was_connected = m_stage == Stage::connected;
	m_client->disconnect();
	m_stage = Stage::idle;
	if (was_connected) m_engine.disconnected();
	m_engine.verify_all();
	m_stepper.wake();
	attempt();
}

std::string Role::leader_text() const {
	if (!m_follow.main_name.empty()) return "\"" + m_follow.main_name + "\"";
	return m_follow.address.empty() ? std::string("a leader") : m_follow.address;
}

std::string Role::status() const {
	const std::string last_try = m_problem.empty() ? std::string() : " The last try: " + m_problem + ".";
	switch (m_stage) {
	case Stage::idle: return m_problem;
	case Stage::resolving: return "Looking up " + m_trying + "." + last_try;
	case Stage::connecting: return "Connecting to " + m_trying + "." + last_try;
	case Stage::searching: return "Looking for " + leader_text() + " on the network." + last_try;
	case Stage::waiting: return "Not connected to " + leader_text() + ": " + m_problem + (m_problem == net::kNoAnswer ? " (if that PC is on, its firewall may be blocking foobar2000)" : "") + ". " + (m_slow_retry || m_follow.main_id.is_zero() ? "Trying again every 30 seconds." : "Trying again shortly.");
	case Stage::connected: break;
	}
	std::string text = "Connected to " + leader_text() + ".";
	if (!m_changed_once) return text;
	SYSTEMTIME now = {};
	GetLocalTime(&now);
	const bool today = now.wYear == m_last_change.wYear && now.wMonth == m_last_change.wMonth && now.wDay == m_last_change.wDay;
	char when[32] = {};
	if (today) sprintf_s(when, "at %02u:%02u", m_last_change.wHour, m_last_change.wMinute);
	else sprintf_s(when, "on %04u-%02u-%02u at %02u:%02u", m_last_change.wYear, m_last_change.wMonth, m_last_change.wDay, m_last_change.wHour, m_last_change.wMinute);
	return text + " Last change from it " + when + ".";
}

}

void start() {
	if (g_role || !runtime::running()) return;
	tag_loader::start();
	g_role = std::make_unique<Role>();
}

void stop() {
	g_role.reset();
	tag_loader::stop();
}

bool running() {
	return g_role != nullptr;
}

std::string status_text() {
	if (!g_role) return std::string();
	std::string text = g_role->status();
	FollowerEngine& engine = g_role->engine();
	if (engine.waiting_for_first_backup()) {
		text = (engine.backup_failing() ? std::string("The backup of this PC's playlists could not be saved, so nothing is changed here yet. It is tried again every few minutes; the console has the reason. ") : std::string("Saving a backup of this PC's playlists before anything is changed. ")) + text;
	} else if (engine.backup_failing()) {
		text += " A backup could not be saved, so playlists to be deleted or taken over are left as they are for now (the console has the reason).";
	}
	text += " Playlists mirrored: " + std::to_string(engine.mirror_count()) + ".";
	if (const std::size_t waiting = g_role->decisions_waiting()) text += " Waiting for your decision: " + std::to_string(waiting) + ".";
	if (const std::size_t answers = engine.answers_waiting()) text += " " + counted(answers, "answer of yours is", "answers of yours are") + " carried out once the leader is connected.";
	const std::vector<std::string> left = engine.left_alone();
	if (!left.empty()) {
		text += " Left alone until Sync now, because something keeps changing " + std::string(left.size() == 1 ? "it" : "them") + ":";
		for (std::size_t i = 0; i < left.size() && i < kNamesShown; ++i) text += (i == 0 ? " \"" : ", \"") + left[i] + "\"";
		if (left.size() > kNamesShown) text += " and " + std::to_string(left.size() - kNamesShown) + " more";
		text += ".";
	}
	return text;
}

void sync_now() {
	if (g_role) g_role->sync_now();
}

std::size_t decisions_waiting() {
	return g_role ? g_role->decisions_waiting() : 0;
}

std::vector<Clash> clashes() {
	return g_role ? g_role->engine().clashes() : std::vector<Clash>();
}

std::vector<PendingDeletion> pending_deletions() {
	return g_role ? g_role->engine().pending_deletions() : std::vector<PendingDeletion>();
}

std::vector<NotWanted> not_wanted() {
	return g_role ? g_role->engine().not_wanted_now() : std::vector<NotWanted>();
}

void compare_waiting(bool wanted) {
	if (!g_role || g_role->engine().comparing() == wanted) return;
	g_role->engine().compare_waiting(wanted);
	g_role->after_decision();
}

std::optional<std::size_t> row_of_waiting(const Id& id) {
	return g_role ? g_role->engine().row_of_waiting(id) : std::nullopt;
}

void resolve_clashes(const std::vector<Id>& ids, ClashChoice choice) {
	if (!g_role) return;
	{
		const playlists::OwnChange guard;
		for (const Id& id : ids) g_role->engine().resolve_clash(id, choice);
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

void mirror_again(const std::vector<Id>& ids) {
	if (!g_role) return;
	for (const Id& id : ids) g_role->engine().mirror_again(id);
	g_role->after_decision();
}

std::size_t own_orders() {
	return g_role ? g_role->engine().own_orders() : 0;
}

std::size_t use_leader_order() {
	if (!g_role) return 0;
	std::size_t changed = 0;
	{
		const playlists::OwnChange guard;
		changed = g_role->engine().use_leader_order();
	}
	if (changed > 0) log::line("putting " + counted(changed, "mirror", "mirrors") + " back in the leader's order");
	g_role->after_decision();
	return changed;
}

std::size_t make_exact_copies() {
	if (!g_role) return 0;
	std::size_t queued = 0;
	{
		const playlists::OwnChange guard;
		queued = g_role->engine().make_exact_copies();
	}
	if (queued > 0) log::line("making " + counted(queued, "mirror an exact copy", "mirrors exact copies") + " of the leader's playlists again, after a backup");
	g_role->after_decision();
	return queued;
}

bool can_revert(std::size_t index) {
	return g_role && g_role->can_revert(index);
}

std::size_t revert_to_leader(const std::vector<std::size_t>& indices) {
	return g_role ? g_role->revert_to_leader(indices) : 0;
}

bool is_mirror(std::size_t index) {
	return g_role && g_role->is_mirror(index);
}

std::size_t detach(const std::vector<std::size_t>& indices) {
	return g_role ? g_role->detach(indices) : 0;
}

std::optional<Look> look(std::size_t index) {
	if (!g_role) return std::nullopt;
	return g_role->look(index);
}

}
