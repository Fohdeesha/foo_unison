#include <SDK/foobar2000.h>

#include <Psapi.h>
#include <ShObjIdl_core.h>
#include <ShlObj_core.h>

#include <algorithm>
#include <atomic>
#include <cstdarg>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <functional>
#include <map>
#include <set>
#include <stdexcept>
#include <string>
#include <vector>

DECLARE_COMPONENT_VERSION(
	"Unison test driver",
	"0.0",
	"Performs scripted playlist edits and reports playlist state for the Unison test rigs.\n"
	"It is only ever installed in test installs.");

VALIDATE_COMPONENT_FILENAME("foo_unison_testdriver.dll");

namespace {

using Args = std::vector<std::string>;
using Handler = std::function<void(const Args&, std::string&)>;

const wchar_t* const kModalTitle = L"unison-testdriver-modal";

std::filesystem::path g_folder;
UINT_PTR g_poll_timer = 0;
UINT_PTR g_modal_timer = 0;
SRWLOCK g_console_lock = SRWLOCK_INIT;
std::vector<std::string> g_console_lines;
HANDLE g_console_file = INVALID_HANDLE_VALUE;
HANDLE g_fault_file = INVALID_HANDLE_VALUE;
std::atomic<bool> g_quitting = false;
UINT_PTR g_stall_timer = 0;
double g_stall_last = 0;
double g_stall_longest = 0;
long long g_stall_ticks = 0;
bool g_busy = false;
int g_modal_depth = 0;
std::vector<std::string> g_events;

std::wstring wide(const std::string& text) {
	if (text.empty()) return {};
	const int size = MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), nullptr, 0);
	std::wstring result(static_cast<size_t>(size), L'\0');
	MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), result.data(), size);
	return result;
}

std::string escape(const char* text) {
	std::string result;
	for (const char* p = text; *p; ++p) {
		switch (*p) {
		case '\\': result += "\\\\"; break;
		case '\t': result += "\\t"; break;
		case '\n': result += "\\n"; break;
		case '\r': result += "\\r"; break;
		default: result += *p;
		}
	}
	return result;
}

std::string hex(const t_uint8* data, size_t size) {
	static const char digits[] = "0123456789abcdef";
	std::string result;
	for (size_t i = 0; i < size; ++i) {
		result += digits[data[i] >> 4];
		result += digits[data[i] & 15];
	}
	return result;
}

int hex_digit(char c) {
	if (c >= '0' && c <= '9') return c - '0';
	if (c >= 'a' && c <= 'f') return c - 'a' + 10;
	if (c >= 'A' && c <= 'F') return c - 'A' + 10;
	throw std::runtime_error("bad hex digit");
}

pfc::array_t<t_uint8> unhex(const std::string& text) {
	if (text.size() % 2) throw std::runtime_error("odd hex length");
	pfc::array_t<t_uint8> result;
	result.set_size(text.size() / 2);
	for (size_t i = 0; i < text.size() / 2; ++i) {
		result[i] = static_cast<t_uint8>(hex_digit(text[2 * i]) * 16 + hex_digit(text[2 * i + 1]));
	}
	return result;
}

std::string number(long long value) {
	return std::to_string(value);
}

double now_ms() {
	LARGE_INTEGER frequency;
	LARGE_INTEGER counter;
	QueryPerformanceFrequency(&frequency);
	QueryPerformanceCounter(&counter);
	return static_cast<double>(counter.QuadPart) * 1000.0 / static_cast<double>(frequency.QuadPart);
}

std::string milliseconds(double value) {
	char text[64];
	sprintf_s(text, "%.2f", value);
	return text;
}

void CALLBACK stall_tick(HWND, UINT, UINT_PTR, DWORD) {
	const double now = now_ms();
	if (g_stall_last > 0 && now - g_stall_last > g_stall_longest) g_stall_longest = now - g_stall_last;
	g_stall_last = now;
	++g_stall_ticks;
}

const std::string& arg(const Args& args, size_t index) {
	if (index >= args.size()) throw std::runtime_error("missing argument " + number(static_cast<long long>(index)));
	return args[index];
}

size_t index_arg(const Args& args, size_t index) {
	const std::string& text = arg(args, index);
	if (text == "end") return SIZE_MAX;
	size_t used = 0;
	const unsigned long long value = std::stoull(text, &used);
	if (used != text.size()) throw std::runtime_error("not a number: " + text);
	return static_cast<size_t>(value);
}

size_t playlist_arg(const Args& args, size_t index) {
	const size_t playlist = index_arg(args, index);
	if (playlist >= playlist_manager::get()->get_playlist_count()) throw std::runtime_error("no playlist " + arg(args, index));
	return playlist;
}

void select_items(size_t playlist, const Args& args, size_t first) {
	auto manager = playlist_manager::get();
	pfc::bit_array_bittable chosen(manager->playlist_get_item_count(playlist));
	for (size_t i = first; i < args.size(); ++i) {
		const size_t item = index_arg(args, i);
		if (item >= manager->playlist_get_item_count(playlist)) throw std::runtime_error("item index out of range");
		chosen.set(item, true);
	}
	manager->playlist_set_selection(playlist, pfc::bit_array_true(), chosen);
	if (args.size() > first) manager->playlist_set_focus_item(playlist, index_arg(args, first));
}

GUID guid_arg(const Args& args, size_t index) {
	return pfc::GUID_from_text(arg(args, index).c_str());
}

std::string module_version(const wchar_t* name) {
	const HMODULE module = GetModuleHandleW(name);
	if (!module) return "not loaded";
	wchar_t path[MAX_PATH] = {};
	GetModuleFileNameW(module, path, MAX_PATH);
	std::string result = pfc::stringcvt::string_utf8_from_wide(path).get_ptr();
	DWORD ignored = 0;
	const DWORD size = GetFileVersionInfoSizeW(path, &ignored);
	if (size == 0) return result;
	std::vector<char> buffer(size);
	if (!GetFileVersionInfoW(path, 0, size, buffer.data())) return result;
	VS_FIXEDFILEINFO* info = nullptr;
	UINT length = 0;
	if (!VerQueryValueW(buffer.data(), L"\\", reinterpret_cast<void**>(&info), &length) || !info) return result;
	char text[64];
	sprintf_s(text, " %u.%u.%u.%u", HIWORD(info->dwFileVersionMS), LOWORD(info->dwFileVersionMS), HIWORD(info->dwFileVersionLS), LOWORD(info->dwFileVersionLS));
	return result + text;
}

void describe_playlist(size_t index, const Args& property_guids, size_t first_guid, bool with_entries, std::string& out) {
	auto manager = playlist_manager_v2::get();
	pfc::string8 name;
	manager->playlist_get_name(index, name);
	std::string flags;
	if (manager->get_active_playlist() == index) flags += 'a';
	if (manager->get_playing_playlist() == index) flags += 'p';
	if (manager->playlist_lock_is_present(index)) flags += 'l';
	if (autoplaylist_manager::get()->is_client_present(index)) flags += 'u';
	if (flags.empty()) flags = "-";
	std::string guid = "-";
	auto v5 = playlist_manager_v5::tryGet();
	if (v5.is_valid()) guid = pfc::print_guid(v5->playlist_get_guid(index)).get_ptr();
	out += "P\t" + number(static_cast<long long>(index)) + "\t" + escape(name.get_ptr()) + "\t" + number(static_cast<long long>(manager->playlist_get_item_count(index))) + "\t" + flags + "\t" + guid + "\n";
	for (size_t i = first_guid; i < property_guids.size(); ++i) {
		pfc::array_t<t_uint8> data;
		if (!manager->playlist_get_property(index, pfc::GUID_from_text(property_guids[i].c_str()), data)) continue;
		out += "X\t" + property_guids[i] + "\t" + hex(data.get_ptr(), data.get_size()) + "\n";
	}
	if (!with_entries) return;
	metadb_handle_list items;
	manager->playlist_get_all_items(index, items);
	for (size_t i = 0; i < items.get_count(); ++i) {
		out += "E\t" + number(items[i]->get_subsong_index()) + "\t" + escape(items[i]->get_path()) + "\n";
	}
}

