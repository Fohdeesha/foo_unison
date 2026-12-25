#include "test.h"

#include "fakes.h"
#include "host/platform_win.h"
#include "support.h"

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <functional>
#include <iterator>
#include <map>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <vector>

using namespace unison;
using fakes::LocalList;
using fakes::World;

namespace {

constexpr int kHistories = 400;

enum class Kind : int { leader_add, leader_remove, leader_move, leader_rename, person_add, person_remove, person_put_back, person_move, person_undo, person_redo, line_down, line_up, settle, restart, revert, leaders_order, trouble, count };

struct Op {
	int kind = 0;
	std::uint32_t a = 0;
	std::uint32_t b = 0;
	int turns = 0;
	bool timer = false;
};

struct Outcome {
	std::string failure;
	std::vector<std::string> story;
	int checks = 0;
	int equal_but_edited = 0;
};

Entry track(const std::string& name) {
	return Entry{"file://D:\\Random\\" + name + ".flac", 0};
}

std::string short_name(const Entry& entry) {
	const std::size_t start = entry.path.rfind('\\') + 1;
	return entry.path.substr(start, entry.path.size() - start - 5);
}

std::string spelled(const std::vector<Entry>& entries) {
	std::string text;
	for (const Entry& entry : entries) text += (text.empty() ? "" : " ") + short_name(entry);
	return text;
}

void new_engine(World& world) {
	const std::vector<NotWanted> kept = world.follower_engine.not_wanted();
	world.main_session.reset();
	world.follower_session.reset();
	world.follower_side.prepared.clear();
	std::destroy_at(&world.follower_engine);
	std::construct_at(&world.follower_engine, world.platform, world.follower_side);
	world.follower_engine.configure(world.settings, kept);
	world.follower_engine.verify_all();
}

void settle_all(World& world) {
	for (int round = 0; round < 4; ++round) {
		world.settle();
		world.follower_engine.retry_timer_fired();
	}
	world.settle();
}

const char* refuse_for_a_while(World& world, const Op& op) {
	const char* const words[] = {"making", "copying", "renaming", "removing", "replacing", "half of a replacement", "marking", "saving a backup", "throws while making A"};
	const std::uint32_t kind = op.a % static_cast<std::uint32_t>(std::size(words));
	fakes::FollowerSide& side = world.follower_side;
	const auto set = [&side, kind](bool on) {
		side.refuse_create = on && kind == 0;
		side.refuse_copy = on && kind == 1;
		side.refuse_rename = on && kind == 2;
		side.refuse_remove = on && kind == 3;
		side.refuse_replace = on && kind == 4;
		side.break_replace = on && kind == 5;
		side.refuse_tag = on && kind == 6;
		side.fail_backups = on && kind == 7;
		side.throw_on_create = on && kind == 8 ? "A" : "";
	};
	world.catch_step_errors = true;
	set(true);
	const int turns = static_cast<int>(op.b % 60);
	for (int i = 0; i < turns; ++i) world.turn();
	set(false);
	return words[kind];
}

class Player {
public:
	explicit Player(bool moves) : m_moves(moves) {
		m_world.settings.rules = LocalRules{true, true, true};
		m_world.reconfigure();
		std::vector<Entry> first;
		for (int i = 0; i < 6; ++i) first.push_back(track("L" + std::to_string(++m_serial)));
		m_world.main_add("Rock", first);
		for (const char* name : {"Jazz", "Pop", "Folk", "Soul", "Funk"}) m_world.main_add(name, {track(name)});
		m_world.connect();
		settle_all(m_world);
		m_id = *m_world.main_side.playlists.front().id;
	}

	Outcome play(const std::vector<Op>& ops) {
		tell("start");
		for (const Op& op : ops) {
			if (!m_out.failure.empty()) return m_out;
			act(op);
			for (int i = 0; i < op.turns; ++i) m_world.turn();
			if (op.timer) m_world.follower_engine.edit_timer_fired();
		}
		if (!m_out.failure.empty()) return m_out;
		if (!m_online) {
			m_world.connect();
			m_online = true;
		}
		settle_and_check("end");
		return m_out;
	}

private:
	fakes::MainList& leader() { return m_world.main_side.playlists.front(); }

	LocalList* here() {
		for (LocalList& local : m_world.follower_side.playlists) {
			if (local.tag && local.tag->main_id == m_world.settings.main_id && local.tag->playlist_id == m_id) return &local;
		}
		return nullptr;
	}

	void tell(const std::string& what) {
		const LocalList* mine = here();
		std::string line = what;
		line.resize((std::max)(line.size(), std::size_t{34}), ' ');
		m_out.story.push_back(line + "leader: " + spelled(leader().entries) + " | here: " + (mine ? spelled(mine->entries) : std::string("(no mirror)")));
	}

	void fail(const std::string& what) {
		if (!m_out.failure.empty()) return;
		m_out.failure = what;
		tell("FAILED " + what);
		const LocalList* mine = here();
		if (mine) {
			std::string record = std::string("own order ") + (mine->tag->local.own_order ? "yes" : "no") + ", kept out " + std::to_string(mine->tag->local.kept_out.size()) + ", kept in " + std::to_string(mine->tag->local.kept_in.size());
			record += mine->tag->needs_content ? ", needs content" : "";
			record += mine->tag->split_hash ? ", split" : "";
			record += mine->tag->refresh ? ", refresh" : "";
			m_out.story.push_back("record: " + record);
		}
		const std::size_t from = m_world.log.size() > 8 ? m_world.log.size() - 8 : 0;
		for (std::size_t i = from; i < m_world.log.size(); ++i) m_out.story.push_back("log: " + m_world.log[i]);
	}

	void leader_changed() { m_world.main_engine.content_changed(m_id); }

	bool ready_for_an_edit() {
		if (m_fresh) {
			settle_and_check("settle before an edit");
			if (!m_out.failure.empty()) return false;
		}
		if (here()) return true;
		fail("the mirror is gone");
		return false;
	}

	struct Wishes {
		bool moved = false;
		std::set<std::string> removed;
		std::set<std::string> added;
		std::set<std::string> either;
	};

	struct Snapshot {
		std::vector<Entry> entries;
		Wishes wishes;
	};

