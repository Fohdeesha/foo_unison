#include <SDK/foobar2000.h>

#include <ws2tcpip.h>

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
SRWLOCK g_console_lock = SRWLOCK_INIT;
std::vector<std::string> g_console_lines;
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
	if (box) PostMessageW(box, WM_CLOSE, 0, 0);
}

constexpr UINT kListenerMessage = WM_APP + 1;
constexpr UINT kClientMessage = WM_APP + 2;
constexpr UINT kServerMessage = WM_APP + 3;
constexpr UINT kDatagramMessage = WM_APP + 4;
constexpr size_t kSendChunk = 65536;
constexpr size_t kReadBudget = 262144;

struct SocketProbe {
	SOCKET listener = INVALID_SOCKET;
	SOCKET client = INVALID_SOCKET;
	SOCKET server = INVALID_SOCKET;
	size_t total = 0;
	size_t sent = 0;
	size_t received = 0;
	t_uint32 hash_sent = 2166136261u;
	t_uint32 hash_received = 2166136261u;
	int would_block = 0;
	int write_events = 0;
	int read_events = 0;
	int messages = 0;
	int messages_in_modal = 0;
	double started = 0;
	double finished = 0;
	double last_message = 0;
	double max_gap = 0;
	double max_handler = 0;
	std::string state = "idle";
};

HWND g_probe_window = nullptr;
SocketProbe g_socket_probe;
SOCKET g_datagram_socket = INVALID_SOCKET;
std::vector<std::string> g_datagrams;
std::string g_load_state = "idle";
unsigned g_load_code = 0;
double g_load_started = 0;
double g_load_finished = 0;
metadb_handle_list g_load_items;

int select_events(SOCKET socket, HWND window, UINT message, long events) {
#pragma warning(suppress : 4996)
	return WSAAsyncSelect(socket, window, message, events);
}

void hash_bytes(t_uint32& hash, const char* data, size_t size) {
	for (size_t i = 0; i < size; ++i) {
		hash ^= static_cast<t_uint8>(data[i]);
		hash *= 16777619u;
	}
}

void close_socket(SOCKET& socket) {
	if (socket != INVALID_SOCKET) closesocket(socket);
	socket = INVALID_SOCKET;
}

void finish_socket_probe(const std::string& state) {
	SocketProbe& probe = g_socket_probe;
	probe.state = state;
	probe.finished = now_ms();
	close_socket(probe.listener);
	close_socket(probe.client);
	close_socket(probe.server);
}

void pump_send() {
	SocketProbe& probe = g_socket_probe;
	static std::vector<char> chunk(kSendChunk);
	while (probe.sent < probe.total) {
		const size_t count = (std::min)(kSendChunk, probe.total - probe.sent);
		for (size_t i = 0; i < count; ++i) chunk[i] = static_cast<char>(((probe.sent + i) * 131 + 7) & 0xFF);
		const int result = send(probe.client, chunk.data(), static_cast<int>(count), 0);
		if (result == SOCKET_ERROR) {
			if (WSAGetLastError() == WSAEWOULDBLOCK) {
				++probe.would_block;
				return;
			}
			finish_socket_probe("send failed " + number(WSAGetLastError()));
			return;
		}
		hash_bytes(probe.hash_sent, chunk.data(), static_cast<size_t>(result));
		probe.sent += static_cast<size_t>(result);
	}
	shutdown(probe.client, SD_SEND);
}

void pump_receive() {
	SocketProbe& probe = g_socket_probe;
	static std::vector<char> buffer(kSendChunk);
	size_t budget = kReadBudget;
	while (budget > 0) {
		const int result = recv(probe.server, buffer.data(), static_cast<int>(buffer.size()), 0);
		if (result > 0) {
			hash_bytes(probe.hash_received, buffer.data(), static_cast<size_t>(result));
			probe.received += static_cast<size_t>(result);
			budget -= (std::min)(budget, static_cast<size_t>(result));
			continue;
		}
		if (result == 0) {
			finish_socket_probe(probe.received == probe.total && probe.hash_received == probe.hash_sent ? "done" : "closed early");
			return;
		}
		if (WSAGetLastError() == WSAEWOULDBLOCK) return;
		finish_socket_probe("recv failed " + number(WSAGetLastError()));
		return;
	}
}