class event_recorder : public playlist_callback_impl_base {
public:
	event_recorder() : playlist_callback_impl_base(~t_uint32{0}) {}

	void on_items_added(t_size playlist, t_size start, metadb_handle_list_cref data, const bit_array&) override {
		note("items_added playlist=" + number(static_cast<long long>(playlist)) + " start=" + number(static_cast<long long>(start)) + " count=" + number(static_cast<long long>(data.get_count())));
	}
	void on_items_reordered(t_size playlist, const t_size*, t_size count) override {
		note("items_reordered playlist=" + number(static_cast<long long>(playlist)) + " count=" + number(static_cast<long long>(count)));
	}
	void on_items_removing(t_size playlist, const bit_array&, t_size old_count, t_size new_count) override {
		note("items_removing playlist=" + number(static_cast<long long>(playlist)) + " old=" + number(static_cast<long long>(old_count)) + " new=" + number(static_cast<long long>(new_count)));
	}
	void on_items_removed(t_size playlist, const bit_array&, t_size old_count, t_size new_count) override {
		note("items_removed playlist=" + number(static_cast<long long>(playlist)) + " old=" + number(static_cast<long long>(old_count)) + " new=" + number(static_cast<long long>(new_count)));
	}
	void on_items_selection_change(t_size playlist, const bit_array&, const bit_array&) override {
		note("items_selection_change playlist=" + number(static_cast<long long>(playlist)));
	}
	void on_item_focus_change(t_size playlist, t_size, t_size) override {
		note("item_focus_change playlist=" + number(static_cast<long long>(playlist)));
	}
	void on_items_modified(t_size playlist, const bit_array&) override {
		note("items_modified playlist=" + number(static_cast<long long>(playlist)));
	}
	void on_items_modified_fromplayback(t_size playlist, const bit_array&, play_control::t_display_level) override {
		note("items_modified_fromplayback playlist=" + number(static_cast<long long>(playlist)));
	}
	void on_items_replaced(t_size playlist, const bit_array&, const pfc::list_base_const_t<t_on_items_replaced_entry>& data) override {
		note("items_replaced playlist=" + number(static_cast<long long>(playlist)) + " count=" + number(static_cast<long long>(data.get_count())));
	}
	void on_item_ensure_visible(t_size playlist, t_size) override {
		note("item_ensure_visible playlist=" + number(static_cast<long long>(playlist)));
	}
	void on_playlist_activate(t_size old_index, t_size new_index) override {
		note("playlist_activate old=" + number(static_cast<long long>(static_cast<ptrdiff_t>(old_index))) + " new=" + number(static_cast<long long>(static_cast<ptrdiff_t>(new_index))));
	}
	void on_playlist_created(t_size index, const char* name, t_size length) override {
		note("playlist_created index=" + number(static_cast<long long>(index)) + " name=" + escape(std::string(name, strnlen(name, length)).c_str()));
	}
	void on_playlists_reorder(const t_size*, t_size count) override {
		note("playlists_reorder count=" + number(static_cast<long long>(count)));
	}
	void on_playlists_removing(const bit_array&, t_size old_count, t_size new_count) override {
		note("playlists_removing old=" + number(static_cast<long long>(old_count)) + " new=" + number(static_cast<long long>(new_count)));
	}
	void on_playlists_removed(const bit_array&, t_size old_count, t_size new_count) override {
		note("playlists_removed old=" + number(static_cast<long long>(old_count)) + " new=" + number(static_cast<long long>(new_count)));
	}
	void on_playlist_renamed(t_size index, const char* name, t_size length) override {
		note("playlist_renamed index=" + number(static_cast<long long>(index)) + " name=" + escape(std::string(name, strnlen(name, length)).c_str()));
	}
	void on_default_format_changed() override {
		note("default_format_changed");
	}
	void on_playback_order_changed(t_size) override {
		note("playback_order_changed");
	}
	void on_playlist_locked(t_size playlist, bool locked) override {
		note("playlist_locked playlist=" + number(static_cast<long long>(playlist)) + " locked=" + number(locked ? 1 : 0));
	}

private:
	static void note(const std::string& text) {
		if (g_events.size() < 100000) g_events.push_back(text);
	}
};

std::unique_ptr<event_recorder> g_recorder;

metadb_handle_list handles_from_lines(const Args& args, size_t first) {
	metadb_handle_list list;
	auto database = metadb::get();
	for (size_t i = first; i < args.size(); ++i) {
		const size_t tab = args[i].find('\t');
		if (tab == std::string::npos) throw std::runtime_error("entry line needs subsong, tab, path");
		const t_uint32 subsong = static_cast<t_uint32>(std::stoul(args[i].substr(0, tab)));
		list.add_item(database->handle_create(args[i].substr(tab + 1).c_str(), subsong));
	}
	return list;
}

void CALLBACK close_modal(HWND, UINT, UINT_PTR timer, DWORD) {
	KillTimer(nullptr, timer);
	g_modal_timer = 0;
	const HWND box = FindWindowW(L"#32770", kModalTitle);
	if (box) PostMessageW(box, WM_CLOSE, 0, 0);
}

std::string g_load_state = "idle";
unsigned g_load_code = 0;
double g_load_started = 0;
double g_load_finished = 0;
metadb_handle_list g_load_items;

class collect_items : public playlist_loader_callback {
public:
	void on_progress(const char*) override {}
	void on_entry(const metadb_handle_ptr& item, t_entry_type, const t_filestats&, bool) override { items.add_item(item); }
	bool want_info(const metadb_handle_ptr&, t_entry_type, const t_filestats&, bool) override { return false; }
	void on_entry_info(const metadb_handle_ptr& item, t_entry_type, const t_filestats&, const file_info&, bool) override { items.add_item(item); }
	void handle_create(metadb_handle_ptr& out, const playable_location& location) override { metadb::get()->handle_create(out, location); }
	bool is_path_wanted(const char*, t_entry_type) override { return true; }
	bool want_browse_info(const metadb_handle_ptr&, t_entry_type, t_filetimestamp) override { return false; }
	void on_browse_info(const metadb_handle_ptr&, t_entry_type, const file_info&, t_filetimestamp) override {}

	metadb_handle_list items;
};

std::string utf8(const std::wstring& text) {
	if (text.empty()) return {};
	const int size = WideCharToMultiByte(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), nullptr, 0, nullptr, nullptr);
	std::string result(static_cast<size_t>(size), '\0');
	WideCharToMultiByte(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), result.data(), size, nullptr, nullptr);
	return result;
}

std::wstring without_long_prefix(const std::wstring& path) {
	return path.rfind(L"\\\\?\\", 0) == 0 ? path.substr(4) : path;
}

