#include "host/pch.h"

#include "host/backups.h"
#include "host/log.h"

#include <shellapi.h>

#include <deque>
#include <mutex>
#include <string_view>

namespace unison::backups {

namespace {

constexpr std::size_t kLongestName = 80;
constexpr std::wstring_view kWriting = L".writing";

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

std::string windows_error(DWORD code) {
	wchar_t* buffer = nullptr;
	const DWORD length = FormatMessageW(FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS, nullptr, code, 0, reinterpret_cast<wchar_t*>(&buffer), 0, nullptr);
	std::wstring text = length > 0 && buffer ? std::wstring(buffer, length) : std::wstring();
	if (buffer) LocalFree(buffer);
	while (!text.empty() && (text.back() == L'\r' || text.back() == L'\n' || text.back() == L' ' || text.back() == L'.')) text.pop_back();
	if (text.empty()) return "Windows error " + std::to_string(code);
	return narrow(text);
}

const wchar_t* reason_words(BackupReason reason) {
	switch (reason) {
	case BackupReason::started_following: return L"before following";
	case BackupReason::deleting_mirrors: return L"before deleting mirrors";
	case BackupReason::taking_over: return L"before taking over playlists";
	}
	return L"backup";
}

std::wstring root_folder() {
	pfc::string8 native;
	filesystem::g_get_native_path(core_api::get_profile_path(), native);
	std::wstring root = wide(native.get_ptr());
	while (!root.empty() && (root.back() == L'\\' || root.back() == L'/')) root.pop_back();
	return root + L"\\unison-backups";
}

std::wstring stamp_now() {
	SYSTEMTIME now = {};
	GetLocalTime(&now);
	wchar_t text[32] = {};
	swprintf_s(text, L"%04u-%02u-%02u %02u-%02u-%02u", now.wYear, now.wMonth, now.wDay, now.wHour, now.wMinute, now.wSecond);
	return text;
}

bool stamped(const std::wstring& name) {
	if (name.size() < 21) return false;
	for (std::size_t i = 0; i < 19; ++i) {
		const wchar_t c = name[i];
		const bool separator = i == 4 || i == 7 || i == 13 || i == 16;
		if (i == 10) {
			if (c != L' ') return false;
		} else if (separator) {
			if (c != L'-') return false;
		} else if (c < L'0' || c > L'9') {
			return false;
		}
	}
	return name[19] == L' ';
}

bool ends_with(const std::wstring& text, std::wstring_view tail) {
	return text.size() >= tail.size() && std::wstring_view(text).substr(text.size() - tail.size()) == tail;
}

bool exists(const std::wstring& path) {
	return GetFileAttributesW(path.c_str()) != INVALID_FILE_ATTRIBUTES;
}

std::wstring lowered(std::wstring text) {
	if (!text.empty()) CharLowerBuffW(text.data(), static_cast<DWORD>(text.size()));
	return text;
}

bool reserved(const std::string& name) {
	std::string base = name.substr(0, name.find('.'));
	while (!base.empty() && base.back() == ' ') base.pop_back();
	for (char& c : base) {
		if (c >= 'a' && c <= 'z') c = static_cast<char>(c - 'a' + 'A');
	}
	if (base == "CON" || base == "PRN" || base == "AUX" || base == "NUL") return true;
	return base.size() == 4 && (base.compare(0, 3, "COM") == 0 || base.compare(0, 3, "LPT") == 0) && base[3] >= '1' && base[3] <= '9';
}

std::wstring file_name(const std::string& name, std::vector<std::wstring>& taken) {
	std::string clean;
	for (const char c : name) {
		const bool bad = static_cast<unsigned char>(c) < 0x20 || std::string_view("<>:\"/\\|?*").find(c) != std::string_view::npos;
		clean += bad ? '_' : c;
	}
	if (clean.size() > kLongestName) {
		std::size_t cut = kLongestName;
		while (cut > 0 && (static_cast<unsigned char>(clean[cut]) & 0xC0) == 0x80) --cut;
		clean.resize(cut);
	}
	while (!clean.empty() && (clean.back() == ' ' || clean.back() == '.')) clean.pop_back();
	while (!clean.empty() && clean.front() == ' ') clean.erase(clean.begin());
	if (clean.empty()) clean = "Playlist";
	if (reserved(clean)) clean = "_" + clean;
	const std::wstring base = wide(clean);
	std::wstring candidate = base;
	for (int number = 2; std::find(taken.begin(), taken.end(), lowered(candidate)) != taken.end(); ++number) candidate = base + L" (" + std::to_wstring(number) + L")";
	taken.push_back(lowered(candidate));
	return candidate + L".fpl";
}

bool remove_folder(const std::wstring& path) {
	WIN32_FIND_DATAW data = {};
	const HANDLE find = FindFirstFileW((path + L"\\*.fpl").c_str(), &data);
	if (find != INVALID_HANDLE_VALUE) {
		do {
			if (!(data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) DeleteFileW((path + L"\\" + data.cFileName).c_str());
		} while (FindNextFileW(find, &data));
		FindClose(find);
	}
	return RemoveDirectoryW(path.c_str()) != 0;
}

void prune(const std::wstring& root) {
	std::vector<std::wstring> finished;
	std::vector<std::wstring> stale;
	WIN32_FIND_DATAW data = {};
	const HANDLE find = FindFirstFileW((root + L"\\*").c_str(), &data);
	if (find == INVALID_HANDLE_VALUE) return;
	do {
		if (!(data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) continue;
		const std::wstring name = data.cFileName;
		if (!stamped(name)) continue;
		if (ends_with(name, kWriting)) stale.push_back(name);
		else finished.push_back(name);
	} while (FindNextFileW(find, &data));
	FindClose(find);
	for (const std::wstring& name : stale) remove_folder(root + L"\\" + name);
	std::sort(finished.begin(), finished.end());
	std::size_t excess = finished.size() > kKept ? finished.size() - kKept : 0;
	for (std::size_t i = 0; i < finished.size() && excess > 0; ++i) {
		if (remove_folder(root + L"\\" + finished[i])) --excess;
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

Outcome run(const Job& job) {
	const std::lock_guard<std::mutex> hold(folder_lock());
	Outcome outcome;
	if (!CreateDirectoryW(job.root.c_str(), nullptr) && GetLastError() != ERROR_ALREADY_EXISTS) {
		outcome.where = narrow(job.root);
		outcome.error = windows_error(GetLastError());
		return outcome;
	}
	std::wstring name = job.name;
	for (int number = 2; exists(job.root + L"\\" + name) || exists(job.root + L"\\" + name + std::wstring(kWriting)); ++number) name = job.name + L" (" + std::to_wstring(number) + L")";
	const std::wstring finished = job.root + L"\\" + name;
	const std::wstring writing = finished + std::wstring(kWriting);
	outcome.where = narrow(finished);
	if (!CreateDirectoryW(writing.c_str(), nullptr)) {
		outcome.error = windows_error(GetLastError());
		return outcome;
	}
	try {
		std::vector<std::wstring> taken;
		for (const Playlist& playlist : job.playlists) {
			const std::wstring path = writing + L"\\" + file_name(playlist.name, taken);
			playlist_loader::g_save_playlist(("file://" + narrow(path)).c_str(), playlist.items, *job.abort);
		}
	} catch (const std::exception& error) {
		outcome.error = error.what();
		if (outcome.error.empty()) outcome.error = "the playlist file could not be written";
	} catch (...) {
		outcome.error = "the playlist file could not be written";
	}
	if (outcome.error.empty() && !MoveFileExW(writing.c_str(), finished.c_str(), 0)) outcome.error = windows_error(GetLastError());
	if (!outcome.error.empty()) {
		remove_folder(writing);
		return outcome;
	}
	outcome.written = true;
	prune(job.root);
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
	job->name = stamp_now() + L" " + reason_words(reason);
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
	if (!CreateDirectoryW(root.c_str(), nullptr) && GetLastError() != ERROR_ALREADY_EXISTS) {
		error = windows_error(GetLastError());
		return false;
	}
	const DWORD attributes = GetFileAttributesW(root.c_str());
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
