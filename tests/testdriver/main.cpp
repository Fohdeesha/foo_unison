#include <SDK/foobar2000.h>

#include <algorithm>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <functional>
#include <map>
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

std::string unescape(const std::string& text) {
	std::string result;
	for (size_t i = 0; i < text.size(); ++i) {
		if (text[i] != '\\' || i + 1 == text.size()) {
			result += text[i];
			continue;
		}
		++i;
		switch (text[i]) {
		case 't': result += '\t'; break;
		case 'n': result += '\n'; break;
		case 'r': result += '\r'; break;
		default: result += text[i];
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
		list.add_item(database->handle_create(unescape(args[i].substr(tab + 1)).c_str(), subsong));
	}
	return list;
}

void CALLBACK close_modal(HWND, UINT, UINT_PTR timer, DWORD) {
	KillTimer(nullptr, timer);
	g_modal_timer = 0;
	const HWND box = FindWindowW(L"#32770", kModalTitle);
	if (box) PostMessageW(box, WM_COMMAND, IDOK, 0);
}

std::map<std::string, Handler> make_handlers() {
	std::map<std::string, Handler> handlers;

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

	handlers["saveconfig"] = [](const Args&, std::string& out) {
		const double start = now_ms();
		const bool result = standard_commands::main_saveconfig();
		out += std::string("returned\t") + (result ? "1" : "0") + "\tms\t" + milliseconds(now_ms() - start) + "\tmodal_depth\t" + number(g_modal_depth) + "\n";
	};

	handlers["mainmenu"] = [](const Args& args, std::string& out) {
		const bool result = standard_commands::run_main(guid_arg(args, 0));
		out += std::string("returned\t") + (result ? "1" : "0") + "\n";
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
	}
	return "ok\t" + milliseconds(now_ms() - start) + "\n" + body;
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
	for (const auto& command : commands) {
		std::string text;
		{
			std::ifstream file(command, std::ios::binary);
			text.assign(std::istreambuf_iterator<char>(file), std::istreambuf_iterator<char>());
		}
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
		g_poll_timer = SetTimer(nullptr, 0, 100, &on_poll_timer);
		std::ofstream ready(g_folder / L"ready", std::ios::binary | std::ios::trunc);
		ready << GetCurrentProcessId();
	}
	void on_quit() override {
		if (g_poll_timer) KillTimer(nullptr, g_poll_timer);
		g_poll_timer = 0;
		g_recorder.reset();
		std::error_code error;
		std::filesystem::remove(g_folder / L"ready", error);
	}
};

FB2K_SERVICE_FACTORY(driver_initquit);

}