metadb_handle_list load_playlist_file(const std::filesystem::path& path) {
	auto callback = fb2k::service_new<collect_items>();
	playlist_loader::g_load_playlist(("file://" + utf8(without_long_prefix(path.wstring()))).c_str(), callback, fb2k::noAbort);
	return callback->items;
}

std::filesystem::path profile_folder() {
	std::string profile = core_api::get_profile_path();
	if (profile.rfind("file://", 0) == 0) profile.erase(0, 7);
	return std::filesystem::path(wide(profile));
}

t_uint32 lock_mask(const std::string& text) {
	static const std::map<std::string, t_uint32> names = {
		{"add", playlist_lock::filter_add},
		{"remove", playlist_lock::filter_remove},
		{"reorder", playlist_lock::filter_reorder},
		{"replace", playlist_lock::filter_replace},
		{"rename", playlist_lock::filter_rename},
		{"removeplaylist", playlist_lock::filter_remove_playlist},
		{"default", playlist_lock::filter_default_action},
	};
	t_uint32 mask = 0;
	size_t position = 0;
	while (position < text.size()) {
		size_t end = text.find('+', position);
		if (end == std::string::npos) end = text.size();
		const auto found = names.find(text.substr(position, end - position));
		if (found == names.end()) throw std::runtime_error("no such lock filter: " + text.substr(position, end - position));
		mask |= found->second;
		position = end + 1;
	}
	return mask;
}

class probe_lock : public playlist_lock {
public:
	probe_lock(std::string name, t_uint32 mask) : m_name(std::move(name)), m_mask(mask) {}
	bool query_items_add(t_size, const pfc::list_base_const_t<metadb_handle_ptr>&, const bit_array&) override { return allows(filter_add); }
	bool query_items_reorder(const t_size*, t_size) override { return allows(filter_reorder); }
	bool query_items_remove(const bit_array&, bool forced) override { return forced || allows(filter_remove); }
	bool query_item_replace(t_size, const metadb_handle_ptr&, const metadb_handle_ptr&) override { return allows(filter_replace); }
	bool query_playlist_rename(const char*, t_size) override { return allows(filter_rename); }
	bool query_playlist_remove() override { return allows(filter_remove_playlist); }
	bool execute_default_action(t_size) override { return false; }
	void on_playlist_index_change(t_size) override {}
	void on_playlist_remove() override {}
	void get_lock_name(pfc::string_base& out) override { out = m_name.c_str(); }
	void show_ui() override {}
	t_uint32 get_filter_mask() override { return m_mask; }
	int refusals() const { return m_refusals; }

private:
	bool allows(t_uint32 filter) {
		if ((m_mask & filter) == 0) return true;
		++m_refusals;
		return false;
	}

	std::string m_name;
	t_uint32 m_mask;
	int m_refusals = 0;
};

std::vector<service_ptr_t<probe_lock>> g_probe_locks;

