#include "host/pch.h"

#include "host/autosave.h"
#include "host/backups.h"
#include "host/decisions.h"
#include "host/dialogs.h"
#include "host/follower_role.h"
#include "host/platform_win.h"
#include "host/resource.h"
#include "host/restore.h"
#include "host/roles.h"
#include "host/runtime.h"
#include "host/settings.h"
#include "host/sync_status.h"
#include "host/version.h"
#include "net/finder.h"

#include <commctrl.h>

namespace unison {

namespace {

constexpr GUID guid_preferences_page = {0x478e4c81, 0x075a, 0x4232, {0x80, 0x8a, 0x20, 0xd3, 0xdb, 0x2f, 0xa4, 0xd7}};
constexpr UINT_PTR kCountdownTimer = 1;
constexpr UINT kCountdownMs = 2000;
constexpr int kLongestAddress = 260;
constexpr int kRoomOfAutosave = 68;

struct Shown {
	settings::Sync sync;
	settings::Follow follow;
	AutosaveSettings autosave;

	friend bool operator==(const Shown&, const Shown&) = default;
};

std::string without_default_port(const std::string& address) {
	const std::string suffix = ":" + std::to_string(kDefaultPort);
	if (address.size() > suffix.size() && address.compare(address.size() - suffix.size(), suffix.size(), suffix) == 0) return address.substr(0, address.size() - suffix.size());
	return address;
}

struct MirrorRules {
	bool keep_order = true;
	bool keep_removed = true;
	bool keep_added = true;
};

class MirrorOptions {
public:
	static bool run(HWND parent, MirrorRules& rules) {
		MirrorOptions options(rules);
		const INT_PTR result = DialogBoxParamW(core_api::get_my_instance(), MAKEINTRESOURCEW(IDD_MIRROR_OPTIONS), parent, &MirrorOptions::dialog_proc, reinterpret_cast<LPARAM>(&options));
		if (result != IDOK) return false;
		rules = options.m_rules;
		return true;
	}

private:
	explicit MirrorOptions(const MirrorRules& rules) : m_rules(rules) {}

	static INT_PTR CALLBACK dialog_proc(HWND window, UINT message, WPARAM w, LPARAM l) {
		try {
			return handle(window, message, w, l);
		} catch (...) {
			return FALSE;
		}
	}

	static INT_PTR handle(HWND window, UINT message, WPARAM w, LPARAM l) {
		if (message == WM_INITDIALOG) {
			SetWindowLongPtrW(window, DWLP_USER, l);
			auto* self = reinterpret_cast<MirrorOptions*>(l);
			self->m_dark.AddDialogWithControls(window);
			CheckDlgButton(window, IDC_OPTION_ORDER, self->m_rules.keep_order ? BST_CHECKED : BST_UNCHECKED);
			CheckDlgButton(window, IDC_OPTION_REMOVED, self->m_rules.keep_removed ? BST_CHECKED : BST_UNCHECKED);
			CheckDlgButton(window, IDC_OPTION_ADDED, self->m_rules.keep_added ? BST_CHECKED : BST_UNCHECKED);
			const BOOL following = follower_role::running() ? TRUE : FALSE;
			EnableWindow(GetDlgItem(window, IDC_OPTION_LEADER_ORDER), following);
			EnableWindow(GetDlgItem(window, IDC_OPTION_EXACT), following);
			if (!following) uSetDlgItemText(window, IDC_OPTION_RESULT, "The two buttons work while this foobar2000 follows a leader.");
			return TRUE;
		}
		auto* self = reinterpret_cast<MirrorOptions*>(GetWindowLongPtrW(window, DWLP_USER));
		if (!self || message != WM_COMMAND || HIWORD(w) != BN_CLICKED) return FALSE;
		switch (LOWORD(w)) {
		case IDC_OPTION_LEADER_ORDER: use_leader_order(window); return TRUE;
		case IDC_OPTION_EXACT: make_exact_copies(window); return TRUE;
		case IDOK:
			self->m_rules.keep_order = IsDlgButtonChecked(window, IDC_OPTION_ORDER) == BST_CHECKED;
			self->m_rules.keep_removed = IsDlgButtonChecked(window, IDC_OPTION_REMOVED) == BST_CHECKED;
			self->m_rules.keep_added = IsDlgButtonChecked(window, IDC_OPTION_ADDED) == BST_CHECKED;
			EndDialog(window, IDOK);
			return TRUE;
		case IDCANCEL:
			EndDialog(window, IDCANCEL);
			return TRUE;
		default:
			return FALSE;
		}
	}