	void put(std::vector<Entry> now, EditBy by) {
		here()->entries = std::move(now);
		here()->can_redo = !m_redo.empty();
		m_world.follower_engine.playlist_edited(*m_world.follower_side.index_of(here()->name), by);
		m_world.turn();
		m_dirty = true;
	}

	void person_has(std::vector<Entry> now, const Wishes& before, const std::string& what) {
		m_undo.push_back(Snapshot{here()->entries, before});
		m_redo.clear();
		put(std::move(now), EditBy::hand);
		tell(what);
	}

	void go_back(std::vector<Snapshot>& from, std::vector<Snapshot>& to, const std::string& what) {
		if (from.empty() || !ready_for_an_edit()) return;
		const Snapshot wanted = from.back();
		const bool either_way = &from == &m_redo && from.size() > 1 && !to.empty() && to.back().entries == wanted.entries;
		if (either_way) return;
		from.pop_back();
		if (wanted.entries == here()->entries) return;
		to.push_back(Snapshot{here()->entries, m_wishes});
		m_wishes = wanted.wishes;
		put(wanted.entries, EditBy::undo_or_redo);
		tell(what);
	}

	void act(const Op& op) {
		std::vector<Entry>& on_leader = leader().entries;
		const auto size = static_cast<std::uint32_t>(on_leader.size());
		const Kind kind = static_cast<Kind>(op.kind);
		switch (kind) {
		case Kind::leader_add:
			on_leader.insert(on_leader.begin() + op.a % (size + 1), track("L" + std::to_string(++m_serial)));
			leader_changed();
			tell("leader adds");
			break;
		case Kind::leader_remove:
			if (size == 0) return;
			on_leader.erase(on_leader.begin() + op.a % size);
			leader_changed();
			tell("leader removes");
			break;
		case Kind::leader_move: {
			if (size < 2) return;
			const Entry moved = on_leader[op.a % size];
			if (op.a % size == op.b % size) return;
			on_leader.erase(on_leader.begin() + op.a % size);
			on_leader.insert(on_leader.begin() + op.b % size, moved);
			leader_changed();
			tell("leader moves " + short_name(moved));
			break;
		}
		case Kind::leader_rename:
			leader().name = "Rock " + std::to_string(++m_serial);
			m_world.main_engine.rescan();
			tell("leader renames");
			break;
		case Kind::person_add: {
			if (!ready_for_an_edit()) return;
			std::vector<Entry> now = here()->entries;
			const Wishes before = m_wishes;
			const Entry mine = track("M" + std::to_string(++m_serial));
			now.insert(now.begin() + op.a % static_cast<std::uint32_t>(now.size() + 1), mine);
			m_wishes.added.insert(mine.path);
			person_has(std::move(now), before, "person adds " + short_name(mine));
			break;
		}
		case Kind::person_remove: {
			if (!ready_for_an_edit()) return;
			std::vector<Entry> now = here()->entries;
			if (now.empty()) return;
			const Wishes before = m_wishes;
			const Entry gone = now[op.a % now.size()];
			now.erase(now.begin() + op.a % static_cast<std::uint32_t>(now.size()));
			if (m_wishes.added.erase(gone.path) == 0) m_wishes.removed.insert(gone.path);
			m_wishes.either.erase(gone.path);
			person_has(std::move(now), before, "person removes " + short_name(gone));
			break;
		}
		case Kind::person_put_back: {
			if (!ready_for_an_edit() || m_wishes.removed.empty()) return;
			auto chosen = m_wishes.removed.begin();
			std::advance(chosen, static_cast<std::ptrdiff_t>(op.a % m_wishes.removed.size()));
			const Entry back{*chosen, 0};
			std::vector<Entry> now = here()->entries;
			std::uint32_t at = op.b % static_cast<std::uint32_t>(now.size() + 1);
			bool moved = false;
			if (!m_moves) {
				settle_and_check("settle before putting back");
				if (!m_out.failure.empty() || !here() || !m_online) return;
				now = here()->entries;
				const auto place = std::find(on_leader.begin(), on_leader.end(), back);
				if (place == on_leader.end()) return;
				at = 0;
				for (auto before = place; before != on_leader.begin();) {
					--before;
					const auto shown = std::find(now.begin(), now.end(), *before);
					if (shown == now.end()) continue;
					at = static_cast<std::uint32_t>(shown - now.begin()) + 1;
					break;
				}
			} else {
				moved = true;
			}
			const Wishes before = m_wishes;
			m_wishes.moved = m_wishes.moved || moved;
			if (std::find(on_leader.begin(), on_leader.end(), back) == on_leader.end()) m_wishes.either.insert(back.path);
			m_wishes.removed.erase(back.path);
			now.insert(now.begin() + at, back);
			person_has(std::move(now), before, "person puts back " + short_name(back));
			if (!moved) settle_and_check("settle after putting back");
			break;
		}
		case Kind::person_move: {
			if (!m_moves || !ready_for_an_edit()) return;
			std::vector<Entry> now = here()->entries;
			if (now.size() < 2) return;
			const auto many = static_cast<std::uint32_t>(now.size());
			const Wishes before = m_wishes;
			const Entry moved = now[op.a % many];
			now.erase(now.begin() + op.a % many);
			now.insert(now.begin() + op.b % many, moved);
			m_wishes.moved = true;
			person_has(std::move(now), before, "person moves " + short_name(moved));
			break;
		}
		case Kind::person_undo: go_back(m_undo, m_redo, "person undoes"); break;
		case Kind::person_redo: go_back(m_redo, m_undo, "person redoes"); break;
		case Kind::line_down:
			if (!m_online) return;
			m_world.disconnect();
			m_online = false;
			tell("connection lost");
			break;
		case Kind::line_up:
			if (m_online) return;
			m_world.connect();
			m_online = true;
			tell("connected again");
			break;
		case Kind::settle: settle_and_check("settle"); break;
		case Kind::restart:
			if (m_dirty) settle_and_check("settle before a restart");
			if (!m_out.failure.empty()) return;
			new_engine(m_world);
			m_world.connect();
			m_online = true;
			m_fresh = true;
			m_undo.clear();
			m_redo.clear();
			tell("follower starts again");
			break;
		case Kind::revert:
		case Kind::leaders_order:
			if (!m_online) return;
			settle_and_check("settle before a button");
			if (!m_out.failure.empty()) return;
			if (kind == Kind::revert) {
				m_world.follower_engine.revert_to_leader({m_id});
				m_wishes = Wishes();
			} else {
				m_world.follower_engine.use_leader_order();
			}
			m_wishes.moved = false;
			settle_and_check(kind == Kind::revert ? "revert to leader" : "use the leader's order");
			break;
		case Kind::trouble:
			if (m_dirty) settle_and_check("settle before trouble");
			if (!m_out.failure.empty()) return;
			tell(std::string("refused for a while: ") + refuse_for_a_while(m_world, op));
			settle_and_check("settle after trouble");
			break;
		case Kind::count: break;
		}
	}