std::map<std::string, Handler> make_handlers() {
	std::map<std::string, Handler> handlers;

	handlers["backups"] = [](const Args&, std::string& out) {
		const std::filesystem::path root = std::filesystem::path(L"\\\\?\\" + (profile_folder() / L"unison-backups").wstring());
		std::error_code error;
		if (!std::filesystem::is_directory(root, error)) {
			out += std::filesystem::exists(root, error) ? "R\tnot a folder\n" : "R\tnone\n";
			return;
		}
		std::vector<std::filesystem::path> folders;
		for (std::filesystem::directory_iterator it(root, error), end; !error && it != end; it.increment(error)) {
			if (it->is_directory()) folders.push_back(it->path());
			else out += "O\t" + escape(utf8(it->path().filename().wstring()).c_str()) + "\n";
		}
		std::sort(folders.begin(), folders.end());
		for (const auto& folder : folders) {
			out += "B\t" + escape(utf8(folder.filename().wstring()).c_str()) + "\n";
			std::vector<std::filesystem::path> files;
			for (std::filesystem::directory_iterator it(folder, error), end; !error && it != end; it.increment(error)) files.push_back(it->path());
			std::sort(files.begin(), files.end());
			for (const auto& file : files) {
				if (file.extension() != L".fpl") {
					out += "O\t" + escape(utf8(file.filename().wstring()).c_str()) + "\n";
					continue;
				}
				metadb_handle_list items;
				std::string problem;
				try {
					items = load_playlist_file(file);
				} catch (const std::exception& failure) {
					problem = failure.what();
				}
				out += "F\t" + escape(utf8(file.stem().wstring()).c_str()) + "\t" + number(static_cast<long long>(items.get_count())) + "\t" + (problem.empty() ? "-" : escape(problem.c_str())) + "\n";
				for (size_t i = 0; i < items.get_count(); ++i) out += "E\t" + number(items[i]->get_subsong_index()) + "\t" + escape(items[i]->get_path()) + "\n";
			}
		}
	};

	handlers["loadfile"] = [](const Args& args, std::string& out) {
		const std::filesystem::path file = profile_folder() / L"unison-backups" / wide(arg(args, 0)) / (wide(arg(args, 1)) + L".fpl");
		const metadb_handle_list items = load_playlist_file(file);
		auto manager = playlist_manager::get();
		const size_t index = manager->create_playlist(arg(args, 2).c_str(), SIZE_MAX, SIZE_MAX);
		if (index == SIZE_MAX) throw std::runtime_error("create_playlist refused");
		manager->playlist_insert_items(index, 0, items, pfc::bit_array_false());
		out += number(static_cast<long long>(index)) + "\t" + number(static_cast<long long>(items.get_count())) + "\n";
	};

	handlers["makefolder"] = [](const Args& args, std::string& out) {
		const std::filesystem::path path = profile_folder() / L"unison-backups" / wide(arg(args, 0));
		std::error_code error;
		std::filesystem::create_directories(path, error);
		if (args.size() > 1) {
			std::ofstream file(path / wide(arg(args, 1)), std::ios::binary | std::ios::trunc);
			file << "kept";
		}
		out += error ? "failed\n" : "made\n";
	};

	handlers["blockbackups"] = [](const Args& args, std::string& out) {
		const std::filesystem::path root = profile_folder() / L"unison-backups";
		std::error_code error;
		if (arg(args, 0) == "on") {
			std::ofstream file(root, std::ios::binary | std::ios::trunc);
			file << "in the way";
			out += std::filesystem::is_regular_file(root, error) ? "blocked\n" : "failed\n";
		} else {
			std::filesystem::remove(root, error);
			out += std::filesystem::exists(root, error) ? "failed\n" : "free\n";
		}
	};

	handlers["loadinfo"] = [](const Args& args, std::string& out) {
		if (arg(args, 0) == "start") {
			g_load_items.remove_all();
			playlist_manager::get()->playlist_get_all_items(playlist_arg(args, 1), g_load_items);
			g_load_state = "running";
			g_load_started = now_ms();
			auto done = fb2k::makeCompletionNotify([](unsigned code) {
				g_load_code = code;
				g_load_finished = now_ms();
				g_load_state = "done";
			});
			const std::string mode = args.size() > 2 ? args[2] : "default";
			t_uint32 flags = metadb_io_v2::op_flag_background | metadb_io_v2::op_flag_delay_ui | metadb_io_v2::op_flag_no_errors;
			if (mode == "silent") flags |= metadb_io_v2::op_flag_silent;
			if (mode != "spawn") {
				metadb_io_v2::get()->load_info_async(g_load_items, metadb_io::load_info_default, core_api::get_main_window(), flags, done);
				return;
			}
			auto task = metadb_io_v4::get()->spawn_load_info(g_load_items, metadb_io::load_info_default, flags, done);
			if (task.is_empty()) {
				g_load_state = "done";
				g_load_finished = now_ms();
				out += "spawn\tnothing to do\n";
				return;
			}
			task->on_init(core_api::get_main_window());
			fb2k::splitTask([task] {
				bool aborted = false;
				try {
					threaded_process_status status;
					task->run(status, fb2k::mainAborter());
				} catch (...) {
					aborted = true;
				}
				fb2k::inMainThread([task, aborted] {
					task->on_done(core_api::get_main_window(), aborted);
				});
			});
			return;
		}
		size_t loaded = 0;
		for (size_t i = 0; i < g_load_items.get_count(); ++i) if (g_load_items[i]->is_info_loaded()) ++loaded;
		const double end = g_load_state == "done" ? g_load_finished : now_ms();
		out += "state\t" + g_load_state + "\n";
		out += "code\t" + number(g_load_code) + "\n";
		out += "items\t" + number(static_cast<long long>(g_load_items.get_count())) + "\n";
		out += "loaded\t" + number(static_cast<long long>(loaded)) + "\n";
		out += "elapsed_ms\t" + milliseconds(end - g_load_started) + "\n";
	};

	handlers["duplicate"] = [](const Args& args, std::string& out) {
		auto manager = playlist_manager_v4::get();
		const size_t source = playlist_arg(args, 0);
		metadb_handle_list items;
		manager->playlist_get_all_items(source, items);
		pfc::array_t<t_uint8, pfc::alloc_fast_aggressive> side;
		{
			stream_writer_buffer_append_ref_t<pfc::array_t<t_uint8, pfc::alloc_fast_aggressive>> writer(side);
			manager->playlist_get_sideinfo(source, &writer, fb2k::noAbort);
		}
		stream_reader_memblock_ref reader(side);
		const size_t index = manager->create_playlist_ex(arg(args, 1).c_str(), SIZE_MAX, SIZE_MAX, items, &reader, fb2k::noAbort);
		if (index == SIZE_MAX) throw std::runtime_error("create_playlist_ex refused");
		out += number(static_cast<long long>(index)) + "\tsideinfo_bytes\t" + number(static_cast<long long>(side.get_size())) + "\n";
	};

	handlers["info"] = [](const Args&, std::string& out) {
		out += std::string("core\t") + core_version_info::g_get_version_string() + "\n";
		out += std::string("version\t") + core_version_info_v2::get()->get_version_as_text() + "\n";
		out += std::string("is_v2\t") + (core_version_info_v2::get()->test_version(2, 0, 0, 0) ? "1" : "0") + "\n";
		out += "bits\t" + number(sizeof(void*) * 8) + "\n";
		out += "pid\t" + number(GetCurrentProcessId()) + "\n";
		out += std::string("profile\t") + core_api::get_profile_path() + "\n";
		out += std::string("portable\t") + (core_api::is_portable_mode_enabled() ? "1" : "0") + "\n";
		out += std::string("main_thread\t") + (core_api::is_main_thread() ? "1" : "0") + "\n";
		out += "msvcp140\t" + module_version(L"msvcp140.dll") + "\n";
		out += "vcruntime140\t" + module_version(L"vcruntime140.dll") + "\n";
		out += "modal_depth\t" + number(g_modal_depth) + "\n";
	};

	handlers["titles"] = [](const Args& args, std::string& out) {
		const size_t playlist = playlist_arg(args, 0);
		titleformat_object::ptr script;
		titleformat_compiler::get()->compile_safe(script, arg(args, 1).c_str());
		metadb_handle_list items;
		playlist_manager::get()->playlist_get_all_items(playlist, items);
		for (size_t i = 0; i < items.get_count(); ++i) {
			pfc::string8 text;
			items[i]->format_title(nullptr, text, script, nullptr);
			out += "T\t" + escape(text.get_ptr()) + "\n";
		}
	};

	handlers["components"] = [](const Args&, std::string& out) {
		for (auto entry : componentversion::enumerate()) {
			pfc::string8 file;
			pfc::string8 name;
			pfc::string8 version;
			entry->get_file_name(file);
			entry->get_component_name(name);
			entry->get_component_version(version);
			out += std::string(file.get_ptr()) + "\t" + name.get_ptr() + "\t" + version.get_ptr() + "\n";
		}
	};

	handlers["list"] = [](const Args& args, std::string& out) {
		const size_t count = playlist_manager::get()->get_playlist_count();
		for (size_t i = 0; i < count; ++i) describe_playlist(i, args, 0, false, out);
	};

	handlers["dump"] = [](const Args& args, std::string& out) {
		const size_t count = playlist_manager::get()->get_playlist_count();
		for (size_t i = 0; i < count; ++i) describe_playlist(i, args, 0, true, out);
	};

	handlers["create"] = [](const Args& args, std::string& out) {
		const size_t at = args.size() > 1 ? index_arg(args, 1) : SIZE_MAX;
		const size_t index = playlist_manager::get()->create_playlist(arg(args, 0).c_str(), SIZE_MAX, at);
		if (index == SIZE_MAX) throw std::runtime_error("create_playlist refused");
		out += number(static_cast<long long>(index)) + "\n";
	};

	handlers["rename"] = [](const Args& args, std::string&) {
		if (!playlist_manager::get()->playlist_rename(playlist_arg(args, 0), arg(args, 1).c_str(), SIZE_MAX)) throw std::runtime_error("playlist_rename refused");
	};

	handlers["remove"] = [](const Args& args, std::string&) {
		if (!playlist_manager::get()->remove_playlist(playlist_arg(args, 0))) throw std::runtime_error("remove_playlist refused");
	};

	handlers["activate"] = [](const Args& args, std::string&) {
		playlist_manager::get()->set_active_playlist(playlist_arg(args, 0));
	};

	handlers["additems"] = [](const Args& args, std::string& out) {
		const size_t playlist = playlist_arg(args, 0);
		auto manager = playlist_manager::get();
		size_t base = index_arg(args, 1);
		if (base == SIZE_MAX) base = manager->playlist_get_item_count(playlist);
		const metadb_handle_list list = handles_from_lines(args, 2);
		const double start = now_ms();
		const size_t at = manager->playlist_insert_items(playlist, base, list, pfc::bit_array_false());
		if (at == SIZE_MAX) throw std::runtime_error("playlist_insert_items refused");
		out += "inserted\t" + number(static_cast<long long>(list.get_count())) + "\tms\t" + milliseconds(now_ms() - start) + "\n";
	};

	handlers["additemsfile"] = [](const Args& args, std::string& out) {
		const size_t playlist = playlist_arg(args, 0);
		auto manager = playlist_manager::get();
		size_t base = index_arg(args, 1);
		if (base == SIZE_MAX) base = manager->playlist_get_item_count(playlist);
		std::ifstream file(std::filesystem::path(wide(arg(args, 2))), std::ios::binary);
		if (!file) throw std::runtime_error("cannot open list file");
		metadb_handle_list list;
		auto database = metadb::get();
		std::string line;
		const double made = now_ms();
		while (std::getline(file, line)) {
			while (!line.empty() && (line.back() == '\r' || line.back() == '\n')) line.pop_back();
			if (!line.empty()) list.add_item(database->handle_create(line.c_str(), 0));
		}
		const double start = now_ms();
		const size_t at = manager->playlist_insert_items(playlist, base, list, pfc::bit_array_false());
		if (at == SIZE_MAX) throw std::runtime_error("playlist_insert_items refused");
		out += "inserted\t" + number(static_cast<long long>(list.get_count())) + "\thandles_ms\t" + milliseconds(start - made) + "\tinsert_ms\t" + milliseconds(now_ms() - start) + "\n";
	};

	handlers["removeitems"] = [](const Args& args, std::string&) {
		const size_t playlist = playlist_arg(args, 0);
		if (!playlist_manager::get()->playlist_remove_items(playlist, pfc::bit_array_range(index_arg(args, 1), index_arg(args, 2)))) throw std::runtime_error("playlist_remove_items refused");
	};

	handlers["clear"] = [](const Args& args, std::string&) {
		playlist_manager::get()->playlist_clear(playlist_arg(args, 0));
	};

	handlers["moveitem"] = [](const Args& args, std::string&) {
		const size_t playlist = playlist_arg(args, 0);
		auto manager = playlist_manager::get();
		const size_t count = manager->playlist_get_item_count(playlist);
		const size_t from = index_arg(args, 1);
		const size_t to = index_arg(args, 2);
		if (from >= count || to >= count) throw std::runtime_error("item index out of range");
		std::vector<size_t> order;
		for (size_t i = 0; i < count; ++i) if (i != from) order.push_back(i);
		order.insert(order.begin() + static_cast<ptrdiff_t>(to), from);
		if (!manager->playlist_reorder_items(playlist, order.data(), count)) throw std::runtime_error("playlist_reorder_items refused");
	};

	handlers["reverse"] = [](const Args& args, std::string&) {
		const size_t playlist = playlist_arg(args, 0);
		auto manager = playlist_manager::get();
		const size_t count = manager->playlist_get_item_count(playlist);
		std::vector<size_t> order(count);
		for (size_t i = 0; i < count; ++i) order[i] = count - 1 - i;
		if (!manager->playlist_reorder_items(playlist, order.data(), count)) throw std::runtime_error("playlist_reorder_items refused");
	};

	handlers["sort"] = [](const Args& args, std::string&) {
		if (!playlist_manager::get()->playlist_sort_by_format(playlist_arg(args, 0), arg(args, 1).c_str(), false)) throw std::runtime_error("playlist_sort_by_format refused");
	};

	handlers["moveplaylist"] = [](const Args& args, std::string&) {
		auto manager = playlist_manager::get();
		const size_t count = manager->get_playlist_count();
		const size_t from = playlist_arg(args, 0);
		const size_t to = playlist_arg(args, 1);
		std::vector<size_t> order;
		for (size_t i = 0; i < count; ++i) if (i != from) order.push_back(i);
		order.insert(order.begin() + static_cast<ptrdiff_t>(to), from);
		if (!manager->reorder(order.data(), count)) throw std::runtime_error("reorder refused");
	};

	handlers["undobackup"] = [](const Args& args, std::string&) {
		playlist_manager::get()->playlist_undo_backup(playlist_arg(args, 0));
	};

	handlers["undo"] = [](const Args& args, std::string&) {
		if (!playlist_manager::get()->playlist_undo_restore(playlist_arg(args, 0))) throw std::runtime_error("playlist_undo_restore refused");
	};

	handlers["setprop"] = [](const Args& args, std::string&) {
		const size_t playlist = playlist_arg(args, 0);
		const pfc::array_t<t_uint8> data = unhex(arg(args, 2));
		playlist_manager_v2::get()->playlist_set_property(playlist, guid_arg(args, 1), data);
	};

	handlers["getprop"] = [](const Args& args, std::string& out) {
		pfc::array_t<t_uint8> data;
		if (!playlist_manager_v2::get()->playlist_get_property(playlist_arg(args, 0), guid_arg(args, 1), data)) {
			out += "absent\n";
			return;
		}
		out += "present\t" + hex(data.get_ptr(), data.get_size()) + "\n";
	};

	handlers["removeprop"] = [](const Args& args, std::string& out) {
		out += playlist_manager_v2::get()->playlist_remove_property(playlist_arg(args, 0), guid_arg(args, 1)) ? "removed\n" : "absent\n";
	};

	handlers["probelock"] = [](const Args& args, std::string& out) {
		auto lock = fb2k::service_new<probe_lock>(arg(args, 1), args.size() > 2 ? lock_mask(args[2]) : 0);
		const bool installed = playlist_manager::get()->playlist_lock_install(playlist_arg(args, 0), lock);
		if (installed) g_probe_locks.push_back(lock);
		out += installed ? "installed\n" : "refused\n";
	};

	handlers["probeunlock"] = [](const Args& args, std::string& out) {
		const size_t playlist = playlist_arg(args, 0);
		int removed = 0;
		int refusals = 0;
		for (auto& lock : g_probe_locks) {
			if (!lock.is_valid() || !playlist_manager::get()->playlist_lock_uninstall(playlist, lock)) continue;
			++removed;
			refusals += lock->refusals();
		}
		out += "removed\t" + number(removed) + "\nrefusals\t" + number(refusals) + "\n";
	};

	handlers["saveconfig"] = [](const Args&, std::string& out) {
		const double start = now_ms();
		const bool result = standard_commands::main_saveconfig();
		out += std::string("returned\t") + (result ? "1" : "0") + "\tms\t" + milliseconds(now_ms() - start) + "\tmodal_depth\t" + number(g_modal_depth) + "\n";
	};

	handlers["autoplaylist"] = [](const Args& args, std::string&) {
		autoplaylist_manager::get()->add_client_simple(arg(args, 1).c_str(), "", playlist_arg(args, 0), 0);
	};

	handlers["elements"] = [](const Args&, std::string& out) {
		for (auto element : ui_element::enumerate()) {
			pfc::string8 name;
			element->get_name(name);
			out += std::string("E\t") + pfc::print_guid(element->get_guid()).get_ptr() + "\t" + name.get_ptr() + "\n";
		}
	};

	handlers["copyelement"] = [](const Args& args, std::string& out) {
		ui_element::ptr element;
		if (!service_by_guid(element, guid_arg(args, 0))) throw std::runtime_error("no such ui element");
		ui_element_common_methods::get()->copy(element->get_default_configuration());
		out += "copied\n";
	};

	handlers["preferences"] = [](const Args& args, std::string&) {
		const GUID page = guid_arg(args, 0);
		fb2k::inMainThread([page] {
			ui_control::get()->show_preferences(page);
		});
	};

	handlers["mainmenu"] = [](const Args& args, std::string& out) {
		const bool result = standard_commands::run_main(guid_arg(args, 0));
		out += std::string("returned\t") + (result ? "1" : "0") + "\n";
	};

	handlers["setplaying"] = [](const Args& args, std::string&) {
		playlist_manager::get()->set_playing_playlist(playlist_arg(args, 0));
	};

	handlers["play"] = [](const Args& args, std::string& out) {
		const bool started = playlist_manager::get()->playlist_execute_default_action(playlist_arg(args, 0), index_arg(args, 1));
		out += std::string("started\t") + (started ? "1" : "0") + "\n";
	};

	handlers["next"] = [](const Args&, std::string&) {
		playback_control::get()->next();
	};

	handlers["playingitem"] = [](const Args&, std::string& out) {
		size_t playlist = SIZE_MAX;
		size_t item = SIZE_MAX;
		const bool known = playlist_manager::get()->get_playing_item_location(&playlist, &item);
		out += "playlist\t" + (known ? number(static_cast<long long>(playlist)) : std::string("none")) + "\n";
		out += "item\t" + (known ? number(static_cast<long long>(item)) : std::string("none")) + "\n";
		metadb_handle_ptr now;
		out += std::string("path\t") + (playback_control::get()->get_now_playing(now) ? escape(now->get_path()) : std::string("none")) + "\n";
	};

	handlers["nulloutput"] = [](const Args&, std::string& out) {
		outputCoreConfig_t config = output_manager_v2::get()->getCoreConfig();
		config.m_output = output_id_null;
		config.m_device = pfc::guid_null;
		output_manager_v2::get()->setCoreConfig(config);
		out += "set\n";
	};

	handlers["select"] = [](const Args& args, std::string&) {
		select_items(playlist_arg(args, 0), args, 1);
	};

	handlers["selected"] = [](const Args& args, std::string& out) {
		const size_t playlist = playlist_arg(args, 0);
		auto manager = playlist_manager::get();
		const size_t focus = manager->playlist_get_focus_item(playlist);
		out += "focus\t" + (focus == SIZE_MAX ? std::string("none") : number(static_cast<long long>(focus))) + "\n";
		std::string selected;
		const size_t count = manager->playlist_get_item_count(playlist);
		for (size_t i = 0; i < count; ++i) if (manager->playlist_is_item_selected(playlist, i)) selected += (selected.empty() ? "" : ",") + number(static_cast<long long>(i));
		out += "selected\t" + (selected.empty() ? std::string("none") : selected) + "\n";
	};

	handlers["byhand"] = [](const Args& args, std::string& out) {
		const size_t playlist = playlist_arg(args, 0);
		const std::string& what = arg(args, 1);
		auto manager = playlist_manager::get();
		manager->set_active_playlist(playlist);
		if (what == "undo" || what == "redo") {
			const auto flags = [manager, playlist] { return std::make_pair(manager->playlist_is_undo_available(playlist), manager->playlist_is_redo_available(playlist)); };
			const auto before = flags();
			GUID command = {};
			if (!mainmenu_commands::g_find_by_name(what == "undo" ? "Undo" : "Redo", command)) throw std::runtime_error("the menu has no such command: " + what);
			if (!standard_commands::run_main(command)) throw std::runtime_error("the menu command did not run: " + what);
			const auto after = flags();
			out += std::string("before\tundo ") + (before.first ? "1" : "0") + " redo " + (before.second ? "1" : "0") + "\n";
			out += std::string("after\tundo ") + (after.first ? "1" : "0") + " redo " + (after.second ? "1" : "0") + "\n";
			if (before == after) throw std::runtime_error("the menu command changed nothing: " + what + ", undo " + (after.first ? "1" : "0") + ", redo " + (after.second ? "1" : "0"));
			return;
		}
		select_items(playlist, args, 2);
		manager->playlist_undo_backup(playlist);
		if (what == "remove") manager->playlist_remove_selection(playlist, false);
		else if (what == "up") manager->playlist_move_selection(playlist, -1);
		else if (what == "down") manager->playlist_move_selection(playlist, 1);
		else throw std::runtime_error("no such edit: " + what);
		out += "done\n";
	};

	handlers["dropfiles"] = [](const Args& args, std::string& out) {
		const HWND window = reinterpret_cast<HWND>(static_cast<uintptr_t>(index_arg(args, 0)));
		HWND holder = window;
		auto* target = static_cast<IDropTarget*>(GetPropW(holder, L"OleDropTargetInterface"));
		while (!target && holder) {
			holder = GetParent(holder);
			if (holder) target = static_cast<IDropTarget*>(GetPropW(holder, L"OleDropTargetInterface"));
		}
		if (!target) throw std::runtime_error("that window takes no drops");
		pfc::com_ptr_t<IShellItem> item;
		pfc::com_ptr_t<IDataObject> data;
		const pfc::stringcvt::string_wide_from_utf8 path(arg(args, 3).c_str());
		if (FAILED(SHCreateItemFromParsingName(path.get_ptr(), nullptr, IID_PPV_ARGS(item.receive_ptr())))) throw std::runtime_error("no such file or folder");
		if (FAILED(item->BindToHandler(nullptr, BHID_DataObject, IID_PPV_ARGS(data.receive_ptr())))) throw std::runtime_error("no data object for it");
		const POINTL point = {static_cast<LONG>(index_arg(args, 1)), static_cast<LONG>(index_arg(args, 2))};
		DWORD effect = DROPEFFECT_COPY | DROPEFFECT_MOVE | DROPEFFECT_LINK;
		if (FAILED(target->DragEnter(data.get_ptr(), MK_LBUTTON, point, &effect))) throw std::runtime_error("DragEnter failed");
		target->DragOver(MK_LBUTTON, point, &effect);
		const DWORD offered = effect;
		effect = DROPEFFECT_COPY | DROPEFFECT_MOVE | DROPEFFECT_LINK;
		const HRESULT result = target->Drop(data.get_ptr(), 0, point, &effect);
		out += "offered\t" + number(static_cast<long long>(offered)) + "\nresult\t" + number(static_cast<long long>(result)) + "\neffect\t" + number(static_cast<long long>(effect)) + "\n";
	};

	handlers["infoloaded"] = [](const Args& args, std::string& out) {
		metadb_handle_list items;
		playlist_manager::get()->playlist_get_all_items(playlist_arg(args, 0), items);
		size_t loaded = 0;
		for (size_t i = 0; i < items.get_count(); ++i) if (items[i]->is_info_loaded()) ++loaded;
		out += "items\t" + number(static_cast<long long>(items.get_count())) + "\n";
		out += "loaded\t" + number(static_cast<long long>(loaded)) + "\n";
	};

	handlers["stop"] = [](const Args&, std::string&) {
		playback_control::get()->stop();
	};

	handlers["playback"] = [](const Args&, std::string& out) {
		auto control = playback_control::get();
		out += std::string("playing\t") + (control->is_playing() ? "1" : "0") + "\n";
		out += std::string("paused\t") + (control->is_paused() ? "1" : "0") + "\n";
		const size_t playing = playlist_manager::get()->get_playing_playlist();
		out += "playlist\t" + (playing == SIZE_MAX ? std::string("none") : number(static_cast<long long>(playing))) + "\n";
	};

	handlers["menunames"] = [](const Args&, std::string& out) {
		pfc::string8 name;
		for (auto commands : mainmenu_commands::enumerate()) {
			const t_uint32 count = commands->get_command_count();
			for (t_uint32 i = 0; i < count; ++i) {
				commands->get_name(i, name);
				out += std::string("C\t") + name.get_ptr() + "\t" + pfc::print_guid(commands->get_command(i)).get_ptr() + "\n";
			}
		}
	};

	handlers["mainmenuname"] = [](const Args& args, std::string& out) {
		GUID command = {};
		if (!mainmenu_commands::g_find_by_name(arg(args, 0).c_str(), command)) throw std::runtime_error("no main menu command with that name");
		out += std::string("found\t") + pfc::print_guid(command).get_ptr() + "\n";
		fb2k::inMainThread([command] { standard_commands::run_main(command); });
	};

	handlers["recycler"] = [](const Args&, std::string& out) {
		auto manager = playlist_manager_v3::get();
		const size_t count = manager->recycler_get_count();
		for (size_t i = 0; i < count; ++i) {
			pfc::string8 name;
			manager->recycler_get_name(i, name);
			metadb_handle_list items;
			manager->recycler_get_content(i, items);
			out += number(static_cast<long long>(i)) + "\t" + number(manager->recycler_get_id(i)) + "\t" + number(static_cast<long long>(items.get_count())) + "\t" + escape(name.get_ptr()) + "\n";
		}
	};

	handlers["restore"] = [](const Args& args, std::string&) {
		auto manager = playlist_manager_v3::get();
		const size_t which = index_arg(args, 0);
		if (which >= manager->recycler_get_count()) throw std::runtime_error("no such recycler entry");
		manager->recycler_restore(which);
	};

	handlers["events"] = [](const Args& args, std::string& out) {
		const std::string mode = args.empty() ? "read" : args[0];
		if (mode == "on") {
			if (!g_recorder) g_recorder = std::make_unique<event_recorder>();
			g_events.clear();
		} else if (mode == "off") {
			g_recorder.reset();
		} else {
			for (const std::string& line : g_events) out += line + "\n";
			g_events.clear();
		}
	};

	handlers["console"] = [](const Args& args, std::string& out) {
		AcquireSRWLockExclusive(&g_console_lock);
		const std::vector<std::string> lines = g_console_lines;
		if (!args.empty() && args[0] == "clear") g_console_lines.clear();
		ReleaseSRWLockExclusive(&g_console_lock);
		for (const std::string& line : lines) out += "L\t" + escape(line.c_str()) + "\n";
		out += "count\t" + number(static_cast<long long>(lines.size())) + "\n";
	};

	handlers["advconfig"] = [](const Args& args, std::string& out) {
		const GUID wanted = guid_arg(args, 0);
		for (auto entry : advconfig_entry::enumerate()) {
			if (entry->get_guid() != wanted) continue;
			advconfig_entry_checkbox::ptr box;
			advconfig_entry_string::ptr text;
			const bool writing = args.size() > 1;
			if (entry->cast(box)) {
				if (writing) box->set_state(args[1] == "1");
				out += std::string("value\t") + (box->get_state() ? "1" : "0") + "\n";
			} else if (entry->cast(text)) {
				if (writing) text->set_state(args[1].c_str());
				pfc::string8 now;
				text->get_state(now);
				out += std::string("value\t") + now.get_ptr() + "\n";
			} else {
				throw std::runtime_error("that advanced setting is neither a checkbox nor a text field");
			}
			if (writing) out += "set\n";
			return;
		}
		throw std::runtime_error("no such advanced setting");
	};

	handlers["stall"] = [](const Args& args, std::string& out) {
		const std::string mode = args.empty() ? "read" : args[0];
		if (mode == "start") {
			if (g_stall_timer) KillTimer(nullptr, g_stall_timer);
			g_stall_last = 0;
			g_stall_longest = 0;
			g_stall_ticks = 0;
			g_stall_timer = SetTimer(nullptr, 0, 10, &stall_tick);
			return;
		}
		out += "longest_ms\t" + milliseconds(g_stall_longest) + "\tticks\t" + number(g_stall_ticks) + "\n";
		if (mode == "stop" && g_stall_timer) {
			KillTimer(nullptr, g_stall_timer);
			g_stall_timer = 0;
		}
	};

	handlers["modalbox"] = [](const Args& args, std::string&) {
		const UINT duration = static_cast<UINT>(index_arg(args, 0));
		const bool scoped = args.size() > 1 && args[1] == "scoped";
		fb2k::inMainThread([duration, scoped] {
			if (g_modal_timer) return;
			g_modal_timer = SetTimer(nullptr, 0, duration, &close_modal);
			++g_modal_depth;
			if (scoped) {
				modal_dialog_scope scope(core_api::get_main_window());
				MessageBoxW(core_api::get_main_window(), L"Test driver modal box.", kModalTitle, MB_OK);
			} else {
				MessageBoxW(core_api::get_main_window(), L"Test driver modal box.", kModalTitle, MB_OK);
			}
			--g_modal_depth;
		});
	};

	return handlers;
}