	static void done(HWND window, const std::string& result) {
		set_text(window, IDC_OPTION_RESULT, result);
		set_text(window, IDCANCEL, "&Close");
	}

	static void use_leader_order(HWND window) {
		const std::size_t own = follower_role::own_orders();
		if (own == 0) {
			set_text(window, IDC_OPTION_RESULT, "No mirror has an order of its own.");
			return;
		}
		const std::string mirrors = own == 1 ? "1 mirror goes" : std::to_string(own) + " mirrors go";
		if (!ask(window, mirrors + " back to the leader's order. The order you gave " + (own == 1 ? "it" : "them") + " here is gone after that. Go ahead?")) return;
		const std::size_t changed = follower_role::use_leader_order();
		done(window, std::to_string(changed) + (changed == 1 ? " mirror goes" : " mirrors go") + " back to the leader's order as soon as the leader sends it.");
	}

	static void make_exact_copies(HWND window) {
		if (!ask(window, "Every mirror with changes of yours becomes an exact copy of the leader's playlist again: the leader's order, tracks you removed back, tracks you added gone. Each one is saved to a backup first. Go ahead?")) return;
		const std::size_t queued = follower_role::make_exact_copies();
		if (queued == 0) set_text(window, IDC_OPTION_RESULT, "Every mirror is already an exact copy of the leader's playlist.");
		else done(window, std::to_string(queued) + (queued == 1 ? " mirror is" : " mirrors are") + " saved to a backup and then made " + (queued == 1 ? "an exact copy" : "exact copies") + " again.");
	}

	MirrorRules m_rules;
	fb2k::CCoreDarkModeHooks m_dark;
};

struct Choice {
	Id id;
	std::string name;
	std::string address;
	std::string label;
};

class PageInstance : public preferences_page_instance {
public:
	PageInstance(HWND parent, preferences_page_callback::ptr callback) : m_callback(callback) {
		m_window = CreateDialogParamW(core_api::get_my_instance(), MAKEINTRESOURCEW(IDD_PREFERENCES), parent, &PageInstance::dialog_proc, reinterpret_cast<LPARAM>(this));
	}

	~PageInstance() {
		*m_alive = false;
		m_listener.reset();
		m_finder.reset();
		if (m_window) DestroyWindow(m_window);
	}

	t_uint32 get_state() override {
		t_uint32 result = preferences_state::resettable | preferences_state::dark_mode_supported;
		if (m_window && (!(shown() == stored()) || boxes_shown_differently())) result |= preferences_state::changed;
		return result;
	}

	fb2k::hwnd_t get_wnd() override {
		return m_window;
	}

	void apply() override {
		if (!m_window) return;
		const Shown value = shown();
		settings::set_sync(value.sync);
		settings::set_follow(follow_to_store(value.follow));
		settings::set_autosave(value.autosave);
		autosave::settings_changed();
		roles::settings_changed();
		autosave::save_soon();
		m_search_note.clear();
		show(stored());
		show_status();
		m_callback->on_state_changed();
	}

	void reset() override {
		if (!m_window) return;
		Shown defaults;
		defaults.sync = settings::sync_defaults();
		show(defaults);
		m_follow_loaded = settings::follow();
		m_follow_touched = true;
		show_status();
		m_callback->on_state_changed();
	}

private:
	static Shown stored() {
		return Shown{settings::sync(), settings::follow(), settings::autosave()};
	}

	bool boxes_shown_differently() const {
		const Shown value = shown();
		return text_in(IDC_SYNC_NAME) != value.sync.name || text_in(IDC_SYNC_PORT) != std::to_string(value.sync.port) || text_in(IDC_AUTOSAVE_DELAY) != std::to_string(value.autosave.delay_minutes) || text_in(IDC_AUTOSAVE_FALLBACK) != std::to_string(value.autosave.fallback_minutes);
	}