	void settle_and_check(const std::string& what) {
		settle_all(m_world);
		m_dirty = false;
		m_fresh = false;
		tell(what);
		if (m_online) check();
	}

	void check() {
		++m_out.checks;
		const LocalList* mine = here();
		if (!m_world.follower_side.violations.empty()) return fail("rule broken: " + m_world.follower_side.violations.front());
		if (!mine) return fail("the mirror is gone");
		if (m_world.follower_side.copies != 0) return fail("a copy was split off");
		if (mine->name != leader().name) return fail("the name differs");
		if (!m_world.follower_engine.settled()) return fail("the engine did not settle");
		std::set<std::string> wanted;
		for (const Entry& entry : leader().entries) {
			if (m_wishes.removed.count(entry.path) == 0) wanted.insert(entry.path);
		}
		wanted.insert(m_wishes.added.begin(), m_wishes.added.end());
		std::set<std::string> shown;
		for (const Entry& entry : mine->entries) shown.insert(entry.path);
		if (shown.size() != mine->entries.size()) return fail("a track is there twice");
		for (const std::string& path : wanted) {
			if (shown.count(path) == 0 && m_wishes.either.count(path) == 0) return fail(m_wishes.added.count(path) ? "a track of the person's is missing" : "a track of the leader's is missing");
		}
		for (const std::string& path : shown) {
			if (wanted.count(path) == 0 && m_wishes.either.count(path) == 0) return fail(m_wishes.removed.count(path) ? "a removed track is back" : "a track nobody wants is there");
		}
		if (!m_wishes.moved) {
			std::vector<std::string> leaders;
			for (const Entry& entry : leader().entries) {
				if (shown.count(entry.path) != 0 && m_wishes.either.count(entry.path) == 0 && m_wishes.added.count(entry.path) == 0) leaders.push_back(entry.path);
			}
			std::vector<std::string> ours;
			for (const Entry& entry : mine->entries) {
				if (m_wishes.either.count(entry.path) == 0 && m_wishes.added.count(entry.path) == 0) ours.push_back(entry.path);
			}
			if (leaders != ours) return fail("the leader's order is not followed although nothing was moved here");
			if (mine->tag->local.own_order) return fail("marked as moved although nothing was moved here");
		}
		const auto index = m_world.follower_side.index_of(mine->name);
		if (!index) return fail("the mirror has no place");
		const MirrorStatus status = m_world.follower_engine.status_of(*index, m_world.follower_side.describe(*index));
		const bool equal = mine->entries == leader().entries;
		if (!equal && status == MirrorStatus::synced) return fail("says synced and is not");
		if (equal && status == MirrorStatus::edited) ++m_out.equal_but_edited;
	}

	World m_world;
	bool m_moves;
	Outcome m_out;
	Id m_id;
	int m_serial = 0;
	bool m_online = true;
	bool m_dirty = false;
	bool m_fresh = false;
	Wishes m_wishes;
	std::vector<Snapshot> m_undo;
	std::vector<Snapshot> m_redo;
};

std::vector<Op> random_ops(std::uint64_t seed, bool trouble) {
	support::Random random(seed * 6151);
	std::vector<Op> ops;
	const Kind often[] = {Kind::leader_add, Kind::leader_add, Kind::leader_remove, Kind::leader_move, Kind::person_add, Kind::person_add, Kind::person_remove, Kind::person_remove, Kind::person_put_back, Kind::person_move, Kind::person_undo, Kind::person_undo, Kind::person_redo, Kind::settle, Kind::leader_rename, Kind::line_down, Kind::line_up, Kind::line_up, Kind::restart, Kind::revert, Kind::leaders_order};
	for (int i = 0; i < 40; ++i) {
		Kind kind = often[random.below(static_cast<std::uint32_t>(std::size(often)))];
		if ((kind == Kind::revert || kind == Kind::leaders_order || kind == Kind::restart) && random.below(3) != 0) kind = Kind::person_remove;
		if (trouble && random.below(6) == 0) kind = random.below(2) == 0 ? Kind::trouble : Kind::leader_add;
		Op op;
		op.kind = static_cast<int>(kind);
		op.a = random.below(1000);
		op.b = random.below(1000);
		op.turns = static_cast<int>(random.below(14));
		op.timer = random.below(3) == 0;
		ops.push_back(op);
	}
	return ops;
}

enum class Act : int { leader_new, leader_delete, leader_rename, leader_swap, leader_edit, leader_copy, own_new, own_delete, own_rename, own_edit, mirror_delete, mirror_rename, answer, again, leader_ignores, follower_ignores, line_down, line_up, settle, restart, detach, keep_them, delete_them, restore, mirror_copy, mirror_edit, own_move, revert, rules, trouble, ids_lost, count };

class NamesPlayer {
public:
	NamesPlayer() {
		m_world.settings.rules = LocalRules{true, true, true};
		m_world.reconfigure();
		m_world.approve_deletions = false;
		m_world.engine_clock_step = 660000;
		m_world.main_add("A", {track("C1"), track("C2")});
		m_world.main_add("B", {track("L1")});
		m_world.main_add("C", {track("L2"), track("L3")});
		m_world.connect();
		settle_all(m_world);
	}