std::string run_command(const std::string& text) {
	static const std::map<std::string, Handler> handlers = make_handlers();
	Args lines;
	size_t position = 0;
	while (position <= text.size()) {
		size_t end = text.find('\n', position);
		if (end == std::string::npos) end = text.size();
		std::string line = text.substr(position, end - position);
		if (!line.empty() && line.back() == '\r') line.pop_back();
		lines.push_back(line);
		position = end + 1;
	}
	while (!lines.empty() && lines.back().empty()) lines.pop_back();
	if (lines.empty()) return "error\tempty command\n";
	if (lines[0].size() >= 3 && static_cast<unsigned char>(lines[0][0]) == 0xEF && static_cast<unsigned char>(lines[0][1]) == 0xBB && static_cast<unsigned char>(lines[0][2]) == 0xBF) lines[0].erase(0, 3);
	const auto found = handlers.find(lines[0]);
	if (found == handlers.end()) return "error\tunknown command " + lines[0] + "\n";
	const Args args(lines.begin() + 1, lines.end());
	std::string body;
	const double start = now_ms();
	try {
		found->second(args, body);
	} catch (const std::exception& error) {
		return std::string("error\t") + error.what() + "\n";
	} catch (...) {
		return "error\tan exception that is not a std::exception\n";
	}
	return "ok\t" + milliseconds(now_ms() - start) + "\n" + body;
}