	settings::Follow follow_to_store(const settings::Follow& shown_follow) const {
		const settings::Follow current = settings::follow();
		if (!m_follow_touched) return current;
		settings::Follow value = shown_follow;
		if (value.main_id == m_follow_loaded.main_id && value.address == m_follow_loaded.address) {
			value.main_id = current.main_id;
			value.main_name = current.main_name;
			value.address = current.address;
		}
		return value;
	}

	static INT_PTR CALLBACK dialog_proc(HWND window, UINT message, WPARAM w, LPARAM l) {
		try {
			return handle(window, message, w, l);
		} catch (...) {
			return FALSE;
		}
	}

	static INT_PTR handle(HWND window, UINT message, WPARAM w, LPARAM l) {
		if (message == WM_INITDIALOG) {
			SetWindowLongPtrW(window, DWLP_USER, l);
			auto* self = reinterpret_cast<PageInstance*>(l);
			self->m_window = window;
			self->on_init();
			return FALSE;
		}
		auto* self = reinterpret_cast<PageInstance*>(GetWindowLongPtrW(window, DWLP_USER));
		if (!self) return FALSE;
		switch (message) {
		case WM_COMMAND:
			self->on_command(LOWORD(w), HIWORD(w));
			return TRUE;
		case WM_TIMER:
			if (w == kCountdownTimer) set_text(window, IDC_AUTOSAVE_STATUS, autosave::status_text());
			return TRUE;
		case WM_NCDESTROY:
			KillTimer(window, kCountdownTimer);
			SetWindowLongPtrW(window, DWLP_USER, 0);
			self->m_window = nullptr;
			return FALSE;
		default:
			return FALSE;
		}
	}

	void on_init() {
		m_dark.AddDialogWithControls(m_window);
		for (const wchar_t* role : {L"Off", L"Leader", L"Follower"}) SendDlgItemMessageW(m_window, IDC_SYNC_ROLE, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(role));
		SendDlgItemMessageW(m_window, IDC_SYNC_NAME, EM_SETLIMITTEXT, 60, 0);
		SendDlgItemMessageW(m_window, IDC_SYNC_PORT, EM_SETLIMITTEXT, 5, 0);
		SendDlgItemMessageW(m_window, IDC_SYNC_KEY, EM_SETLIMITTEXT, 60, 0);
		SendDlgItemMessageW(m_window, IDC_SYNC_IGNORE, EM_SETLIMITTEXT, 4000, 0);
		SendDlgItemMessageW(m_window, IDC_FOLLOW_ADDRESS, EM_SETLIMITTEXT, kLongestAddress, 0);
		SendDlgItemMessageW(m_window, IDC_AUTOSAVE_DELAY, EM_SETLIMITTEXT, 4, 0);
		SendDlgItemMessageW(m_window, IDC_AUTOSAVE_FALLBACK, EM_SETLIMITTEXT, 4, 0);
		make_status_tip();
		if (autosave::applies_to_this_foobar2000()) SetTimer(m_window, kCountdownTimer, kCountdownMs, nullptr);
		else use_room_of_autosave();
		show(stored());
		show_status();
		m_listener = std::make_unique<sync_status::Listener>([this] { show_status(); });
	}

	void make_status_tip() {
		m_tip = CreateWindowExW(WS_EX_TOPMOST, TOOLTIPS_CLASSW, nullptr, WS_POPUP | TTS_NOPREFIX | TTS_ALWAYSTIP, CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, m_window, nullptr, core_api::get_my_instance(), nullptr);
		RECT width = {0, 0, 240, 0};
		MapDialogRect(m_window, &width);
		SendMessageW(m_tip, TTM_SETMAXTIPWIDTH, 0, width.right);
		SendMessageW(m_tip, TTM_SETDELAYTIME, TTDT_AUTOPOP, 30000);
		tip(TTM_ADDTOOLW, L"");
	}