void read_datagrams() {
	for (;;) {
		char buffer[2048];
		sockaddr_in from = {};
		int from_size = sizeof(from);
		const int result = recvfrom(g_datagram_socket, buffer, sizeof(buffer), 0, reinterpret_cast<sockaddr*>(&from), &from_size);
		if (result == SOCKET_ERROR) return;
		char address[64] = {};
		inet_ntop(AF_INET, &from.sin_addr, address, sizeof(address));
		if (g_datagrams.size() < 1000) g_datagrams.push_back(std::string(address) + ":" + number(ntohs(from.sin_port)) + "\t" + escape(std::string(buffer, static_cast<size_t>(result)).c_str()));
	}
}

LRESULT CALLBACK probe_window_proc(HWND window, UINT message, WPARAM w, LPARAM l) {
	if (message < kListenerMessage || message > kDatagramMessage) return DefWindowProcW(window, message, w, l);
	if (message == kDatagramMessage) {
		if (g_datagram_socket != INVALID_SOCKET) read_datagrams();
		return 0;
	}
	SocketProbe& probe = g_socket_probe;
	if (probe.state != "running") return 0;
	const double entered = now_ms();
	if (probe.last_message > 0) probe.max_gap = (std::max)(probe.max_gap, entered - probe.last_message);
	++probe.messages;
	if (g_modal_depth > 0) ++probe.messages_in_modal;
	const WORD event = WSAGETSELECTEVENT(l);
	const WORD error = WSAGETSELECTERROR(l);
	if (error != 0) {
		finish_socket_probe("event " + number(event) + " failed " + number(error));
	} else if (message == kListenerMessage && event == FD_ACCEPT) {
		probe.server = accept(probe.listener, nullptr, nullptr);
		if (probe.server == INVALID_SOCKET) finish_socket_probe("accept failed " + number(WSAGetLastError()));
		else if (select_events(probe.server, window, kServerMessage, FD_READ | FD_CLOSE) != 0) finish_socket_probe("select on accepted socket failed");
	} else if (message == kClientMessage && (event == FD_CONNECT || event == FD_WRITE)) {
		if (event == FD_WRITE) ++probe.write_events;
		pump_send();
	} else if (message == kServerMessage && (event == FD_READ || event == FD_CLOSE)) {
		++probe.read_events;
		pump_receive();
	}
	const double left = now_ms();
	probe.last_message = left;
	probe.max_handler = (std::max)(probe.max_handler, left - entered);
	return 0;
}

void ensure_probe_window() {
	if (g_probe_window) return;
	WSADATA data;
	if (WSAStartup(MAKEWORD(2, 2), &data) != 0) throw std::runtime_error("WSAStartup failed");
	WNDCLASSW window_class = {};
	window_class.lpfnWndProc = &probe_window_proc;
	window_class.hInstance = core_api::get_my_instance();
	window_class.lpszClassName = L"unison-testdriver-probe";
	RegisterClassW(&window_class);
	g_probe_window = CreateWindowExW(0, window_class.lpszClassName, L"", 0, 0, 0, 0, 0, HWND_MESSAGE, nullptr, core_api::get_my_instance(), nullptr);
	if (!g_probe_window) throw std::runtime_error("could not create the probe window");
}