void append_console(const std::string& line) {
	if (g_console_file == INVALID_HANDLE_VALUE) return;
	const std::string text = line + "\n";
	DWORD written = 0;
	WriteFile(g_console_file, text.data(), static_cast<DWORD>(text.size()), &written, nullptr);
}

constexpr DWORD kCppException = 0xE06D7363;
constexpr DWORD kNoFaults[] = {0x406D1388, 0x40010006, 0x4001000A};
constexpr int kMostFaults = 40;
constexpr std::size_t kStackRead = 16384;
constexpr int kMostPlaces = 90;

struct FaultText {
	char text[24000];
	int used = 0;

	void add(const char* format, ...) {
		va_list values;
		va_start(values, format);
		const int written = _vsnprintf_s(text + used, sizeof(text) - used, _TRUNCATE, format, values);
		va_end(values);
		used = written < 0 ? static_cast<int>(strlen(text)) : used + written;
	}

	bool add_place(const void* address, bool only_code) {
		MEMORY_BASIC_INFORMATION about = {};
		if (VirtualQuery(address, &about, sizeof(about)) == 0 || about.State != MEM_COMMIT || about.Type != MEM_IMAGE) return false;
		if (only_code && !(about.Protect & (PAGE_EXECUTE | PAGE_EXECUTE_READ | PAGE_EXECUTE_READWRITE | PAGE_EXECUTE_WRITECOPY))) return false;
		wchar_t path[MAX_PATH] = {};
		K32GetMappedFileNameW(GetCurrentProcess(), const_cast<void*>(address), path, MAX_PATH);
		const wchar_t* const name = wcsrchr(path, L'\\');
		add("\t%ls+%zX", name ? name + 1 : path, reinterpret_cast<std::size_t>(address) - reinterpret_cast<std::size_t>(about.AllocationBase));
		return true;
	}
};