	Outcome play(const std::vector<Op>& ops) {
		tell("start");
		for (const Op& op : ops) {
			if (!m_out.failure.empty()) return m_out;
			act(op);
			for (int i = 0; i < op.turns; ++i) m_world.turn();
		}
		if (!m_out.failure.empty()) return m_out;
		if (!m_online) {
			m_world.connect();
			m_online = true;
		}
		settle_and_check("end");
		return m_out;
	}

private:
	void new_leader_engine() {
		std::vector<std::string> names = m_base;
		names.insert(names.end(), m_leader_ignores.begin(), m_leader_ignores.end());
		m_world.disconnect();
		std::destroy_at(&m_world.main_engine);
		std::construct_at(&m_world.main_engine, m_world.platform, m_world.main_side);
		m_world.main_engine.configure(names);
		if (m_online) m_world.connect();
	}

	static std::string pool(std::uint32_t number) { return std::string(1, static_cast<char>('A' + number % 4)); }

	static std::string id_text(const std::optional<Id>& id) { return id ? to_hex(id->view()).substr(0, 4) : std::string("-"); }

	std::vector<Entry> content(std::uint32_t kind, bool own) {
		if (kind % 5 == 0) return {};
		if (kind % 5 == 1) return {track("C1"), track("C2")};
		if (kind % 5 == 2) return {track("C3")};
		const Entry fresh = track((own ? "O" : "L") + std::to_string(++m_serial));
		if (own) m_precious.insert(fresh.path);
		return {track("C1"), fresh};
	}

	bool is_mirror(const LocalList& list) const { return list.tag && list.tag->main_id == m_world.settings.main_id; }

	std::optional<std::size_t> pick(bool mirrors, std::uint32_t number) const {
		std::vector<std::size_t> found;
		for (std::size_t i = 0; i < m_world.follower_side.playlists.size(); ++i) {
			if (is_mirror(m_world.follower_side.playlists[i]) == mirrors) found.push_back(i);
		}
		if (found.empty()) return std::nullopt;
		return found[number % found.size()];
	}

	void tell(const std::string& what) {
		std::string line = what;
		line.resize((std::max)(line.size(), std::size_t{44}), ' ');
		line += "leader:";
		for (const fakes::MainList& list : m_world.main_side.playlists) line += " " + list.name + "/" + id_text(list.id) + "(" + spelled(list.entries) + ")";
		line += " | here:";
		for (const LocalList& list : m_world.follower_side.playlists) line += " " + list.name + (is_mirror(list) ? "/" + id_text(list.tag->playlist_id) : std::string("/own")) + "(" + spelled(list.entries) + ")";
		if (!m_world.follower_engine.clashes().empty()) {
			line += " | asks:";
			for (const Clash& clash : m_world.follower_engine.clashes()) line += " " + clash.name + "/" + id_text(clash.id);
		}
		if (!m_world.follower_engine.pending_deletions().empty()) {
			line += " | delete?:";
			for (const PendingDeletion& item : m_world.follower_engine.pending_deletions()) line += " " + item.name + "/" + id_text(item.id);
		}
		if (!m_world.follower_engine.not_wanted().empty()) {
			line += " | not wanted:";
			for (const NotWanted& item : m_world.follower_engine.not_wanted()) line += " " + item.name + "/" + id_text(item.id);
		}
		m_out.story.push_back(line);
	}

	void fail(const std::string& what) {
		if (!m_out.failure.empty()) return;
		m_out.failure = what;
		tell("FAILED");
		const std::size_t from = m_world.log.size() > 8 ? m_world.log.size() - 8 : 0;
		for (std::size_t i = from; i < m_world.log.size(); ++i) m_out.story.push_back("log: " + m_world.log[i]);
	}

