#include "host/pch.h"

#include "core/mirror.h"
#include "host/autosave.h"
#include "host/platform_win.h"
#include "host/roles.h"
#include "host/settings.h"
#include "host/version.h"

namespace unison::settings {

namespace {

constexpr GUID guid_autosave_enabled = {0x5da9f73f, 0xe06f, 0x4fe0, {0x84, 0x0a, 0x77, 0x1d, 0x1e, 0x8f, 0x7e, 0x7b}};
constexpr GUID guid_autosave_delay = {0xd9f270d4, 0xf8e9, 0x4c2c, {0x9c, 0x8b, 0x88, 0xef, 0x31, 0xd9, 0x9b, 0xb4}};
constexpr GUID guid_autosave_fallback = {0xfaad94b6, 0x8f18, 0x4327, {0xbd, 0x82, 0x78, 0x3b, 0xa8, 0x11, 0xec, 0x9b}};
constexpr GUID guid_advanced_branch = {0xbda736fc, 0x7d59, 0x495e, {0xaf, 0x2b, 0x2c, 0x6f, 0x81, 0x9c, 0x5a, 0x95}};
constexpr GUID guid_verbose_log = {0x7df7d1c7, 0x817a, 0x48c9, {0xa4, 0x6e, 0x56, 0xa2, 0x1f, 0xce, 0x0a, 0x0b}};
constexpr GUID guid_role = {0x15a0fade, 0xf40d, 0x4c80, {0x88, 0x98, 0x17, 0x20, 0xf4, 0x6a, 0x03, 0xfd}};
constexpr GUID guid_name = {0xf18a0d41, 0xa720, 0x494c, {0xac, 0x3c, 0x3b, 0x9a, 0x6c, 0xd7, 0xa5, 0xfd}};
constexpr GUID guid_port = {0xa8e90a79, 0xbe22, 0x4e30, {0x96, 0xeb, 0xe1, 0x19, 0xa4, 0x91, 0x2d, 0x44}};
constexpr GUID guid_key = {0x3c4e16c2, 0x7729, 0x432e, {0xa1, 0x71, 0xef, 0x3f, 0x7f, 0xa4, 0x8e, 0x2b}};
constexpr GUID guid_ignore = {0xc7411531, 0x0a3f, 0x4e94, {0x8c, 0x3c, 0x02, 0x4d, 0xbc, 0x8f, 0x57, 0xa8}};
constexpr GUID guid_instance = {0x77e10d20, 0x0557, 0x4372, {0x81, 0x24, 0xde, 0xc3, 0x2a, 0x4e, 0xd5, 0x49}};
constexpr GUID guid_discovery_port = {0xc91161d2, 0x9627, 0x4c22, {0xb6, 0x75, 0xe2, 0xed, 0xc1, 0xb0, 0x2d, 0x68}};
constexpr GUID guid_follow_id = {0x8f1c9e64, 0x723f, 0x449c, {0xac, 0x97, 0x10, 0x25, 0x96, 0xcf, 0xc8, 0xee}};
constexpr GUID guid_follow_name = {0xfc00ab51, 0x06f7, 0x4c07, {0x9e, 0x9a, 0x39, 0x5c, 0x51, 0x69, 0xd2, 0x9f}};
constexpr GUID guid_follow_address = {0xf010a921, 0xae2f, 0x46af, {0xbf, 0xc7, 0xf2, 0xf4, 0x42, 0xd9, 0x96, 0xa7}};
constexpr GUID guid_mirrors_return = {0x4624822d, 0x786e, 0x4e83, {0xa5, 0x66, 0x78, 0x09, 0x35, 0x8a, 0x71, 0xfc}};
constexpr GUID guid_read_tags = {0x72a015c9, 0xc501, 0x436c, {0x93, 0xc6, 0x60, 0x24, 0x6b, 0xec, 0x47, 0x24}};
constexpr GUID guid_not_wanted = {0xdaafaabf, 0x73ed, 0x425b, {0x89, 0xc3, 0x93, 0x8e, 0xdc, 0x5d, 0x09, 0xea}};
constexpr GUID guid_not_wanted_leaders = {0xcb66513c, 0xf29d, 0x4fb7, {0xb4, 0xe3, 0x18, 0xc0, 0x60, 0xf6, 0xf2, 0xd6}};
constexpr GUID guid_mirrors_at_stop = {0x09c265af, 0x5e21, 0x47b2, {0x85, 0xe9, 0xee, 0x44, 0x23, 0x82, 0xf6, 0x20}};
constexpr GUID guid_backed_up_for = {0xfb31561f, 0xbd65, 0x44c1, {0x84, 0x8e, 0x02, 0x68, 0x85, 0xd3, 0xd5, 0x00}};
constexpr GUID guid_keep_order = {0x025b2970, 0xff49, 0x450e, {0x85, 0x68, 0x38, 0x84, 0x92, 0xd7, 0x2f, 0xd1}};
constexpr GUID guid_keep_removed = {0xfdd0e15f, 0x690f, 0x40fd, {0x9e, 0x09, 0xef, 0x6a, 0x9e, 0x92, 0xbd, 0x4b}};
constexpr GUID guid_keep_added = {0x831067f6, 0xdce8, 0x441b, {0xbf, 0x4d, 0x8e, 0xc5, 0x7f, 0x69, 0xbd, 0x1a}};
constexpr GUID guid_deletions_waiting = {0x2f6d0c1a, 0x7be4, 0x4a53, {0x9c, 0x0d, 0x51, 0x3e, 0xa7, 0x48, 0xd2, 0x16}};
constexpr GUID guid_answers = {0x7a3d51c8, 0xe60f, 0x4b92, {0x93, 0x4e, 0x0d, 0xb7, 0x28, 0x6c, 0xf1, 0x5a}};
constexpr GUID guid_last_leader = {0xb1709e35, 0x4c2f, 0x4d8b, {0x86, 0xf1, 0x0a, 0x6c, 0x93, 0x5d, 0x7e, 0x42}};
constexpr GUID guid_tags_waiting = {0x64c8a2f7, 0x19d3, 0x4be6, {0xa5, 0x78, 0xf2, 0x3b, 0x0d, 0x8e, 0x61, 0xc9}};
constexpr GUID guid_instance_machine = {0x5e0c7a19, 0x2b84, 0x4d6f, {0x9a, 0x31, 0xc8, 0x72, 0x0e, 0x4b, 0xd5, 0x63}};

cfg_bool cfg_autosave_enabled(guid_autosave_enabled, true);
cfg_uint cfg_autosave_delay(guid_autosave_delay, kAutosaveDefaultDelayMinutes);
cfg_uint cfg_autosave_fallback(guid_autosave_fallback, kAutosaveDefaultFallbackMinutes);
cfg_uint cfg_role(guid_role, 0);
cfg_string cfg_name(guid_name, "");
cfg_uint cfg_port(guid_port, kDefaultPort);
cfg_string cfg_key(guid_key, "");
cfg_string cfg_ignore(guid_ignore, kDefaultIgnoreText);
cfg_string cfg_instance(guid_instance, "");
cfg_string cfg_instance_machine(guid_instance_machine, "");
cfg_string cfg_follow_id(guid_follow_id, "");
cfg_string cfg_follow_name(guid_follow_name, "");
cfg_string cfg_follow_address(guid_follow_address, "");
cfg_bool cfg_mirrors_return(guid_mirrors_return, false);
cfg_bool cfg_read_tags(guid_read_tags, true);
cfg_bool cfg_keep_order(guid_keep_order, true);
cfg_bool cfg_keep_removed(guid_keep_removed, true);
cfg_bool cfg_keep_added(guid_keep_added, true);
cfg_string cfg_not_wanted(guid_not_wanted, "");
cfg_string cfg_not_wanted_leaders(guid_not_wanted_leaders, "");
cfg_string cfg_mirrors_at_stop(guid_mirrors_at_stop, "");
cfg_string cfg_backed_up_for(guid_backed_up_for, "");
cfg_string cfg_deletions_waiting(guid_deletions_waiting, "");
cfg_string cfg_answers(guid_answers, "");
cfg_string cfg_last_leader(guid_last_leader, "");
cfg_bool cfg_tags_waiting(guid_tags_waiting, false);

advconfig_branch_factory advanced_branch(UNISON_DISPLAY_NAME, guid_advanced_branch, advconfig_branch::guid_branch_tools, 0);
advconfig_checkbox_factory advanced_verbose_log("Write every sync and save step to the console", guid_verbose_log, guid_advanced_branch, 0, false);

class SearchPort : public advconfig_entry_integer_impl {
public:
	SearchPort() : advconfig_entry_integer_impl("UDP port for finding the leader (the same on every PC)", guid_discovery_port, guid_advanced_branch, 1, kDefaultPort, 1, 65535, 0) {}
	void set_state(const char* text, t_size length) override {
		advconfig_entry_integer_impl::set_state(text, length);
		fb2k::inMainThread([] { roles::settings_changed(); });
	}
};

service_factory_single_t<SearchPort> advanced_discovery_port;

std::string limited(const char* text, std::size_t limit) {
	std::string result = text ? text : "";
	if (result.size() <= limit) return result;
	std::size_t cut = limit;
	while (cut > 0 && (static_cast<unsigned char>(result[cut]) & 0xC0) == 0x80) --cut;
	result.resize(cut);
	return result;
}

std::vector<std::string_view> raw_lines(std::string_view text) {
	std::vector<std::string_view> lines;
	std::size_t position = 0;
	while (position < text.size()) {
		std::size_t end = text.find('\n', position);
		if (end == std::string_view::npos) end = text.size();
		std::string_view line = text.substr(position, end - position);
		if (!line.empty() && line.back() == '\r') line.remove_suffix(1);
		if (!line.empty()) lines.push_back(line);
		position = end + 1;
	}
	return lines;
}

constexpr std::string_view kNotWantedHexNames = "names in hex";
constexpr std::string_view kNoContent = "--------------------------------";

std::string machine_key() {
	static const std::string key = [] {
		HKEY handle = nullptr;
		if (RegOpenKeyExW(HKEY_LOCAL_MACHINE, L"SOFTWARE\\Microsoft\\Cryptography", 0, KEY_QUERY_VALUE | KEY_WOW64_64KEY, &handle) != ERROR_SUCCESS) return std::string();
		wchar_t value[128] = {};
		DWORD size = sizeof(value) - sizeof(wchar_t);
		DWORD type = 0;
		const LSTATUS status = RegQueryValueExW(handle, L"MachineGuid", nullptr, &type, reinterpret_cast<BYTE*>(value), &size);
		RegCloseKey(handle);
		if (status != ERROR_SUCCESS || type != REG_SZ || value[0] == 0) return std::string();
		const std::string text = pfc::stringcvt::string_utf8_from_wide(value).get_ptr();
		auto hasher = windows_platform().sha256();
		hasher->update(ByteView(reinterpret_cast<const std::uint8_t*>(text.data()), text.size()));
		const Digest digest = hasher->finish();
		return to_hex(ByteView(digest.data(), 16));
	}();
	return key;
}

std::string hex_name(const std::string& name) {
	return to_hex(ByteView(reinterpret_cast<const std::uint8_t*>(name.data()), name.size()));
}

bool read_hex_name(std::string_view hex, std::string& name) {
	std::vector<std::uint8_t> bytes(hex.size() / 2);
	if (hex.size() % 2 != 0 || !from_hex(hex, bytes)) return false;
	name.assign(bytes.begin(), bytes.end());
	return true;
}

std::vector<NotWanted> read_playlists(const char* text) {
	std::vector<NotWanted> result;
	for (const std::string_view line : raw_lines(text)) {
		NotWanted item;
		if (line.size() < 65 || line[32] != ' ' || (line.size() > 65 && line[65] != ' ')) continue;
		if (!from_hex(line.substr(0, 32), item.main_id.bytes) || !from_hex(line.substr(33, 32), item.id.bytes) || item.id.is_zero() || item.main_id.is_zero()) continue;
		if (line.size() > 66 && !read_hex_name(line.substr(66), item.name)) continue;
		result.push_back(std::move(item));
	}
	return result;
}

std::string playlists_text(const std::vector<NotWanted>& value) {
	std::string text;
	for (const NotWanted& item : value) {
		text += to_hex(item.main_id.view()) + " " + to_hex(item.id.view());
		if (!item.name.empty()) text += " " + hex_name(item.name);
		text += "\r\n";
	}
	return text;
}

void store(cfg_string& setting, const std::string& value) {
	if (value == setting.get_ptr()) return;
	setting = value.c_str();
	autosave::keep_settings();
}

}

std::string trimmed(const std::string& text) {
	const auto blank = [](char c) { return static_cast<unsigned char>(c) <= 0x20; };
	const auto first = std::find_if_not(text.begin(), text.end(), blank);
	const auto last = std::find_if_not(text.rbegin(), std::make_reverse_iterator(first), blank).base();
	return std::string(first, last);
}

AutosaveSettings autosave() {
	AutosaveSettings value;
	value.enabled = cfg_autosave_enabled.get();
	value.delay_minutes = cfg_autosave_delay.get();
	value.fallback_minutes = cfg_autosave_fallback.get();
	return sanitized(value);
}

void set_autosave(const AutosaveSettings& value) {
	const AutosaveSettings clean = sanitized(value);
	cfg_autosave_enabled = clean.enabled;
	cfg_autosave_delay = clean.delay_minutes;
	cfg_autosave_fallback = clean.fallback_minutes;
}

std::string computer_name() {
	wchar_t buffer[MAX_COMPUTERNAME_LENGTH + 1] = {};
	DWORD size = MAX_COMPUTERNAME_LENGTH + 1;
	if (!GetComputerNameW(buffer, &size) || size == 0) return "foobar2000";
	return pfc::stringcvt::string_utf8_from_wide(buffer).get_ptr();
}

Sync sync_defaults() {
	Sync value;
	value.name = computer_name();
	value.ignore_text = kDefaultIgnoreText;
	return value;
}

Sync sync() {
	Sync value;
	const std::uint32_t role = cfg_role.get();
	value.role = role == 1 ? Role::main : role == 2 ? Role::follower : Role::off;
	value.name = limited(cfg_name.get_ptr(), 200);
	if (value.name.empty()) value.name = computer_name();
	const std::uint32_t port = cfg_port.get();
	value.port = port >= 1 && port <= 65535 ? static_cast<std::uint16_t>(port) : kDefaultPort;
	value.key = trimmed(limited(cfg_key.get_ptr(), 200));
	value.ignore_text = limited(cfg_ignore.get_ptr(), 16000);
	return value;
}

void set_sync(const Sync& value) {
	cfg_role = static_cast<std::uint32_t>(value.role);
	cfg_name = limited(value.name.c_str(), 200).c_str();
	cfg_port = value.port == 0 ? kDefaultPort : value.port;
	cfg_key = limited(value.key.c_str(), 200).c_str();
	cfg_ignore = limited(value.ignore_text.c_str(), 16000).c_str();
}

Follow follow() {
	Follow value;
	if (!from_hex(cfg_follow_id.get_ptr(), value.main_id.bytes)) value.main_id = Id();
	value.main_name = limited(cfg_follow_name.get_ptr(), kMaxNameBytes);
	value.address = trimmed(limited(cfg_follow_address.get_ptr(), 300));
	value.deleted_mirrors_return = cfg_mirrors_return.get();
	value.read_tags = cfg_read_tags.get();
	value.keep_order = cfg_keep_order.get();
	value.keep_removed = cfg_keep_removed.get();
	value.keep_added = cfg_keep_added.get();
	return value;
}

void set_follow(const Follow& value) {
	cfg_follow_id = value.main_id.is_zero() ? "" : to_hex(value.main_id.view()).c_str();
	cfg_follow_name = limited(value.main_name.c_str(), kMaxNameBytes).c_str();
	cfg_follow_address = limited(value.address.c_str(), 300).c_str();
	cfg_mirrors_return = value.deleted_mirrors_return;
	cfg_read_tags = value.read_tags;
	cfg_keep_order = value.keep_order;
	cfg_keep_removed = value.keep_removed;
	cfg_keep_added = value.keep_added;
}

std::vector<NotWanted> not_wanted() {
	std::vector<NotWanted> result;
	const std::vector<std::string_view> lines = raw_lines(cfg_not_wanted.get_ptr());
	const bool hex_names = !lines.empty() && lines.front() == kNotWantedHexNames;
	for (std::size_t i = hex_names ? 1 : 0; i < lines.size(); ++i) {
		const std::string_view line = lines[i];
		NotWanted item;
		if (line.size() < 32 || !from_hex(line.substr(0, 32), item.id.bytes) || item.id.is_zero()) continue;
		if (line.size() > 33) {
			const std::string_view rest = line.substr(33);
			if (!hex_names) item.name = std::string(rest);
			else if (!read_hex_name(rest, item.name)) continue;
		}
		result.push_back(std::move(item));
	}
	for (const std::string_view line : raw_lines(cfg_not_wanted_leaders.get_ptr())) {
		Id id;
		Id main_id;
		if (line.size() != 65 || line[32] != ' ' || !from_hex(line.substr(0, 32), id.bytes) || !from_hex(line.substr(33), main_id.bytes)) continue;
		for (NotWanted& item : result) {
			if (item.id == id) item.main_id = main_id;
		}
	}
	return result;
}

void set_not_wanted(const std::vector<NotWanted>& value) {
	std::string text = std::string(kNotWantedHexNames) + "\r\n";
	std::string leaders;
	for (const NotWanted& item : value) {
		text += to_hex(item.id.view()) + " " + hex_name(item.name) + "\r\n";
		if (!item.main_id.is_zero()) leaders += to_hex(item.id.view()) + " " + to_hex(item.main_id.view()) + "\r\n";
	}
	store(cfg_not_wanted, text);
	store(cfg_not_wanted_leaders, leaders);
}

std::vector<NotWanted> mirrors_at_stop() {
	return read_playlists(cfg_mirrors_at_stop.get_ptr());
}

void set_mirrors_at_stop(const std::vector<NotWanted>& value) {
	store(cfg_mirrors_at_stop, playlists_text(value));
}

std::vector<NotWanted> deletions_waiting() {
	return read_playlists(cfg_deletions_waiting.get_ptr());
}

void set_deletions_waiting(const std::vector<NotWanted>& value) {
	store(cfg_deletions_waiting, playlists_text(value));
}

std::vector<Answer> answers(const Id& main_id) {
	std::vector<Answer> given;
	const std::string leader = to_hex(main_id.view());
	for (const std::string_view line : raw_lines(cfg_answers.get_ptr())) {
		if (line.size() < 99 || line.substr(0, 32) != leader || line[32] != ' ' || line[65] != ' ' || line[98] != ' ') continue;
		Answer answer;
		if (!from_hex(line.substr(33, 32), answer.id.bytes) || answer.id.is_zero() || !read_hex_name(line.substr(99), answer.name)) continue;
		if (line.substr(66, 32) != kNoContent) {
			ContentHash replaces;
			if (!from_hex(line.substr(66, 32), replaces.bytes)) continue;
			answer.replaces = replaces;
		}
		given.push_back(std::move(answer));
	}
	return given;
}

void set_answers(const Id& main_id, const std::vector<Answer>& value) {
	std::string text;
	for (const Answer& answer : value) {
		text += to_hex(main_id.view()) + " " + to_hex(answer.id.view()) + " ";
		text += answer.replaces ? to_hex(answer.replaces->view()) : std::string(kNoContent);
		text += " " + hex_name(answer.name) + "\r\n";
	}
	store(cfg_answers, text);
}

std::string backed_up_for() {
	return limited(cfg_backed_up_for.get_ptr(), 400);
}

void set_backed_up_for(const std::string& value) {
	store(cfg_backed_up_for, limited(value.c_str(), 400));
}

Id last_leader() {
	Id id;
	if (!from_hex(cfg_last_leader.get_ptr(), id.bytes)) return Id();
	return id;
}

void set_last_leader(const Id& value) {
	store(cfg_last_leader, value.is_zero() ? std::string() : to_hex(value.view()));
}

bool tags_waiting() {
	return cfg_tags_waiting.get();
}

void set_tags_waiting(bool value) {
	if (cfg_tags_waiting.get() == value) return;
	cfg_tags_waiting = value;
	autosave::keep_settings();
}

std::vector<std::string> ignore_names() {
	return split_lines(cfg_ignore.get_ptr());
}

Id new_instance_id() {
	const Id id = random_id(windows_platform());
	cfg_instance = to_hex(id.view()).c_str();
	cfg_instance_machine = machine_key().c_str();
	autosave::keep_settings();
	return id;
}

Id instance_id() {
	Id id;
	if (!from_hex(std::string(cfg_instance.get_ptr()), id.bytes) || id.is_zero()) return new_instance_id();
	const std::string stored_machine = cfg_instance_machine.get_ptr();
	if (machine_key().empty() || stored_machine == machine_key()) return id;
	if (!stored_machine.empty()) return new_instance_id();
	store(cfg_instance_machine, machine_key());
	return id;
}

std::uint16_t discovery_port() {
	const std::uint64_t port = advanced_discovery_port.get_static_instance().get_state_int();
	return port >= 1 && port <= 65535 ? static_cast<std::uint16_t>(port) : kDefaultPort;
}

bool verbose_log() {
	return advanced_verbose_log.get();
}

}