const char* thrown_type(const EXCEPTION_RECORD& thrown) {
	if (thrown.NumberParameters < 3 || thrown.ExceptionInformation[2] == 0) return "(thrown again)";
	const std::size_t base = thrown.NumberParameters > 3 ? static_cast<std::size_t>(thrown.ExceptionInformation[3]) : 0;
	const auto at = [base](int offset) { return reinterpret_cast<const int*>(base + static_cast<unsigned>(offset)); };
	const int* const info = reinterpret_cast<const int*>(thrown.ExceptionInformation[2]);
	const int* const types = at(info[3]);
	const int* const first = at(types[1]);
	return reinterpret_cast<const char*>(at(first[1])) + 2 * sizeof(void*);
}

LONG CALLBACK on_fault(EXCEPTION_POINTERS* fault) {
	const DWORD code = fault->ExceptionRecord->ExceptionCode;
	static std::atomic<int> noted = 0;
	const bool closing = core_api::is_shutting_down();
	const bool ordinary = code == kCppException && !closing;
	if (g_fault_file == INVALID_HANDLE_VALUE || ordinary || std::find(std::begin(kNoFaults), std::end(kNoFaults), code) != std::end(kNoFaults) || noted.fetch_add(1) >= kMostFaults) return EXCEPTION_CONTINUE_SEARCH;
	static FaultText out;
	static SRWLOCK lock = SRWLOCK_INIT;
	AcquireSRWLockExclusive(&lock);
	SYSTEMTIME now = {};
	GetLocalTime(&now);
	out.used = 0;
	out.add("%02u:%02u:%02u.%03u process %lu thread %lu%s: %08lX at", now.wHour, now.wMinute, now.wSecond, now.wMilliseconds, GetCurrentProcessId(), GetCurrentThreadId(), g_quitting ? ", after on_quit" : closing ? ", closing" : "", code);
	if (!out.add_place(fault->ExceptionRecord->ExceptionAddress, false)) out.add("\t%p", fault->ExceptionRecord->ExceptionAddress);
	for (DWORD i = 0; i < fault->ExceptionRecord->NumberParameters && i < 4; ++i) out.add(" [%zX]", static_cast<std::size_t>(fault->ExceptionRecord->ExceptionInformation[i]));
	if (code == kCppException) out.add("\t%s", thrown_type(*fault->ExceptionRecord));
	out.add("\n");
#ifdef _WIN64
	const std::size_t top = static_cast<std::size_t>(fault->ContextRecord->Rsp);
#else
	const std::size_t top = static_cast<std::size_t>(fault->ContextRecord->Esp);
#endif
	MEMORY_BASIC_INFORMATION stack = {};
	if (VirtualQuery(reinterpret_cast<const void*>(top), &stack, sizeof(stack)) != 0 && stack.State == MEM_COMMIT) {
		const std::size_t end = (std::min<std::size_t>)(reinterpret_cast<std::size_t>(stack.BaseAddress) + stack.RegionSize, top + kStackRead);
		int places = 0;
		for (std::size_t at = top; at + sizeof(void*) <= end && places < kMostPlaces; at += sizeof(void*)) {
			if (!out.add_place(*reinterpret_cast<const void* const*>(at), true)) continue;
			out.add("\n");
			++places;
		}
	}
	DWORD written = 0;
	WriteFile(g_fault_file, out.text, static_cast<DWORD>(out.used), &written, nullptr);
	ReleaseSRWLockExclusive(&lock);
	return EXCEPTION_CONTINUE_SEARCH;
}

