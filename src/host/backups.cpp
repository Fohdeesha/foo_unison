#include "host/pch.h"

#include "core/backup_names.h"
#include "host/backups.h"
#include "host/log.h"
#include "host/platform_win.h"

#include <shellapi.h>

#include <deque>
#include <mutex>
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

bool remove_folder(const std::wstring& path) {
	WIN32_FIND_DATAW data = {};
	const HANDLE find = FindFirstFileW(long_path(path + L"\\*.fpl").c_str(), &data);
	if (find != INVALID_HANDLE_VALUE) {
		do {
			const std::wstring name = data.cFileName;
			const bool playlist_file = name.size() > 4 && _wcsicmp(name.c_str() + name.size() - 4, L".fpl") == 0;
			if (playlist_file && !(data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) DeleteFileW(long_path(path + L"\\" + data.cFileName).c_str());
		} while (FindNextFileW(find, &data));
		FindClose(find);
	}
	return RemoveDirectoryW(long_path(path).c_str()) != 0;
}

void prune(const std::wstring& root, const std::wstring& just_written) {
	std::vector<std::string> names;
	WIN32_FIND_DATAW data = {};
	const HANDLE find = FindFirstFileW(long_path(root + L"\\*").c_str(), &data);
	if (find == INVALID_HANDLE_VALUE) return;
	do {
		if (data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) names.push_back(narrow(data.cFileName));
	} while (FindNextFileW(find, &data));
	FindClose(find);
	const BackupFolders folders = sort_backup_folders(names);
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
	if (!CreateDirectoryW(long_path(job.root).c_str(), nullptr) && GetLastError() != ERROR_ALREADY_EXISTS) {
		outcome.where = narrow(job.root);
		outcome.error = windows_error(GetLastError());
		return outcome;
	}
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
		for (const Playlist& playlist : job.playlists) {
			const std::wstring path = writing + L"\\" + wide(names.next(playlist.name));
			playlist_loader::g_save_playlist(("file://" + narrow(path)).c_str(), playlist.items, *job.abort);
			written.push_back(path);
		}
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
	else log::line("could not save a backup of " + playlists + " in " + outcome.where + ": " + outcome.error);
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
			fb2k::splitTask([job] {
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

bool open_folder(std::string& error) {
	const std::wstring root = root_folder();
	if (!CreateDirectoryW(long_path(root).c_str(), nullptr) && GetLastError() != ERROR_ALREADY_EXISTS) {
		error = windows_error(GetLastError());
		return false;
	}
	const DWORD attributes = GetFileAttributesW(long_path(root).c_str());
	if (attributes == INVALID_FILE_ATTRIBUTES || !(attributes & FILE_ATTRIBUTE_DIRECTORY)) {
		error = narrow(root) + " is not a folder";
		return false;
	}
	const HINSTANCE result = ShellExecuteW(core_api::get_main_window(), L"open", root.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
	const INT_PTR code = reinterpret_cast<INT_PTR>(result);
	if (code <= 32) {
		error = windows_error(static_cast<DWORD>(code));
		return false;
	}
	return true;
}

}