	void tip(UINT message, const wchar_t* text) const {
		std::wstring copy(text);
		TOOLINFOW info = {};
		info.cbSize = TTTOOLINFOW_V1_SIZE;
		info.uFlags = TTF_IDISHWND | TTF_SUBCLASS;
		info.hwnd = m_window;
		info.uId = reinterpret_cast<UINT_PTR>(GetDlgItem(m_window, IDC_SYNC_STATUS));
		info.lpszText = copy.data();
		SendMessageW(m_tip, message, 0, reinterpret_cast<LPARAM>(&info));
	}

	void move(int control, int down, int taller) const {
		RECT change = {0, down, 0, taller};
		MapDialogRect(m_window, &change);
		const HWND window = GetDlgItem(m_window, control);
		RECT place = {};
		GetWindowRect(window, &place);
		MapWindowPoints(nullptr, m_window, reinterpret_cast<POINT*>(&place), 2);
		SetWindowPos(window, nullptr, place.left, place.top + change.top, place.right - place.left, place.bottom - place.top + change.bottom, SWP_NOZORDER | SWP_NOACTIVATE);
	}

	void use_room_of_autosave() const {
		for (const int control : {IDC_AUTOSAVE_GROUP, IDC_AUTOSAVE_ENABLED, IDC_AUTOSAVE_DELAY_LABEL, IDC_AUTOSAVE_DELAY, IDC_AUTOSAVE_FALLBACK_LABEL, IDC_AUTOSAVE_FALLBACK, IDC_AUTOSAVE_STATUS}) ShowWindow(GetDlgItem(m_window, control), SW_HIDE);
		move(IDC_SYNC_GROUP, 0, kRoomOfAutosave);
		move(IDC_SYNC_IGNORE, 0, kRoomOfAutosave / 2);
		move(IDC_SYNC_STATUS, kRoomOfAutosave / 2, kRoomOfAutosave / 2);
		for (const int control : {IDC_SYNC_NOW, IDC_SYNC_DECISIONS, IDC_SYNC_BACKUPS, IDC_SYNC_RESTORE}) move(control, kRoomOfAutosave / 2, 0);
	}

	void on_command(WORD control, WORD code) {
		if (m_loading) return;
		bool edited = false;
		switch (control) {
		case IDC_AUTOSAVE_ENABLED: edited = code == BN_CLICKED; break;
		case IDC_SYNC_ROLE:
			edited = code == CBN_SELCHANGE;
			if (edited && role_shown() == settings::Role::follower && m_choices.size() <= 1) search();
			break;
		case IDC_AUTOSAVE_DELAY:
		case IDC_AUTOSAVE_FALLBACK:
		case IDC_SYNC_NAME:
		case IDC_SYNC_PORT:
		case IDC_SYNC_KEY:
		case IDC_SYNC_IGNORE: edited = code == EN_CHANGE; break;
		case IDC_FOLLOW_MAIN:
			edited = code == CBN_SELCHANGE;
			if (edited) on_choice_picked();
			break;
		case IDC_FOLLOW_ADDRESS:
			edited = code == EN_CHANGE;
			if (edited) on_address_typed();
			break;
		case IDC_FOLLOW_RETURN:
		case IDC_FOLLOW_TAGS:
			edited = code == BN_CLICKED;
			if (edited) m_follow_touched = true;
			break;
		case IDC_FOLLOW_REFRESH:
			if (code == BN_CLICKED) search();
			break;
		case IDC_SYNC_NOW:
			if (code == BN_CLICKED) follower_role::sync_now();
			break;
		case IDC_SYNC_DECISIONS:
			if (code == BN_CLICKED) decisions::show();
			break;
		case IDC_FOLLOW_OPTIONS:
			if (code == BN_CLICKED) {
				const std::shared_ptr<bool> alive = m_alive;
				MirrorRules rules = m_rules;
				const bool changed = MirrorOptions::run(m_window, rules);
				if (!*alive) return;
				if (changed) {
					m_rules = rules;
					m_follow_touched = true;
					edited = true;
				}
			}
			break;
		case IDC_SYNC_BACKUPS:
			if (code == BN_CLICKED) {
				std::string error;
				if (!backups::open_folder(error)) popup_message::g_show(("The backup folder " + backups::folder() + " could not be opened: " + error).c_str(), UNISON_DISPLAY_NAME);
			}
			break;
		case IDC_SYNC_RESTORE:
			if (code == BN_CLICKED) restore::show(m_window);
			return;
		default: break;
		}
		if (!edited) return;
		enable_controls();
		show_status();
		m_callback->on_state_changed();
	}