void record_faults() {
	g_fault_file = CreateFileW((g_folder / L"faults.log").c_str(), FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL | FILE_FLAG_WRITE_THROUGH, nullptr);
	HMODULE self = nullptr;
	GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_PIN | GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS, reinterpret_cast<LPCWSTR>(&on_fault), &self);
	AddVectoredExceptionHandler(1, &on_fault);
}

void open_console_file() {
	AcquireSRWLockExclusive(&g_console_lock);
	g_console_file = CreateFileW((g_folder / L"console.log").c_str(), FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
	append_console("S\t" + number(GetCurrentProcessId()));
	for (const std::string& line : g_console_lines) append_console("L\t" + escape(line.c_str()));
	ReleaseSRWLockExclusive(&g_console_lock);
}

void poll() {
	if (g_busy) return;
	g_busy = true;
	std::vector<std::filesystem::path> commands;
	std::error_code error;
	for (std::filesystem::directory_iterator it(g_folder, error), end; !error && it != end; it.increment(error)) {
		if (it->path().extension() == L".cmd") commands.push_back(it->path());
	}
	std::sort(commands.begin(), commands.end());
	static std::set<std::filesystem::path> answered;
	for (const auto& command : commands) {
		if (answered.count(command)) {
			std::filesystem::remove(command, error);
			continue;
		}
		std::string text;
		{
			std::ifstream file(command, std::ios::binary);
			text.assign(std::istreambuf_iterator<char>(file), std::istreambuf_iterator<char>());
		}
		if (text.empty()) continue;
		answered.insert(command);
		const std::string reply = run_command(text);
		std::filesystem::path partial = command;
		partial.replace_extension(L".partial");
		std::filesystem::path result = command;
		result.replace_extension(L".out");
		{
			std::ofstream file(partial, std::ios::binary | std::ios::trunc);
			file.write(reply.data(), static_cast<std::streamsize>(reply.size()));
		}
		MoveFileExW(partial.c_str(), result.c_str(), MOVEFILE_REPLACE_EXISTING);
		std::filesystem::remove(command, error);
	}
	g_busy = false;
}

void CALLBACK on_poll_timer(HWND, UINT, UINT_PTR, DWORD) {
	try {
		poll();
	} catch (...) {
		g_busy = false;
	}
}

class driver_initquit : public initquit {
public:
	void on_init() override {
		std::string profile = core_api::get_profile_path();
		if (profile.rfind("file://", 0) == 0) profile.erase(0, 7);
		g_folder = std::filesystem::path(wide(profile)) / L"unison-testdriver";
		std::error_code error;
		std::filesystem::create_directories(g_folder, error);
		record_faults();
		open_console_file();
		g_poll_timer = SetTimer(nullptr, 0, 100, &on_poll_timer);
		std::ofstream ready(g_folder / L"ready", std::ios::binary | std::ios::trunc);
		ready << GetCurrentProcessId();
	}
	void on_quit() override {
		g_quitting = true;
		if (g_poll_timer) KillTimer(nullptr, g_poll_timer);
		g_poll_timer = 0;
		g_recorder.reset();
		g_load_items.remove_all();
		std::error_code error;
		std::filesystem::remove(g_folder / L"ready", error);
	}
};

FB2K_SERVICE_FACTORY(driver_initquit);

class console_capture : public console_receiver {
public:
	void print(const char* message, t_size length) override {
		const std::string line(message, pfc::strlen_max(message, length));
		if (line.find("Unison") == std::string::npos) return;
		AcquireSRWLockExclusive(&g_console_lock);
		if (g_console_lines.size() < 20000) g_console_lines.push_back(line);
		append_console("L\t" + escape(line.c_str()));
		ReleaseSRWLockExclusive(&g_console_lock);
	}
};

FB2K_SERVICE_FACTORY(console_capture);

}