	void act(const Op& op) {
		auto& lists = m_world.main_side.playlists;
		auto& locals = m_world.follower_side.playlists;
		const std::size_t at = lists.empty() ? 0 : op.a % lists.size();
		switch (static_cast<Act>(op.kind)) {
		case Act::leader_new:
			if (lists.size() > 6) return;
			m_world.main_add(pool(op.a), content(op.b, false));
			tell("leader makes " + pool(op.a));
			break;
		case Act::leader_delete:
			if (lists.empty()) return;
			lists.erase(lists.begin() + static_cast<std::ptrdiff_t>(at));
			m_world.main_engine.rescan();
			tell("leader deletes number " + std::to_string(at + 1));
			break;
		case Act::leader_rename:
			if (lists.empty()) return;
			lists[at].name = pool(op.b);
			m_world.main_engine.rescan();
			tell("leader renames number " + std::to_string(at + 1) + " to " + pool(op.b));
			break;
		case Act::leader_swap:
			if (lists.size() < 2) return;
			std::swap(lists[at], lists[op.b % lists.size()]);
			m_world.main_engine.rescan();
			tell("leader reorders its playlists");
			break;
		case Act::leader_edit:
			if (lists.empty()) return;
			lists[at].entries.push_back(track("L" + std::to_string(++m_serial)));
			if (lists[at].id) m_world.main_engine.content_changed(*lists[at].id);
			else m_world.main_engine.rescan();
			tell("leader adds a track to number " + std::to_string(at + 1));
			break;
		case Act::leader_copy: {
			if (lists.empty() || lists.size() > 6) return;
			const fakes::MainList copy = lists[at];
			lists.insert(lists.begin() + static_cast<std::ptrdiff_t>(op.b % (lists.size() + 1)), copy);
			m_world.main_engine.rescan();
			tell("leader duplicates number " + std::to_string(at + 1));
			break;
		}
		case Act::own_new: {
			if (locals.size() > 14) return;
			LocalList list;
			list.name = pool(op.a);
			list.entries = content(op.b, true);
			locals.push_back(list);
			m_world.follower_engine.playlists_changed();
			tell("person makes " + list.name);
			break;
		}
		case Act::own_delete: {
			const auto index = pick(false, op.a);
			if (!index) return;
			for (const Entry& entry : locals[*index].entries) m_precious.erase(entry.path);
			tell("person deletes the own " + locals[*index].name + " next");
			m_world.follower_engine.playlists_removing({*index});
			locals.erase(locals.begin() + static_cast<std::ptrdiff_t>(*index));
			m_world.follower_engine.playlists_changed();
			break;
		}
		case Act::own_rename: {
			const auto index = pick(false, op.a);
			if (!index) return;
			const std::string old = locals[*index].name;
			locals[*index].name = pool(op.b);
			m_world.follower_engine.playlist_renamed(*index);
			tell("person renames the own " + old + " to " + pool(op.b));
			break;
		}
		case Act::own_edit: {
			const auto index = pick(false, op.a);
			if (!index) return;
			const Entry fresh = track("O" + std::to_string(++m_serial));
			m_precious.insert(fresh.path);
			locals[*index].entries.push_back(fresh);
			m_world.follower_engine.playlist_edited(*index);
			tell("person adds a track to the own " + locals[*index].name);
			break;
		}
		case Act::mirror_delete: {
			const auto index = pick(true, op.a);
			if (!index) return;
			const LocalList gone = locals[*index];
			if (std::count_if(locals.begin(), locals.end(), [this, &gone](const LocalList& local) { return is_mirror(local) && local.tag->playlist_id == gone.tag->playlist_id; }) != 1) return;
			for (const Entry& entry : gone.entries) m_precious.erase(entry.path);
			m_refused.insert(gone.tag->playlist_id);
			m_world.follower_engine.playlists_removing({*index});
			locals.erase(locals.begin() + static_cast<std::ptrdiff_t>(*index));
			m_world.follower_engine.playlists_changed();
			tell("person deletes the mirror " + gone.name + "/" + id_text(gone.tag->playlist_id));
			break;
		}
		case Act::mirror_rename: {
			const auto index = pick(true, op.a);
			if (!index) return;
			const std::string old = locals[*index].name;
			locals[*index].name = pool(op.b);
			m_world.follower_engine.playlist_renamed(*index);
			tell("person renames the mirror " + old + " to " + pool(op.b));
			break;
		}
		case Act::leader_ignores: {
			const std::string name = pool(op.a);
			if (m_leader_ignores.erase(name) == 0) m_leader_ignores.insert(name);
			new_leader_engine();
			tell("leader's never-sync list: " + name + (m_leader_ignores.count(name) ? " on" : " off"));
			break;
		}
		case Act::follower_ignores: {
			const std::string name = pool(op.a);
			if (m_follower_ignores.erase(name) == 0) m_follower_ignores.insert(name);
			m_world.settings.ignore_names = m_base;
			m_world.settings.ignore_names.insert(m_world.settings.ignore_names.end(), m_follower_ignores.begin(), m_follower_ignores.end());
			start_again();
			if (m_online) m_world.connect();
			tell("follower's never-sync list: " + name + (m_follower_ignores.count(name) ? " on" : " off"));
			break;
		}
		case Act::answer: {
			const auto& clashes = m_world.follower_engine.clashes();
			if (clashes.empty()) return;
			const Clash clash = clashes[op.a % clashes.size()];
			const ClashChoice choices[] = {ClashChoice::keep_mine, ClashChoice::replace_mine, ClashChoice::do_not_mirror};
			const char* const words[] = {"keep mine", "replace mine", "do not mirror"};
			const std::uint32_t chosen = op.b % 3;
			m_world.follower_side.allow_user_playlist_changes = true;
			const bool taken = m_world.follower_engine.resolve_clash(clash.id, choices[chosen]);
			m_world.follower_side.allow_user_playlist_changes = false;
			if (taken && choices[chosen] == ClashChoice::do_not_mirror) m_refused.insert(clash.id);
			tell("person answers " + clash.name + "/" + id_text(clash.id) + ": " + words[chosen] + (taken ? "" : " (not taken)"));
			break;
		}
		case Act::again: {
			const auto& skipped = m_world.follower_engine.not_wanted();
			if (skipped.empty()) return;
			const NotWanted item = skipped[op.a % skipped.size()];
			m_refused.erase(item.id);
			m_world.follower_engine.mirror_again(item.id);
			tell("person asks for " + item.name + "/" + id_text(item.id) + " again");
			break;
		}
		case Act::line_down:
			if (!m_online) return;
			m_world.disconnect();
			m_online = false;
			tell("connection lost");
			break;
		case Act::line_up:
			if (m_online) return;
			m_world.connect();
			m_online = true;
			tell("connected again");
			break;
		case Act::settle: settle_and_check("settle"); break;
		case Act::restart:
			start_again();
			m_online = op.b % 2 == 0;
			if (m_online) m_world.connect();
			tell("follower starts again");
			break;
		case Act::detach: {
			const auto index = pick(true, op.a);
			if (!index) return;
			const Id id = locals[*index].tag->playlist_id;
			if (std::count_if(locals.begin(), locals.end(), [this, &id](const LocalList& local) { return is_mirror(local) && local.tag->playlist_id == id; }) != 1) return;
			const auto& waiting = m_world.follower_engine.pending_deletions();
			const bool asked = std::any_of(waiting.begin(), waiting.end(), [&id](const PendingDeletion& item) { return item.id == id; });
			const std::vector<Entry> before = locals[*index].entries;
			const std::size_t count = locals.size();
			if (m_world.follower_engine.detach({id}) == 0) {
				tell("person detaches " + locals[*index].name + "/" + id_text(id) + " (not taken)");
				return;
			}
			if (locals.size() != count || locals[*index].entries != before) return fail("detaching changed something");
			if (!asked) m_refused.insert(id);
			for (const Entry& entry : before) m_precious.insert(entry.path);
			tell("person detaches " + locals[*index].name + "/" + id_text(id));
			break;
		}
		case Act::keep_them:
		case Act::delete_them: {
			if (m_world.follower_engine.pending_deletions().empty()) return;
			const bool keep = static_cast<Act>(op.kind) == Act::keep_them;
			std::vector<Id> ids;
			for (const PendingDeletion& item : m_world.follower_engine.pending_deletions()) ids.push_back(item.id);
			for (const LocalList& local : locals) {
				if (!is_mirror(local) || std::find(ids.begin(), ids.end(), local.tag->playlist_id) == ids.end()) continue;
				const bool there = std::any_of(lists.begin(), lists.end(), [&local](const fakes::MainList& list) { return list.id && *list.id == local.tag->playlist_id; });
				if (keep && !there) {
					for (const Entry& entry : local.entries) m_precious.insert(entry.path);
				}
			}
			m_world.answer_deletions(!keep);
			tell(keep ? "person answers keep them" : "person answers delete them");
			break;
		}
		case Act::restore: {
			if (m_world.follower_side.recycler.empty()) return;
			const std::size_t which = op.a % m_world.follower_side.recycler.size();
			std::swap(m_world.follower_side.recycler[which], m_world.follower_side.recycler.back());
			const LocalList back = m_world.follower_side.recycler.back().playlist;
			if (!back.made_by_user && !back.ever_tagged) return;
			if (back.tag) m_refused.erase(back.tag->playlist_id);
			m_world.user_restore();
			tell("person restores " + back.name + (back.tag ? "/" + id_text(back.tag->playlist_id) : std::string("/own")));
			break;
		}
		case Act::mirror_copy: {
			const auto index = pick(true, op.a);
			if (!index || locals.size() > 14) return;
			const LocalList copy = locals[*index];
			locals.insert(locals.begin() + static_cast<std::ptrdiff_t>(op.b % (locals.size() + 1)), copy);
			m_world.follower_engine.playlists_changed();
			tell("another component duplicates the mirror " + copy.name + "/" + id_text(copy.tag->playlist_id));
			break;
		}
		case Act::mirror_edit: {
			const auto index = pick(true, op.a);
			if (!index) return;
			const Entry fresh = track("P" + std::to_string(++m_serial));
			m_precious.insert(fresh.path);
			std::vector<Entry>& entries = locals[*index].entries;
			if (op.b % 3 == 0 && !entries.empty() && m_precious.count(entries.front().path) == 0) entries.erase(entries.begin());
			entries.push_back(fresh);
			m_mirrors_edited = true;
			m_world.follower_engine.playlist_edited(*index);
			tell("person adds a track to the mirror " + locals[*index].name);
			break;
		}
		case Act::own_move: {
			if (locals.size() < 2) return;
			m_world.user_move(op.a % locals.size(), op.b % locals.size());
			tell("person rearranges the list");
			break;
		}
		case Act::rules: {
			m_world.settings.rules = LocalRules{(op.a & 1) != 0, (op.a & 2) != 0, (op.a & 4) != 0};
			start_again();
			if (m_online) m_world.connect();
			tell("mirror options changed");
			break;
		}
		case Act::revert: {
			const auto index = pick(true, op.a);
			if (!index) return;
			m_world.follower_engine.revert_to_leader({locals[*index].tag->playlist_id});
			tell("person reverts " + locals[*index].name);
			break;
		}
		case Act::ids_lost:
			for (fakes::MainList& list : lists) list.id.reset();
			new_leader_engine();
			m_refused.clear();
			tell("the leader starts again without its ids");
			break;
		case Act::trouble: tell(std::string("refused for a while: ") + refuse_for_a_while(m_world, op)); break;
		case Act::count: break;
		}
	}