void start_socket_probe(size_t total) {
	ensure_probe_window();
	finish_socket_probe("idle");
	g_socket_probe = SocketProbe();
	SocketProbe& probe = g_socket_probe;
	probe.total = total;
	probe.listener = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
	probe.client = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
	if (probe.listener == INVALID_SOCKET || probe.client == INVALID_SOCKET) throw std::runtime_error("socket failed");
	sockaddr_in address = {};
	address.sin_family = AF_INET;
	address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
	if (bind(probe.listener, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0) throw std::runtime_error("bind failed");
	int size = sizeof(address);
	if (getsockname(probe.listener, reinterpret_cast<sockaddr*>(&address), &size) != 0) throw std::runtime_error("getsockname failed");
	if (select_events(probe.listener, g_probe_window, kListenerMessage, FD_ACCEPT) != 0) throw std::runtime_error("select on listener failed");
	if (listen(probe.listener, 4) != 0) throw std::runtime_error("listen failed");
	if (select_events(probe.client, g_probe_window, kClientMessage, FD_CONNECT | FD_WRITE | FD_CLOSE) != 0) throw std::runtime_error("select on client failed");
	probe.state = "running";
	probe.started = now_ms();
	if (connect(probe.client, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0 && WSAGetLastError() != WSAEWOULDBLOCK) {
		finish_socket_probe("connect failed " + number(WSAGetLastError()));
	}
}

std::map<std::string, Handler> make_handlers() {
	std::map<std::string, Handler> handlers;

	handlers["sockprobe"] = [](const Args& args, std::string& out) {
		if (arg(args, 0) == "start") {
			start_socket_probe(index_arg(args, 1));
			return;
		}
		const SocketProbe& probe = g_socket_probe;
		const double end = probe.finished > 0 ? probe.finished : now_ms();
		out += "state\t" + probe.state + "\n";
		out += "total\t" + number(static_cast<long long>(probe.total)) + "\n";
		out += "sent\t" + number(static_cast<long long>(probe.sent)) + "\n";
		out += "received\t" + number(static_cast<long long>(probe.received)) + "\n";
		out += std::string("hash_match\t") + (probe.hash_sent == probe.hash_received ? "1" : "0") + "\n";
		out += "elapsed_ms\t" + milliseconds(end - probe.started) + "\n";
		out += "would_block\t" + number(probe.would_block) + "\n";
		out += "write_events\t" + number(probe.write_events) + "\n";
		out += "read_events\t" + number(probe.read_events) + "\n";
		out += "messages\t" + number(probe.messages) + "\n";
		out += "messages_in_modal\t" + number(probe.messages_in_modal) + "\n";
		out += "max_handler_ms\t" + milliseconds(probe.max_handler) + "\n";
		out += "max_gap_ms\t" + milliseconds(probe.max_gap) + "\n";
		out += "modal_depth\t" + number(g_modal_depth) + "\n";
	};

	handlers["udpprobe"] = [](const Args& args, std::string& out) {
		const std::string& mode = arg(args, 0);
		if (mode == "listen") {
			ensure_probe_window();
			close_socket(g_datagram_socket);
			g_datagrams.clear();
			g_datagram_socket = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
			if (g_datagram_socket == INVALID_SOCKET) throw std::runtime_error("socket failed");
			const BOOL on = TRUE;
			if (setsockopt(g_datagram_socket, SOL_SOCKET, SO_REUSEADDR, reinterpret_cast<const char*>(&on), sizeof(on)) != 0) throw std::runtime_error("SO_REUSEADDR failed");
			sockaddr_in address = {};
			address.sin_family = AF_INET;
			address.sin_addr.s_addr = htonl(INADDR_ANY);
			address.sin_port = htons(static_cast<u_short>(index_arg(args, 1)));
			if (bind(g_datagram_socket, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0) {
				const int error = WSAGetLastError();
				close_socket(g_datagram_socket);
				throw std::runtime_error("bind failed " + number(error));
			}
			if (select_events(g_datagram_socket, g_probe_window, kDatagramMessage, FD_READ) != 0) throw std::runtime_error("select failed");
		} else if (mode == "send") {
			ensure_probe_window();
			const SOCKET sender = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
			if (sender == INVALID_SOCKET) throw std::runtime_error("socket failed");
			const BOOL on = TRUE;
			setsockopt(sender, SOL_SOCKET, SO_BROADCAST, reinterpret_cast<const char*>(&on), sizeof(on));
			sockaddr_in address = {};
			address.sin_family = AF_INET;
			if (inet_pton(AF_INET, arg(args, 1).c_str(), &address.sin_addr) != 1) {
				closesocket(sender);
				throw std::runtime_error("bad address");
			}
			address.sin_port = htons(static_cast<u_short>(index_arg(args, 2)));
			const std::string& text = arg(args, 3);
			const int result = sendto(sender, text.data(), static_cast<int>(text.size()), 0, reinterpret_cast<sockaddr*>(&address), sizeof(address));
			const int error = result == SOCKET_ERROR ? WSAGetLastError() : 0;
			closesocket(sender);
			out += "sendto\t" + number(result) + "\terror\t" + number(error) + "\n";
		} else if (mode == "read") {
			for (const std::string& line : g_datagrams) out += line + "\n";
			g_datagrams.clear();
		} else {
			close_socket(g_datagram_socket);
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

	handlers["autoplaylist"] = [](const Args& args, std::string&) {
		autoplaylist_manager::get()->add_client_simple(arg(args, 1).c_str(), "", playlist_arg(args, 0), 0);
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
		const bool state = arg(args, 1) == "1";
		for (auto entry : advconfig_entry::enumerate()) {
			if (entry->get_guid() != wanted) continue;
			advconfig_entry_checkbox::ptr box;
			if (!entry->cast(box)) throw std::runtime_error("that advanced setting is not a checkbox");
			box->set_state(state);
			out += "set\n";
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
		g_load_items.remove_all();
		finish_socket_probe("idle");
		close_socket(g_datagram_socket);
		if (g_probe_window) DestroyWindow(g_probe_window);
		g_probe_window = nullptr;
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
		ReleaseSRWLockExclusive(&g_console_lock);
	}
};

FB2K_SERVICE_FACTORY(console_capture);

}
