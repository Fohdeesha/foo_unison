#include "host/pch.h"

#include "core/autosave_policy.h"
#include "core/mirror.h"
#include "host/autosave.h"
#include "host/log.h"
#include "host/platform_win.h"
#include "host/runtime.h"
#include "host/settings.h"

namespace unison::autosave {

namespace {

constexpr std::uint64_t kShortestWaitMs = 100;

class ChangeWatcher : public playlist_callback_impl_base {
public:
	ChangeWatcher()
		: playlist_callback_impl_base(flag_on_items_added | flag_on_items_reordered | flag_on_items_removed | flag_on_items_replaced | flag_on_playlist_created | flag_on_playlists_reorder | flag_on_playlists_removed | flag_on_playlist_renamed) {}

	void on_items_added(t_size playlist, t_size, metadb_handle_list_cref, const bit_array&) noexcept override { content_changed(playlist); }
	void on_items_reordered(t_size playlist, const t_size*, t_size) noexcept override { content_changed(playlist); }
	void on_items_removed(t_size playlist, const bit_array&, t_size, t_size) noexcept override { content_changed(playlist); }
	void on_items_replaced(t_size playlist, const bit_array&, const pfc::list_base_const_t<t_on_items_replaced_entry>&) noexcept override { content_changed(playlist); }
	void on_playlist_created(t_size, const char*, t_size) noexcept override { changed(); }
	void on_playlists_reorder(const t_size*, t_size) noexcept override { changed(); }
	void on_playlists_removed(const bit_array&, t_size, t_size) noexcept override { changed(); }
	void on_playlist_renamed(t_size, const char*, t_size) noexcept override { changed(); }

private:
	static void changed() noexcept {
		try {
			note_change();
		} catch (...) {
		}
	}

	static void content_changed(t_size playlist) noexcept {
		try {
			if (counts(playlist)) note_change();
		} catch (...) {
		}
	}

	static bool counts(t_size playlist);
};

struct State {
	bool running = false;
	bool applies = false;
	AutosavePolicy policy;
	IgnoreList ignore;
	std::unique_ptr<ChangeWatcher> watcher;
	bool saved_once = false;
	bool last_save_failed = false;
	bool save_pending = false;
	SYSTEMTIME last_save = {};
};

State& state() {
	static State instance;
	return instance;
}

std::uint64_t now_ms() {
	return GetTickCount64();
}

bool ChangeWatcher::counts(t_size playlist) {
	auto manager = playlist_manager::get();
	if (playlist >= manager->get_playlist_count()) return true;
	if (autoplaylist_manager::get()->is_client_present(playlist)) return false;
	pfc::string8 name;
	manager->playlist_get_name(playlist, name);
	return !state().ignore.contains(windows_platform(), name.get_ptr());
}

void on_timer();

void arm() {
	State& s = state();
	if (!s.running) return;
	const auto wait = s.policy.wait_ms(now_ms());
	if (!wait) {
		runtime::cancel_timer(runtime::Timer::autosave);
		return;
	}
	runtime::set_timer(runtime::Timer::autosave, (std::max)(*wait, kShortestWaitMs), &on_timer);
}

void sync_watcher() {
	State& s = state();
	const bool wanted = s.running && s.policy.settings().enabled;
	if (wanted && !s.watcher) s.watcher = std::make_unique<ChangeWatcher>();
	if (!wanted) s.watcher.reset();
}

bool save_now() {
	try {
		return standard_commands::main_saveconfig();
	} catch (const std::exception& error) {
		log::line(std::string("saving failed: ") + error.what());
	} catch (...) {
		log::line("saving failed");
	}
	return false;
}

void note_saved(bool saved) {
	State& s = state();
	if (!s.running) return;
	s.policy.note_save(saved, now_ms());
	s.last_save_failed = !saved;
	if (!saved) return;
	s.saved_once = true;
	GetLocalTime(&s.last_save);
}

void on_timer() {
	State& s = state();
	if (!s.running || core_api::is_shutting_down()) return;
	if (s.policy.save_due(now_ms())) {
		const bool had_change = s.policy.has_unsaved_change();
		const std::uint64_t started = now_ms();
		const bool saved = save_now();
		note_saved(saved);
		if (saved) log::detail(std::string("saved configuration and playlists ") + (had_change ? "after a change" : "on the fallback interval") + " in " + std::to_string(now_ms() - started) + " ms");
		else log::line("foobar2000 did not save its configuration; trying again in 30 seconds");
	}
	arm();
}

}

bool applies_to_this_foobar2000() {
	return state().applies;
}

void start() {
	State& s = state();
	if (s.running) return;
	s.applies = !core_version_info_v2::get()->test_version(2, 0, 0, 0) && !core_api::is_quiet_mode_enabled();
	if (!s.applies || !runtime::running()) return;
	s.running = true;
	s.ignore = IgnoreList(windows_platform(), settings::ignore_names());
	s.policy.configure(settings::autosave(), now_ms());
	sync_watcher();
	arm();
}

void stop() {
	State& s = state();
	s.running = false;
	s.watcher.reset();
	runtime::cancel_timer(runtime::Timer::autosave);
}

void settings_changed() {
	State& s = state();
	if (!s.running) return;
	s.ignore = IgnoreList(windows_platform(), settings::ignore_names());
	s.policy.configure(settings::autosave(), now_ms());
	sync_watcher();
	arm();
}

void note_change() {
	State& s = state();
	if (!s.running) return;
	const bool was_waiting = s.policy.has_unsaved_change();
	s.policy.note_change(now_ms());
	if (!was_waiting) arm();
}

void save_soon() {
	State& s = state();
	if (s.save_pending) return;
	s.save_pending = true;
	fb2k::inMainThread([] {
		try {
			state().save_pending = false;
			if (core_api::is_shutting_down() || core_api::is_quiet_mode_enabled()) return;
			note_saved(save_now());
			arm();
		} catch (...) {
		}
	});
}

void keep_settings() {
	if (core_version_info_v2::get()->test_version(2, 0, 0, 0)) save_soon();
	else note_change();
}

std::string status_text() {
	const State& s = state();
	if (!s.applies) {
		if (core_api::is_quiet_mode_enabled()) return "Not used while foobar2000 runs in quiet mode.";
		return "Not used here: foobar2000 2.x writes changes to disk by itself.";
	}
	if (!s.running) return "Not running: the background thread could not be started. The console has the reason.";
	if (!s.policy.settings().enabled) return "Off. Playlist changes are written to disk only when foobar2000 closes.";
	std::string text;
	if (s.last_save_failed) {
		text = "The last save did not succeed; it is tried again every 30 seconds.";
	} else if (s.saved_once) {
		char time[32];
		sprintf_s(time, "%02u:%02u:%02u", s.last_save.wHour, s.last_save.wMinute, s.last_save.wSecond);
		text = std::string("Last saved at ") + time + ".";
	} else {
		text = "Nothing saved yet since foobar2000 started.";
	}
	if (s.policy.has_unsaved_change() && !s.last_save_failed) {
		const auto wait = s.policy.wait_ms(now_ms());
		if (wait) {
			const std::uint64_t seconds = (*wait + 999) / 1000;
			text += " Unsaved changes will be saved in ";
			text += seconds >= 120 ? std::to_string((seconds + 59) / 60) + " minutes." : std::to_string(seconds) + " seconds.";
		}
	}
	return text;
}

}