	void start_again() {
		if (m_world.follower_engine.take_question_changed()) m_question = m_world.follower_engine.pending_deletions();
		const std::vector<Answer> given = m_world.follower_engine.answers();
		new_engine(m_world);
		m_world.follower_engine.open_question(m_question);
		m_world.follower_engine.open_answers(given);
	}

	void settle_and_check(const std::string& what) {
		settle_all(m_world);
		tell(what);
		if (m_online) check();
	}

	bool changed_here(const LocalList& local) const {
		return local.tag && !local.tag->local.empty();
	}

	void check() {
		++m_out.checks;
		if (m_mirrors_edited) std::erase_if(m_world.follower_side.violations, [](const std::string& text) { return text.rfind("changed the mirror", 0) == 0; });
		if (!m_world.follower_side.violations.empty()) return fail("rule broken: " + m_world.follower_side.violations.front().substr(0, 60));
		const auto& waiting = m_world.follower_engine.pending_deletions();
		for (const PendingDeletion& item : waiting) {
			const bool there = std::any_of(m_world.follower_side.playlists.begin(), m_world.follower_side.playlists.end(), [this, &item](const LocalList& local) { return is_mirror(local) && local.tag->playlist_id == item.id; });
			if (!there) return fail("asks about deleting a mirror that is not here");
			const bool listed = std::any_of(m_world.main_side.playlists.begin(), m_world.main_side.playlists.end(), [&item](const fakes::MainList& list) { return list.id && *list.id == item.id; });
			if (listed) return fail("asks about deleting a playlist the leader has");
		}
		if (!m_world.follower_engine.settled()) return fail("the engine did not settle");
		const auto& locals = m_world.follower_side.playlists;
		std::set<Id> on_leader;
		for (const fakes::MainList& list : m_world.main_side.playlists) {
			if (m_leader_ignores.count(list.name) != 0) continue;
			if (!list.id) return fail("the leader gave a playlist no id");
			if (!on_leader.insert(*list.id).second) return fail("two playlists of the leader share an id");
			if (m_follower_ignores.count(list.name) != 0) continue;
			const LocalList* mine = nullptr;
			int mirrors = 0;
			for (const LocalList& local : locals) {
				if (!is_mirror(local) || local.tag->playlist_id != *list.id) continue;
				mine = &local;
				++mirrors;
			}
			if (mirrors == 1 && m_follower_ignores.count(mine->name) != 0) continue;
			const auto& skipped = m_world.follower_engine.not_wanted();
			const bool not_wanted = std::any_of(skipped.begin(), skipped.end(), [&list](const NotWanted& item) { return item.id == *list.id; });
			const auto& clashes = m_world.follower_engine.clashes();
			const bool asked = std::any_of(clashes.begin(), clashes.end(), [&list](const Clash& clash) { return clash.id == *list.id; });
			if (m_refused.count(*list.id) != 0 && mirrors != 0) return fail("a refused playlist is mirrored again");
			if (m_refused.count(*list.id) != 0 && !not_wanted) return fail("a refused playlist is not on the list");
			if (not_wanted && mirrors != 0) return fail("mirrored and on the not mirrored list");
			if (not_wanted && asked) return fail("asked about and on the not mirrored list");
			if (not_wanted) continue;
			if (asked) {
				if (mirrors != 0) return fail("asked about and mirrored");
				const bool there = std::any_of(locals.begin(), locals.end(), [this, &list](const LocalList& local) { return !is_mirror(local) && local.name == list.name; });
				if (!there) return fail("asks about a playlist that is not here");
				continue;
			}
			if (mirrors == 0) return fail("a playlist of the leader has no mirror");
			if (mirrors > 1) return fail("a playlist of the leader has two mirrors");
			if (mine->name != list.name) return fail("a mirror has another name");
			if (!changed_here(*mine) && mine->entries != list.entries) return fail("a mirror has other tracks");
			if (changed_here(*mine)) {
				std::set<std::string> here;
				for (const Entry& entry : mine->entries) here.insert(entry.path);
				if (here.size() != mine->entries.size()) return fail("a mirror holds a track twice");
			}
		}
		for (const LocalList& local : locals) {
			if (is_mirror(local) && on_leader.count(local.tag->playlist_id) == 0 && m_follower_ignores.count(local.name) == 0 && !std::any_of(waiting.begin(), waiting.end(), [&local](const PendingDeletion& item) { return item.id == local.tag->playlist_id; })) return fail("a mirror of nothing is left");
			if (!local.tag && !local.made_by_user && !local.ever_tagged) return fail("a playlist nobody made is left");
		}
		std::set<std::string> kept;
		for (const LocalList& local : locals) {
			for (const Entry& entry : local.entries) kept.insert(entry.path);
		}
		for (const fakes::Backup& backup : m_world.follower_side.backups) {
			if (backup.progress != BackupProgress::written) continue;
			for (const LocalList& list : backup.playlists) {
				for (const Entry& entry : list.entries) kept.insert(entry.path);
			}
		}
		for (const std::string& path : m_precious) {
			if (kept.count(path) == 0) return fail("a track of the person's own playlists is gone");
		}
	}

