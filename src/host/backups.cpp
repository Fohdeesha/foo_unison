#include "host/pch.h"

#include "core/backup_names.h"
#include "host/backups.h"
#include "host/log.h"
#include "host/platform_win.h"
#include "host/runtime.h"

#include <shellapi.h>

#include <deque>
#include <fstream>
#include <iterator>
#include <mutex>
#include <stdexcept>
#include <string_view>

namespace unison::backups {

namespace {

struct Job;

struct State {
	bool started = false;
	bool running = false;
	std::uint64_t next_ticket = 1;
	std::map<std::uint64_t, BackupProgress> progress;
	std::deque<std::shared_ptr<Job>> queue;
	std::shared_ptr<abort_callback_impl> abort;
	std::string last_error;
};

State& state() {
	static State instance;
	return instance;
}

std::mutex& folder_lock() {
	static std::mutex instance;
	return instance;
}

std::wstring wide(const std::string& text) {
	return std::wstring(pfc::stringcvt::string_wide_from_utf8(text.c_str()).get_ptr());
}

std::string narrow(const std::wstring& text) {
	return std::string(pfc::stringcvt::string_utf8_from_wide(text.c_str()).get_ptr());
}

std::wstring long_path(const std::wstring& path) {
	if (path.rfind(L"\\\\?\\", 0) == 0) return path;
	if (path.rfind(L"\\\\", 0) == 0) return L"\\\\?\\UNC\\" + path.substr(2);
	return L"\\\\?\\" + path;
}

std::string windows_error(DWORD code) {
	wchar_t* buffer = nullptr;
	const DWORD length = FormatMessageW(FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS, nullptr, code, 0, reinterpret_cast<wchar_t*>(&buffer), 0, nullptr);
	std::wstring text = length > 0 && buffer ? std::wstring(buffer, length) : std::wstring();
	if (buffer) LocalFree(buffer);
	while (!text.empty() && (text.back() == L'\r' || text.back() == L'\n' || text.back() == L' ' || text.back() == L'.')) text.pop_back();
	if (text.empty()) return "Windows error " + std::to_string(code);
	return narrow(text);
}

std::wstring root_folder() {
	pfc::string8 native;
	filesystem::g_get_native_path(core_api::get_profile_path(), native);
	std::wstring root = wide(native.get_ptr());
	while (!root.empty() && (root.back() == L'\\' || root.back() == L'/')) root.pop_back();
	return root + L"\\unison-backups";
}

std::string stamp_now() {
	SYSTEMTIME now = {};
	GetLocalTime(&now);
	char text[32] = {};
	sprintf_s(text, "%04u-%02u-%02u %02u-%02u-%02u", now.wYear, now.wMonth, now.wDay, now.wHour, now.wMinute, now.wSecond);
	return text;
}

bool exists(const std::wstring& path) {
	return GetFileAttributesW(long_path(path).c_str()) != INVALID_FILE_ATTRIBUTES;
}

std::vector<std::string> names_in(const std::wstring& path, bool folders) {
	std::vector<std::string> names;
	WIN32_FIND_DATAW data = {};
	const HANDLE find = FindFirstFileW(long_path(path + L"\\*").c_str(), &data);
	if (find == INVALID_HANDLE_VALUE) return names;
	do {
		if (((data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) == folders) names.push_back(narrow(data.cFileName));
	} while (FindNextFileW(find, &data));
	FindClose(find);
	return names;
}

std::vector<std::string> playlist_files_in(const std::wstring& path) {
	std::vector<std::string> names = names_in(path, false);
	std::erase_if(names, [](const std::string& name) { return name.size() <= kBackupPlaylistSuffix.size() || _stricmp(name.c_str() + name.size() - kBackupPlaylistSuffix.size(), kBackupPlaylistSuffix.data()) != 0; });
	return names;
}

std::wstring names_file_in(const std::wstring& path) {
	return path + L"\\" + wide(std::string(kBackupNamesFile));
}

std::string read_names_in(const std::wstring& path) {
	std::ifstream file(long_path(names_file_in(path)), std::ios::binary);
	return std::string(std::istreambuf_iterator<char>(file), std::istreambuf_iterator<char>());
}

bool make_root(const std::wstring& root, std::string& error) {
	if (!CreateDirectoryW(long_path(root).c_str(), nullptr) && GetLastError() != ERROR_ALREADY_EXISTS) {
		error = windows_error(GetLastError());
		return false;
	}
	const DWORD attributes = GetFileAttributesW(long_path(root).c_str());
	if (attributes != INVALID_FILE_ATTRIBUTES && (attributes & FILE_ATTRIBUTE_DIRECTORY)) return true;
	error = narrow(root) + " is not a folder";
	return false;
}

bool remove_folder(const std::wstring& path) {
	for (const std::string& name : playlist_files_in(path)) DeleteFileW(long_path(path + L"\\" + wide(name)).c_str());
	DeleteFileW(long_path(names_file_in(path)).c_str());
	return RemoveDirectoryW(long_path(path).c_str()) != 0;
}

void prune(const std::wstring& root, const std::wstring& just_written) {
	const BackupFolders folders = sort_backup_folders(names_in(root, true));
	for (const std::string& name : folders.unfinished) remove_folder(root + L"\\" + wide(name));
	for (BackupPrune& plan : plan_backup_prune(folders, narrow(just_written))) {
		for (const std::string& name : plan.candidates) {
			if (plan.excess == 0) break;
			if (remove_folder(root + L"\\" + wide(name))) --plan.excess;
		}
	}
}

struct Job {
	std::uint64_t ticket = 0;
	std::wstring root;
	std::wstring name;
	std::vector<Playlist> playlists;
	std::shared_ptr<abort_callback_impl> abort;
	std::function<bool()> wanted;
	std::function<void()> finished;
};

struct Outcome {
	bool written = false;
	std::string where;
	std::string error;
};

void flush_file(const std::wstring& path) {
	const HANDLE file = CreateFileW(long_path(path).c_str(), GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
	if (file == INVALID_HANDLE_VALUE) return;
	FlushFileBuffers(file);
	CloseHandle(file);
}

Outcome run(const Job& job) {
	const std::lock_guard<std::mutex> hold(folder_lock());
	Outcome outcome;
	outcome.where = narrow(job.root);
	if (!make_root(job.root, outcome.error)) return outcome;
	std::wstring name = job.name;
	const std::wstring writing_suffix = wide(std::string(kBackupWritingSuffix));
	for (int number = 2; exists(job.root + L"\\" + name) || exists(job.root + L"\\" + name + writing_suffix); ++number) name = job.name + L" (" + std::to_wstring(number) + L")";
	const std::wstring finished = job.root + L"\\" + name;
	const std::wstring writing = finished + writing_suffix;
	outcome.where = narrow(finished);
	if (!CreateDirectoryW(long_path(writing).c_str(), nullptr)) {
		outcome.error = windows_error(GetLastError());
		return outcome;
	}
	std::vector<std::wstring> written;
	try {
		BackupFileNames names(windows_platform());
		std::vector<SavedPlaylist> saved;
		for (const Playlist& playlist : job.playlists) {
			saved.push_back(SavedPlaylist{names.next(playlist.name), playlist.name});
			const std::wstring path = writing + L"\\" + wide(saved.back().file);
			playlist_loader::g_save_playlist(("file://" + narrow(path)).c_str(), playlist.items, *job.abort);
			written.push_back(path);
		}
		const std::string text = encode_backup_names(saved);
		std::ofstream file(long_path(names_file_in(writing)), std::ios::binary);
		file.write(text.data(), static_cast<std::streamsize>(text.size()));
		file.close();
		if (!file) throw std::runtime_error("the list of playlist names could not be written");
		written.push_back(names_file_in(writing));
	} catch (const std::exception& error) {
		outcome.error = error.what();
		if (outcome.error.empty()) outcome.error = "the playlist file could not be written";
	} catch (...) {
		outcome.error = "the playlist file could not be written";
	}
	if (outcome.error.empty()) {
		for (const std::wstring& path : written) flush_file(path);
		if (!MoveFileExW(long_path(writing).c_str(), long_path(finished).c_str(), MOVEFILE_WRITE_THROUGH)) outcome.error = windows_error(GetLastError());
	}
	if (!outcome.error.empty()) {
		remove_folder(writing);
		return outcome;
	}
	outcome.written = true;
	prune(job.root, name);
	return outcome;
}

void report(std::uint64_t ticket, std::size_t count, const Outcome& outcome) {
	State& s = state();
	if (!s.started) return;
	s.progress[ticket] = outcome.written ? BackupProgress::written : BackupProgress::failed;
	const std::string playlists = std::to_string(count) + (count == 1 ? " playlist" : " playlists");
	if (outcome.written) log::line("saved a backup of " + playlists + " in " + outcome.where);
	else if (outcome.error != s.last_error) log::line("could not save a backup of " + playlists + " in " + outcome.where + ": " + outcome.error);
	s.last_error = outcome.error;
}

class Tracks : public playlist_loader_callback {
public:
	explicit Tracks(metadb_hint_list::ptr hints) : m_hints(hints) {}

	void on_progress(const char*) override {}
	void on_entry(const metadb_handle_ptr& item, t_entry_type, const t_filestats&, bool) override { items.add_item(item); }
	bool want_info(const metadb_handle_ptr& item, t_entry_type, const t_filestats& stats, bool fresh) override { return item->should_reload(stats, fresh); }
	void on_entry_info(const metadb_handle_ptr& item, t_entry_type, const t_filestats& stats, const file_info& info, bool fresh) override {
		items.add_item(item);
		m_hints->add_hint(item, info, stats, fresh);
	}
	void handle_create(metadb_handle_ptr& item, const playable_location& location) override { m_metadb->handle_create(item, location); }
	bool is_path_wanted(const char*, t_entry_type) override { return true; }
	bool want_browse_info(const metadb_handle_ptr&, t_entry_type, t_filetimestamp) override { return false; }
	void on_browse_info(const metadb_handle_ptr&, t_entry_type, const file_info&, t_filetimestamp) override {}

	metadb_handle_list items;

private:
	const metadb_hint_list::ptr m_hints;
	const metadb::ptr m_metadb = metadb::get();
};

void put_back(const std::string& name, const metadb_handle_list& items) {
	auto manager = playlist_manager::get();
	const std::size_t index = manager->create_playlist(name.c_str(), name.size(), SIZE_MAX);
	if (index != SIZE_MAX) manager->playlist_insert_items(index, 0, items, pfc::bit_array_false());
}

void restore_all(const std::wstring& path, const metadb_hint_list::ptr& hints, abort_callback& abort, std::size_t& restored, std::string& error) {
	const std::lock_guard<std::mutex> hold(folder_lock());
	for (const SavedPlaylist& saved : playlists_in_backup(read_names_in(path), playlist_files_in(path))) {
		auto tracks = fb2k::service_new<Tracks>(hints);
		try {
			playlist_loader::g_load_playlist(("file://" + narrow(path + L"\\" + wide(saved.file))).c_str(), tracks, abort);
		} catch (const exception_aborted&) {
			throw;
		} catch (const std::exception& failed) {
			error = saved.file + ": " + failed.what();
			continue;
		}
		++restored;
		fb2k::inMainThread([name = saved.name, items = tracks->items] {
			try {
				if (state().started) put_back(name, items);
			} catch (...) {
			}
		});
	}
}

void start_next();

void job_done(const std::shared_ptr<Job>& job, const Outcome& outcome) {
	State& s = state();
	const std::size_t count = job->playlists.size();
	job->playlists.clear();
	s.running = false;
	if (s.started) {
		report(job->ticket, count, outcome);
		if (job->finished) job->finished();
	}
	start_next();
}

void start_next() {
	State& s = state();
	while (s.started && !s.running && !s.queue.empty()) {
		const std::shared_ptr<Job> job = s.queue.front();
		s.queue.pop_front();
		if (job->wanted && !job->wanted()) {
			s.progress[job->ticket] = BackupProgress::failed;
			log::detail("a backup was not saved: the follower that asked for it had stopped before it could start");
			continue;
		}
		s.running = true;
		try {
			runtime::in_background([job] {
				Outcome outcome;
				try {
					outcome = run(*job);
				} catch (...) {
					outcome.written = false;
					outcome.error = "the backup stopped on an unexpected error";
				}
				fb2k::inMainThread([job, outcome] {
					try {
						job_done(job, outcome);
					} catch (...) {
					}
				});
			});
		} catch (...) {
			s.running = false;
			Outcome outcome;
			outcome.where = narrow(job->root + L"\\" + job->name);
			outcome.error = "the backup could not be started";
			report(job->ticket, job->playlists.size(), outcome);
			job->playlists.clear();
			if (job->finished) job->finished();
		}
	}
}

}

void start() {
	State& s = state();
	if (s.started) return;
	s.started = true;
	s.abort = std::make_shared<abort_callback_impl>();
}

void stop() {
	State& s = state();
	if (!s.started) return;
	s.started = false;
	if (s.abort) s.abort->abort();
	s.abort.reset();
	s.queue.clear();
	s.progress.clear();
}

std::uint64_t save(BackupReason reason, std::vector<Playlist> playlists, std::function<bool()> wanted, std::function<void()> finished) {
	State& s = state();
	if (!s.started) return 0;
	auto job = std::make_shared<Job>();
	job->ticket = s.next_ticket++;
	job->root = root_folder();
	job->name = wide(backup_folder_name(stamp_now(), reason));
	job->playlists = std::move(playlists);
	job->abort = s.abort;
	job->wanted = std::move(wanted);
	job->finished = std::move(finished);
	s.progress[job->ticket] = BackupProgress::writing;
	s.queue.push_back(job);
	start_next();
	return job->ticket;
}

BackupProgress progress(std::uint64_t ticket) {
	const State& s = state();
	const auto found = s.progress.find(ticket);
	if (found == s.progress.end()) return BackupProgress::failed;
	return found->second;
}

std::string folder() {
	return narrow(root_folder());
}

std::vector<Saved> list() {
	const std::wstring root = root_folder();
	std::vector<Saved> saved;
	for (const std::string& name : sort_backup_folders(names_in(root, true)).finished) saved.push_back(Saved{name, playlist_files_in(root + L"\\" + wide(name)).size()});
	std::reverse(saved.begin(), saved.end());
	return saved;
}

void restore(const std::string& folder, Restored done) {
	const State& s = state();
	if (!s.started) return;
	runtime::in_background([path = root_folder() + L"\\" + wide(folder), folder, done = std::move(done), abort = s.abort] {
		std::size_t restored = 0;
		std::string error;
		metadb_hint_list::ptr hints;
		try {
			hints = metadb_hint_list::create();
			restore_all(path, hints, *abort, restored, error);
		} catch (const std::exception& failed) {
			error = failed.what();
		} catch (...) {
			error = "an unexpected error";
		}
		fb2k::inMainThread([folder, done, restored, error, hints] {
			try {
				if (!state().started) return;
				if (hints.is_valid()) hints->on_done();
				log::line("put back " + std::to_string(restored) + (restored == 1 ? " playlist" : " playlists") + " from the backup \"" + folder + "\"" + (error.empty() ? std::string() : "; not everything came back: " + error));
				done(restored, error);
			} catch (...) {
			}
		});
	});
}

bool open_folder(std::string& error) {
	const std::wstring root = root_folder();
	if (!make_root(root, error)) return false;
	const HINSTANCE result = ShellExecuteW(core_api::get_main_window(), L"open", root.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
	const INT_PTR code = reinterpret_cast<INT_PTR>(result);
	if (code <= 32) {
		error = windows_error(static_cast<DWORD>(code));
		return false;
	}
	return true;
}

}