	std::uint32_t number_in(int control, std::uint32_t when_empty) const {
		BOOL valid = FALSE;
		const UINT value = GetDlgItemInt(m_window, control, &valid, FALSE);
		return valid ? value : when_empty;
	}

	std::string text_in(int control) const {
		pfc::string8 text;
		uGetDlgItemText(m_window, static_cast<UINT>(control), text);
		return text.get_ptr();
	}

	settings::Role role_shown() const {
		const LRESULT role = SendDlgItemMessageW(m_window, IDC_SYNC_ROLE, CB_GETCURSEL, 0, 0);
		return role == 1 ? settings::Role::main : role == 2 ? settings::Role::follower : settings::Role::off;
	}

	std::size_t choice_shown() const {
		const LRESULT index = SendDlgItemMessageW(m_window, IDC_FOLLOW_MAIN, CB_GETCURSEL, 0, 0);
		return index >= 0 && static_cast<std::size_t>(index) < m_choices.size() ? static_cast<std::size_t>(index) : 0;
	}

	Shown shown() const {
		Shown value;
		value.sync.role = role_shown();
		value.sync.name = text_in(IDC_SYNC_NAME);
		if (value.sync.name.empty()) value.sync.name = settings::computer_name();
		const std::uint32_t port = number_in(IDC_SYNC_PORT, kDefaultPort);
		value.sync.port = port >= 1 && port <= 65535 ? static_cast<std::uint16_t>(port) : kDefaultPort;
		value.sync.key = settings::trimmed(text_in(IDC_SYNC_KEY));
		value.sync.ignore_text = text_in(IDC_SYNC_IGNORE);
		if (!m_choices.empty()) {
			const Choice& choice = m_choices[choice_shown()];
			value.follow.main_id = choice.id;
			if (!choice.id.is_zero()) value.follow.main_name = choice.name;
		}
		value.follow.address = settings::trimmed(text_in(IDC_FOLLOW_ADDRESS));
		value.follow.deleted_mirrors_return = IsDlgButtonChecked(m_window, IDC_FOLLOW_RETURN) == BST_CHECKED;
		value.follow.read_tags = IsDlgButtonChecked(m_window, IDC_FOLLOW_TAGS) == BST_CHECKED;
		value.follow.keep_order = m_rules.keep_order;
		value.follow.keep_removed = m_rules.keep_removed;
		value.follow.keep_added = m_rules.keep_added;
		value.autosave.enabled = IsDlgButtonChecked(m_window, IDC_AUTOSAVE_ENABLED) == BST_CHECKED;
		value.autosave.delay_minutes = number_in(IDC_AUTOSAVE_DELAY, kAutosaveDefaultDelayMinutes);
		value.autosave.fallback_minutes = number_in(IDC_AUTOSAVE_FALLBACK, kAutosaveDefaultFallbackMinutes);
		value.autosave = sanitized(value.autosave);
		return value;
	}

	void show(const Shown& value) {
		m_loading = true;
		const int role = value.sync.role == settings::Role::main ? 1 : value.sync.role == settings::Role::follower ? 2 : 0;
		SendDlgItemMessageW(m_window, IDC_SYNC_ROLE, CB_SETCURSEL, static_cast<WPARAM>(role), 0);
		uSetDlgItemText(m_window, IDC_SYNC_NAME, value.sync.name.c_str());
		SetDlgItemInt(m_window, IDC_SYNC_PORT, value.sync.port, FALSE);
		uSetDlgItemText(m_window, IDC_SYNC_KEY, value.sync.key.c_str());
		uSetDlgItemText(m_window, IDC_SYNC_IGNORE, value.sync.ignore_text.c_str());
		CheckDlgButton(m_window, IDC_AUTOSAVE_ENABLED, value.autosave.enabled ? BST_CHECKED : BST_UNCHECKED);
		SetDlgItemInt(m_window, IDC_AUTOSAVE_DELAY, value.autosave.delay_minutes, FALSE);
		SetDlgItemInt(m_window, IDC_AUTOSAVE_FALLBACK, value.autosave.fallback_minutes, FALSE);
		m_loading = false;
		show_follow(value.follow);
		enable_controls();
	}