	World m_world;
	Outcome m_out;
	int m_serial = 10;
	bool m_online = true;
	std::set<std::string> m_precious;
	bool m_mirrors_edited = false;
	std::vector<PendingDeletion> m_question;
	std::set<Id> m_refused;
	const std::vector<std::string> m_base = {"Selection", "Library Viewer Selection"};
	std::set<std::string> m_leader_ignores;
	std::set<std::string> m_follower_ignores;
};

std::vector<Op> random_names(std::uint64_t seed, bool trouble) {
	support::Random random(seed * 7907);
	std::vector<Op> ops;
	for (int i = 0; i < 40; ++i) {
		Act kind = static_cast<Act>(random.below(static_cast<std::uint32_t>(trouble ? Act::count : Act::trouble)));
		if (kind == Act::restart && random.below(3) != 0) kind = Act::leader_rename;
		if (kind == Act::line_down && random.below(2) != 0) kind = Act::own_rename;
		if ((kind == Act::leader_ignores || kind == Act::follower_ignores) && random.below(2) != 0) kind = Act::leader_new;
		Op op;
		op.kind = static_cast<int>(kind);
		op.a = random.below(1000);
		op.b = random.below(1000);
		op.turns = static_cast<int>(random.below(3) == 0 ? 60 : random.below(10));
		ops.push_back(op);
	}
	return ops;
}

std::map<std::string, int> counted(const std::vector<Entry>& entries) {
	std::map<std::string, int> counts;
	for (const Entry& entry : entries) ++counts[entry.path];
	return counts;
}

class RepeatedTracks {
public:
	explicit RepeatedTracks(std::uint64_t seed) : m_random(seed * 9973), m_leader_repeats(seed % 2 == 0) {
		m_world.settings.rules = LocalRules{true, true, true};
		m_world.reconfigure();
		std::vector<Entry> first;
		for (std::uint32_t i = 0; i < 6; ++i) first.push_back(any(m_leader_repeats ? m_random.below(4) : i));
		m_world.main_add("Rock", first);
		fakes::add_others(m_world);
		m_world.connect();
		settle_all(m_world);
		tell("start");
	}

	std::string play() {
		for (int turn = 0; turn < 30 && m_failure.empty(); ++turn) act();
		return m_failure;
	}

	const std::vector<std::string>& story() const { return m_story; }

private:
	static Entry any(std::uint32_t number) { return track("R" + std::to_string(number)); }

	std::vector<Entry>& leader() { return m_world.main_side.playlists.front().entries; }
	LocalList* here() { return fakes::mirror(m_world, "Rock"); }
	std::uint32_t place(const std::vector<Entry>& list, std::uint32_t more = 0) { return m_random.below(static_cast<std::uint32_t>(list.size()) + more); }

	void tell(const std::string& what) { m_story.push_back(what + " | leader: " + spelled(leader()) + " | here: " + (here() ? spelled(here()->entries) : std::string("(no mirror)"))); }

	void act() {
		if (!here()) {
			m_failure = "the mirror is gone";
			return;
		}
		const std::map<std::string, int> shown_before = counted(here()->entries);
		const std::map<std::string, int> leader_before = counted(leader());
		std::vector<Entry> list = here()->entries;
		std::vector<Entry>& theirs = leader();
		bool person = true;
		std::string what;
		switch (m_random.below(9)) {
		case 0: {
			const Entry added = any(m_random.below(m_leader_repeats ? 6 : 9));
			if (theirs.size() > 11 || (!m_leader_repeats && std::find(theirs.begin(), theirs.end(), added) != theirs.end())) return;
			theirs.insert(theirs.begin() + place(theirs, 1), added);
			what = "leader adds";
			person = false;
			break;
		}
		case 1:
			if (theirs.empty()) return;
			theirs.erase(theirs.begin() + place(theirs));
			what = "leader removes";
			person = false;
			break;
		case 2:
			if (theirs.size() < 2) return;
			move_one(theirs);
			what = "leader moves";
			person = false;
			break;
		case 3:
		case 4:
			if (list.size() > 14) return;
			list.insert(list.begin() + place(list, 1), any(m_random.below(6)));
			what = "person adds";
			break;
		case 5:
		case 6:
			if (list.empty()) return;
			list.erase(list.begin() + place(list));
			what = "person removes";
			break;
		case 7:
			if (list.size() < 2) return;
			move_one(list);
			what = "person moves";
			break;
		default:
			if (m_random.below(2) != 0) return;
			if (m_online) m_world.disconnect();
			else m_world.connect();
			m_online = !m_online;
			settle_all(m_world);
			tell(m_online ? "connected again" : "connection lost");
			return;
		}
		if (person) m_world.user_edit("Rock", list);
		else m_world.main_changed("Rock");
		settle_all(m_world);
		tell(what);
		m_failure = wrong(person, counted(list), shown_before, leader_before);
	}