	void show_follow(const settings::Follow& follow) {
		m_loading = true;
		uSetDlgItemText(m_window, IDC_FOLLOW_ADDRESS, follow.address.c_str());
		CheckDlgButton(m_window, IDC_FOLLOW_RETURN, follow.deleted_mirrors_return ? BST_CHECKED : BST_UNCHECKED);
		CheckDlgButton(m_window, IDC_FOLLOW_TAGS, follow.read_tags ? BST_CHECKED : BST_UNCHECKED);
		m_rules = MirrorRules{follow.keep_order, follow.keep_removed, follow.keep_added};
		m_loading = false;
		m_known = follow;
		m_typed_address = follow.main_id.is_zero() ? follow.address : std::string();
		list_choices(follow.main_id);
		m_follow_loaded = follow;
		m_follow_touched = false;
	}

	void list_choices(const Id& selected) {
		m_choices.clear();
		Choice any;
		any.label = "The address typed below";
		m_choices.push_back(any);
		if (!m_known.main_id.is_zero()) {
			Choice known;
			known.id = m_known.main_id;
			known.name = m_known.main_name;
			known.address = m_known.address;
			known.label = m_known.main_name + (m_known.address.empty() ? std::string() : ", last at " + without_default_port(m_known.address));
			m_choices.push_back(known);
		}
		for (const net::FoundMain& found : m_found) {
			const std::string label = found.name + " at " + without_default_port(found.address) + (found.key_required ? " (key needed)" : "");
			const auto same = std::find_if(m_choices.begin(), m_choices.end(), [&found](const Choice& choice) { return choice.id == found.id; });
			if (same != m_choices.end()) {
				same->address = found.address;
				same->label = label;
				continue;
			}
			Choice choice;
			choice.id = found.id;
			choice.name = found.name;
			choice.address = found.address;
			choice.label = label;
			m_choices.push_back(choice);
		}
		m_loading = true;
		SendDlgItemMessageW(m_window, IDC_FOLLOW_MAIN, CB_RESETCONTENT, 0, 0);
		std::size_t pick = 0;
		LONG widest = 0;
		const HWND list = GetDlgItem(m_window, IDC_FOLLOW_MAIN);
		const HDC canvas = GetDC(list);
		const HGDIOBJ font_before = SelectObject(canvas, reinterpret_cast<HGDIOBJ>(SendMessageW(list, WM_GETFONT, 0, 0)));
		for (std::size_t i = 0; i < m_choices.size(); ++i) {
			const std::wstring label = pfc::stringcvt::string_wide_from_utf8(m_choices[i].label.c_str()).get_ptr();
			SendMessageW(list, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(label.c_str()));
			if (!selected.is_zero() && m_choices[i].id == selected) pick = i;
			SIZE size = {};
			GetTextExtentPoint32W(canvas, label.c_str(), static_cast<int>(label.size()), &size);
			widest = (std::max)(widest, size.cx);
		}
		SelectObject(canvas, font_before);
		ReleaseDC(list, canvas);
		SendMessageW(list, CB_SETDROPPEDWIDTH, static_cast<WPARAM>(widest + 3 * GetSystemMetrics(SM_CXVSCROLL) / 2), 0);
		SendMessageW(list, CB_SETCURSEL, pick, 0);
		m_loading = false;
	}

	void on_choice_picked() {
		m_follow_touched = true;
		const Choice& choice = m_choices[choice_shown()];
		if (!choice.id.is_zero() && choice.address.empty()) return;
		m_loading = true;
		uSetDlgItemText(m_window, IDC_FOLLOW_ADDRESS, (choice.id.is_zero() ? m_typed_address : choice.address).c_str());
		m_loading = false;
	}

	void on_address_typed() {
		m_follow_touched = true;
		m_typed_address = text_in(IDC_FOLLOW_ADDRESS);
		const std::size_t index = choice_shown();
		if (index == 0 || m_choices[index].address == text_in(IDC_FOLLOW_ADDRESS)) return;
		m_loading = true;
		SendDlgItemMessageW(m_window, IDC_FOLLOW_MAIN, CB_SETCURSEL, 0, 0);
		m_loading = false;
	}

	void search() {
		if (m_searching || !runtime::running()) return;
		if (!m_finder) m_finder = std::make_unique<net::Finder>(runtime::reactor(), windows_platform());
		m_searching = true;
		m_search_note.clear();
		const HWND button = GetDlgItem(m_window, IDC_FOLLOW_REFRESH);
		uSetWindowText(button, "Searching");
		if (GetFocus() == button) SetFocus(GetDlgItem(m_window, IDC_FOLLOW_MAIN));
		EnableWindow(button, FALSE);
		m_finder->query(settings::discovery_port(), [this](std::vector<net::FoundMain> found, std::string error) { on_found(std::move(found), error); });
	}

	void on_found(std::vector<net::FoundMain> found, const std::string& error) {
		m_searching = false;
		if (!m_window) return;
		uSetDlgItemText(m_window, IDC_FOLLOW_REFRESH, "&Search");
		EnableWindow(GetDlgItem(m_window, IDC_FOLLOW_REFRESH), TRUE);
		if (settings::sync().role == settings::Role::main) {
			const Id own = settings::instance_id();
			found.erase(std::remove_if(found.begin(), found.end(), [&own](const net::FoundMain& entry) { return entry.id == own; }), found.end());
		}
		m_found = std::move(found);
		std::vector<Id> distinct;
		for (const net::FoundMain& entry : m_found) {
			if (std::find(distinct.begin(), distinct.end(), entry.id) == distinct.end()) distinct.push_back(entry.id);
		}
		Id selected = m_choices.empty() ? Id() : m_choices[choice_shown()].id;
		const bool nothing_chosen = selected.is_zero() && text_in(IDC_FOLLOW_ADDRESS).empty();
		if (nothing_chosen && distinct.size() == 1) selected = distinct.front();
		list_choices(selected);
		if (nothing_chosen && distinct.size() == 1) {
			on_choice_picked();
			m_callback->on_state_changed();
		}
		if (!error.empty()) m_search_note = "The search failed: " + error + ".";
		else if (distinct.empty()) m_search_note = "The search found no leader on this network.";
		else m_search_note = "The search found " + std::to_string(distinct.size()) + (distinct.size() == 1 ? " leader." : " leaders.");
		m_leaders_found = distinct.size();
		show_status();
	}

	void enable_controls() {
		const bool applies = autosave::applies_to_this_foobar2000();
		const bool on = applies && IsDlgButtonChecked(m_window, IDC_AUTOSAVE_ENABLED) == BST_CHECKED;
		EnableWindow(GetDlgItem(m_window, IDC_AUTOSAVE_ENABLED), applies);
		for (int control : {IDC_AUTOSAVE_DELAY_LABEL, IDC_AUTOSAVE_DELAY, IDC_AUTOSAVE_FALLBACK_LABEL, IDC_AUTOSAVE_FALLBACK}) {
			EnableWindow(GetDlgItem(m_window, control), on);
		}
		const settings::Role role = role_shown();
		for (int control : {IDC_SYNC_PORT_LABEL, IDC_SYNC_PORT}) {
			ShowWindow(GetDlgItem(m_window, control), role == settings::Role::main ? SW_SHOW : SW_HIDE);
		}
		for (int control : {IDC_FOLLOW_MAIN_LABEL, IDC_FOLLOW_MAIN, IDC_FOLLOW_REFRESH, IDC_FOLLOW_ADDRESS_LABEL, IDC_FOLLOW_ADDRESS, IDC_FOLLOW_RETURN, IDC_FOLLOW_TAGS, IDC_FOLLOW_OPTIONS, IDC_SYNC_NOW, IDC_SYNC_DECISIONS}) {
			ShowWindow(GetDlgItem(m_window, control), role == settings::Role::follower ? SW_SHOW : SW_HIDE);
		}
		EnableWindow(GetDlgItem(m_window, IDC_SYNC_NOW), follower_role::running());
		EnableWindow(GetDlgItem(m_window, IDC_SYNC_DECISIONS), follower_role::running());
	}