	void move_one(std::vector<Entry>& list) {
		const std::uint32_t from = place(list);
		const Entry moved = list[from];
		list.erase(list.begin() + from);
		list.insert(list.begin() + place(list, 1), moved);
	}

	std::string wrong(bool person, const std::map<std::string, int>& wanted, const std::map<std::string, int>& shown_before, const std::map<std::string, int>& leader_before) {
		if (!m_world.follower_side.violations.empty()) return "rule broken: " + m_world.follower_side.violations.front();
		if (m_world.follower_side.copies != 0) return "a copy was split off";
		if (!here()) return "the mirror is gone";
		const std::map<std::string, int> shown = counted(here()->entries);
		if (person && shown != wanted) return "an edit did not stay";
		if (!m_online) return {};
		if (!m_world.follower_engine.settled()) return "the engine did not settle";
		if (here()->entries != leader() && fakes::status_of(m_world, "Rock") == MirrorStatus::synced) return "says synced and is not";
		std::map<std::uint64_t, int> expected;
		for (const Entry& entry : leader()) ++expected[entry_key(entry)];
		for (const KeptOut& item : here()->tag->local.kept_out) --expected[item.key];
		for (const KeptIn& item : here()->tag->local.kept_in) ++expected[item.key];
		for (std::uint32_t number = 0; number < 9; ++number) {
			const Entry entry = any(number);
			const auto of = [&entry](const std::map<std::string, int>& counts) { const auto found = counts.find(entry.path); return found == counts.end() ? 0 : found->second; };
			if (of(shown) != expected[entry_key(entry)]) return "the record does not add up for " + short_name(entry);
			const int leaders = of(counted(leader())) - of(leader_before);
			const int ours = of(shown) - of(shown_before);
			if (!person && (leaders * ours < 0 || std::abs(ours) > std::abs(leaders))) return "a change of the leader went the other way for " + short_name(entry);
		}
		return {};
	}

	support::Random m_random;
	const bool m_leader_repeats;
	World m_world;
	bool m_online = true;
	std::string m_failure;
	std::vector<std::string> m_story;
};

using Play = std::function<Outcome(const std::vector<Op>&)>;

std::vector<Op> shortest(std::vector<Op> ops, const std::string& failure, const Play& play) {
	int left = 500;
	for (std::size_t chunk = ops.size() / 2; chunk >= 1; chunk /= 2) {
		bool shorter = true;
		while (shorter && left > 0) {
			shorter = false;
			for (std::size_t at = 0; at < ops.size() && left > 0;) {
				std::vector<Op> fewer = ops;
				fewer.erase(fewer.begin() + static_cast<std::ptrdiff_t>(at), fewer.begin() + static_cast<std::ptrdiff_t>((std::min)(at + chunk, fewer.size())));
				--left;
				if (play(fewer).failure == failure) {
					ops = fewer;
					shorter = true;
				} else {
					at += chunk;
				}
			}
		}
	}
	for (Op& op : ops) {
		const int turns = op.turns;
		op.turns = 0;
		if (turns != 0 && play(ops).failure != failure) op.turns = turns;
	}
	return ops;
}

void play_many(const std::function<std::vector<Op>(std::uint64_t)>& make, const Play& play) {
	std::map<std::string, int> told;
	int runs = 0;
	int failed = 0;
	int checks = 0;
	int equal_but_edited = 0;
	for (std::uint64_t seed = 1; seed <= static_cast<std::uint64_t>(kHistories) * test::effort(); ++seed) {
		const std::vector<Op> ops = make(seed);
		const Outcome outcome = play(ops);
		++runs;
		checks += outcome.checks;
		equal_but_edited += outcome.equal_but_edited;
		if (outcome.failure.empty()) continue;
		++failed;
		if (++told[outcome.failure] > 1 || told.size() > 6) continue;
		const std::vector<Op> least = shortest(ops, outcome.failure, play);
		const Outcome again = play(least);
		std::printf("    seed %llu: %s, in %zu steps\n", static_cast<unsigned long long>(seed), outcome.failure.c_str(), least.size());
		for (const std::string& line : again.story) std::printf("      %s\n", line.c_str());
	}
	for (const auto& [what, many] : told) std::printf("    %d times: %s\n", many, what.c_str());
	std::printf("    %d histories, %d comparisons, %d failed\n", runs, checks, failed);
	CHECK_EQ(failed, 0);
	CHECK_EQ(equal_but_edited, 0);
	CHECK(checks > runs);
}

}

TEST(random_histories_without_moves_end_as_leader_and_person_want) {
	play_many([](std::uint64_t seed) { return random_ops(seed, false); }, [](const std::vector<Op>& ops) { return std::make_unique<Player>(false)->play(ops); });
}

TEST(random_histories_with_moves_end_as_leader_and_person_want) {
	play_many([](std::uint64_t seed) { return random_ops(seed, false); }, [](const std::vector<Op>& ops) { return std::make_unique<Player>(true)->play(ops); });
}

TEST(random_histories_with_refused_calls_end_as_leader_and_person_want) {
	play_many([](std::uint64_t seed) { return random_ops(seed, true); }, [](const std::vector<Op>& ops) { return std::make_unique<Player>(true)->play(ops); });
}

TEST(random_names_deletions_and_answers_end_in_step) {
	play_many([](std::uint64_t seed) { return random_names(seed, false); }, [](const std::vector<Op>& ops) { return std::make_unique<NamesPlayer>()->play(ops); });
}

TEST(random_names_with_refused_calls_and_lost_ids_end_in_step) {
	play_many([](std::uint64_t seed) { return random_names(seed, true); }, [](const std::vector<Op>& ops) { return std::make_unique<NamesPlayer>()->play(ops); });
}

TEST(random_edits_of_repeated_tracks_stay_and_never_say_synced_wrongly) {
	int failed = 0;
	for (std::uint64_t seed = 1; seed <= static_cast<std::uint64_t>(2 * kHistories) * test::effort(); ++seed) {
		const auto player = std::make_unique<RepeatedTracks>(seed);
		const std::string failure = player->play();
		if (failure.empty() || ++failed > 3) continue;
		std::printf("    seed %llu: %s\n", static_cast<unsigned long long>(seed), failure.c_str());
		for (const std::string& line : player->story()) std::printf("      %s\n", line.c_str());
	}
	CHECK_EQ(failed, 0);
}