	std::string advice(settings::Role role) const {
		if (role == settings::Role::main) return "Press Apply to share this foobar2000's playlists as the leader.";
		if (role == settings::Role::off) return "Press Apply to stop sharing or mirroring playlists.";
		const settings::Follow chosen = shown().follow;
		if (!chosen.main_id.is_zero() || !chosen.address.empty()) return "Press Apply to mirror the playlists of the leader chosen above.";
		if (m_searching) return "Looking for a leader on this network.";
		if (m_leaders_found > 1) return "Pick a leader above, then press Apply.";
		return "Type the leader's address above, or press Apply and this PC keeps looking for a leader.";
	}

	bool another_leader_chosen(const settings::Follow& applied) const {
		if (!m_follow_touched || role_shown() != settings::Role::follower) return false;
		const settings::Follow chosen = shown().follow;
		return chosen.main_id != applied.main_id || chosen.address != applied.address;
	}

	void show_status() {
		if (!m_window) return;
		const settings::Follow follow = settings::follow();
		if (!(follow == m_follow_loaded) && !m_follow_touched) {
			show_follow(follow);
			m_callback->on_state_changed();
		}
		const settings::Role role = role_shown();
		std::string status = role == settings::sync().role && !another_leader_chosen(follow) ? roles::status_text() : advice(role);
		if (!m_search_note.empty() && role == settings::Role::follower) status += " " + m_search_note;
		if (status != m_status) {
			m_status = status;
			set_text(m_window, IDC_SYNC_STATUS, status);
			tip(TTM_UPDATETIPTEXTW, pfc::stringcvt::string_wide_from_utf8(status.c_str()).get_ptr());
		}
		set_text(m_window, IDC_AUTOSAVE_STATUS, autosave::status_text());
		const std::size_t waiting = follower_role::decisions_waiting();
		set_text(m_window, IDC_SYNC_DECISIONS, waiting == 0 ? std::string("&Decisions") : "&Decisions (" + std::to_string(waiting) + ")");
		EnableWindow(GetDlgItem(m_window, IDC_SYNC_NOW), follower_role::running());
		EnableWindow(GetDlgItem(m_window, IDC_SYNC_DECISIONS), follower_role::running());
	}

	const preferences_page_callback::ptr m_callback;
	HWND m_window = nullptr;
	bool m_loading = false;
	bool m_searching = false;
	bool m_follow_touched = false;
	settings::Follow m_follow_loaded;
	settings::Follow m_known;
	std::vector<net::FoundMain> m_found;
	std::vector<Choice> m_choices;
	std::unique_ptr<net::Finder> m_finder;
	std::string m_search_note;
	std::size_t m_leaders_found = 0;
	std::string m_typed_address;
	std::string m_status;
	HWND m_tip = nullptr;
	std::unique_ptr<sync_status::Listener> m_listener;
	fb2k::CCoreDarkModeHooks m_dark;
	MirrorRules m_rules;
	std::shared_ptr<bool> m_alive = std::make_shared<bool>(true);
};

class Page : public preferences_page_v3 {
public:
	const char* get_name() override {
		return UNISON_DISPLAY_NAME;
	}
	GUID get_guid() override {
		return guid_preferences_page;
	}
	GUID get_parent_guid() override {
		return guid_tools;
	}
	preferences_page_instance::ptr instantiate(fb2k::hwnd_t parent, preferences_page_callback::ptr callback) override {
		return fb2k::service_new<PageInstance>(parent, callback);
	}
};

preferences_page_factory_t<Page> page_factory;

}

}
