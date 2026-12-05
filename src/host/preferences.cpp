#include "host/pch.h"

#include "host/autosave.h"
#include "host/backups.h"
#include "host/decisions.h"
#include "host/follower_role.h"
#include "host/platform_win.h"
#include "host/resource.h"
#include "host/roles.h"
#include "host/runtime.h"
#include "host/settings.h"
#include "host/sync_status.h"
#include "host/version.h"
#include "net/finder.h"

namespace unison {

namespace {

constexpr GUID guid_preferences_page = {0x478e4c81, 0x075a, 0x4232, {0x80, 0x8a, 0x20, 0xd3, 0xdb, 0x2f, 0xa4, 0xd7}};
constexpr GUID guid_manager_page = {0xeed88a59, 0x2b3d, 0x4c39, {0x90, 0x4a, 0x22, 0x23, 0xc9, 0x8b, 0xcd, 0x6b}};
constexpr UINT_PTR kStatusTimer = 1;
constexpr UINT kStatusIntervalMs = 2000;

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
			self->m_window = window;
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
		case IDC_OPTION_LEADER_ORDER: {
			const std::size_t changed = follower_role::use_leader_order();
			uSetDlgItemText(window, IDC_OPTION_RESULT, changed == 0 ? "No mirror has an order of its own." : (std::to_string(changed) + (changed == 1 ? " mirror goes" : " mirrors go") + " back to the leader's order as soon as the leader sends it.").c_str());
			return TRUE;
		}
		case IDC_OPTION_EXACT: {
			const int answer = MessageBoxW(window, L"Every mirror with changes of yours becomes an exact copy of the leader's playlist again: the leader's order, tracks you removed back, tracks you added gone. Each one is saved to a backup first. Go ahead?", L"Unison", MB_YESNO | MB_ICONQUESTION | MB_DEFBUTTON2);
			if (answer != IDYES) return TRUE;
			const std::size_t queued = follower_role::make_exact_copies();
			uSetDlgItemText(window, IDC_OPTION_RESULT, queued == 0 ? "Every mirror is already an exact copy of the leader's playlist." : (std::to_string(queued) + (queued == 1 ? " mirror is" : " mirrors are") + " saved to a backup and then made " + (queued == 1 ? "an exact copy" : "exact copies") + " again.").c_str());
			return TRUE;
		}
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

	MirrorRules m_rules;
	HWND m_window = nullptr;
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
		m_finder.reset();
		if (m_window) DestroyWindow(m_window);
	}

	t_uint32 get_state() override {
		t_uint32 result = preferences_state::resettable | preferences_state::dark_mode_supported;
		if (m_window && !(shown() == stored())) result |= preferences_state::changed;
		return result;
	}

	fb2k::hwnd_t get_wnd() override {
		return m_window;
	}

	void apply() override {
		if (!m_window) return;
		const Shown value = shown();
		settings::set_sync(value.sync);
		settings::set_follow(value.follow);
		settings::set_autosave(value.autosave);
		settings::keep_now();
		autosave::settings_changed();
		roles::settings_changed();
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
		m_follow_touched = true;
		m_callback->on_state_changed();
	}

private:
	static Shown stored() {
		return Shown{settings::sync(), settings::follow(), settings::autosave()};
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
			if (w == kStatusTimer) self->show_status();
			return TRUE;
		case WM_NCDESTROY:
			KillTimer(window, kStatusTimer);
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
		SendDlgItemMessageW(m_window, IDC_FOLLOW_ADDRESS, EM_SETLIMITTEXT, 60, 0);
		SendDlgItemMessageW(m_window, IDC_AUTOSAVE_DELAY, EM_SETLIMITTEXT, 4, 0);
		SendDlgItemMessageW(m_window, IDC_AUTOSAVE_FALLBACK, EM_SETLIMITTEXT, 4, 0);
		show(stored());
		show_status();
		SetTimer(m_window, kStatusTimer, kStatusIntervalMs, nullptr);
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
			if (code == BN_CLICKED) {
				follower_role::sync_now();
				show_status();
			}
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
		default: break;
		}
		if (!edited) return;
		enable_controls();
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
		value.sync.key = text_in(IDC_SYNC_KEY);
		value.sync.ignore_text = text_in(IDC_SYNC_IGNORE);
		if (!m_choices.empty()) {
			const Choice& choice = m_choices[choice_shown()];
			value.follow.main_id = choice.id;
			if (!choice.id.is_zero()) value.follow.main_name = choice.name;
		}
		value.follow.address = text_in(IDC_FOLLOW_ADDRESS);
		value.follow.deleted_mirrors_return = IsDlgButtonChecked(m_window, IDC_FOLLOW_RETURN) == BST_CHECKED;
		value.follow.read_tags = IsDlgButtonChecked(m_window, IDC_FOLLOW_TAGS) == BST_CHECKED;
		value.follow.keep_order = m_rules.keep_order;
		value.follow.keep_removed = m_rules.keep_removed;
		value.follow.keep_added = m_rules.keep_added;
		value.autosave.enabled = IsDlgButtonChecked(m_window, IDC_AUTOSAVE_ENABLED) == BST_CHECKED;
		value.autosave.delay_minutes = number_in(IDC_AUTOSAVE_DELAY, kAutosaveMinDelayMinutes);
		value.autosave.fallback_minutes = number_in(IDC_AUTOSAVE_FALLBACK, 0);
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
		for (std::size_t i = 0; i < m_choices.size(); ++i) {
			const pfc::stringcvt::string_wide_from_utf8 wide(m_choices[i].label.c_str());
			SendDlgItemMessageW(m_window, IDC_FOLLOW_MAIN, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(wide.get_ptr()));
			if (!selected.is_zero() && m_choices[i].id == selected) pick = i;
		}
		SendDlgItemMessageW(m_window, IDC_FOLLOW_MAIN, CB_SETCURSEL, pick, 0);
		m_loading = false;
	}

	void on_choice_picked() {
		m_follow_touched = true;
		const Choice& choice = m_choices[choice_shown()];
		if (choice.id.is_zero() || choice.address.empty()) return;
		m_loading = true;
		uSetDlgItemText(m_window, IDC_FOLLOW_ADDRESS, choice.address.c_str());
		m_loading = false;
	}

	void on_address_typed() {
		m_follow_touched = true;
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
		uSetDlgItemText(m_window, IDC_FOLLOW_REFRESH, "Searching");
		EnableWindow(GetDlgItem(m_window, IDC_FOLLOW_REFRESH), FALSE);
		m_finder->query(settings::discovery_port(), [this](std::vector<net::FoundMain> found, std::string error) { on_found(std::move(found), error); });
	}

	void on_found(std::vector<net::FoundMain> found, const std::string& error) {
		m_searching = false;
		if (!m_window) return;
		uSetDlgItemText(m_window, IDC_FOLLOW_REFRESH, "Search");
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

	void show_text(int control, const std::string& text, std::string& last) {
		if (text == last) return;
		last = text;
		uSetDlgItemText(m_window, static_cast<UINT>(control), text.c_str());
	}

	void show_status() {
		if (!m_window) return;
		const settings::Follow follow = settings::follow();
		if (!(follow == m_follow_loaded) && !m_follow_touched) {
			show_follow(follow);
			m_callback->on_state_changed();
		}
		const settings::Role shown_role = role_shown();
		std::string status = roles::status_text();
		if (shown_role != settings::sync().role) {
			if (shown_role == settings::Role::main) status = "Press Apply to share this foobar2000's playlists as the leader.";
			else if (shown_role == settings::Role::follower) status = "Press Apply to mirror the playlists of the leader chosen above.";
			else status = "Press Apply to stop sharing or mirroring playlists.";
		}
		if (!m_search_note.empty() && shown_role == settings::Role::follower) status += " " + m_search_note;
		show_text(IDC_SYNC_STATUS, status, m_sync_status);
		show_text(IDC_AUTOSAVE_STATUS, autosave::status_text(), m_autosave_status);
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
	std::string m_sync_status = "\x01";
	std::string m_autosave_status = "\x01";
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

class ManagerPageInstance : public preferences_page_instance {
public:
	ManagerPageInstance(HWND parent, preferences_page_callback::ptr callback) : m_callback(callback) {
		m_window = CreateDialogParamW(core_api::get_my_instance(), MAKEINTRESOURCEW(IDD_MANAGER_PREFERENCES), parent, &ManagerPageInstance::dialog_proc, reinterpret_cast<LPARAM>(this));
	}

	~ManagerPageInstance() {
		if (m_window) DestroyWindow(m_window);
	}

	t_uint32 get_state() override {
		t_uint32 result = preferences_state::resettable | preferences_state::dark_mode_supported;
		if (m_window && symbols_shown() != settings::status_symbols()) result |= preferences_state::changed;
		return result;
	}

	fb2k::hwnd_t get_wnd() override {
		return m_window;
	}

	void apply() override {
		if (!m_window) return;
		settings::set_status_symbols(symbols_shown());
		settings::keep_now();
		sync_status::changed();
		m_callback->on_state_changed();
	}

	void reset() override {
		if (!m_window) return;
		show(false);
		m_callback->on_state_changed();
	}

private:
	static INT_PTR CALLBACK dialog_proc(HWND window, UINT message, WPARAM w, LPARAM l) {
		try {
			if (message == WM_INITDIALOG) {
				SetWindowLongPtrW(window, DWLP_USER, l);
				auto* self = reinterpret_cast<ManagerPageInstance*>(l);
				self->m_window = window;
				self->m_dark.AddDialogWithControls(window);
				for (const wchar_t* look : {L"Short words", L"Symbols with a tooltip"}) SendDlgItemMessageW(window, IDC_MANAGER_LOOK, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(look));
				self->show(settings::status_symbols());
				return FALSE;
			}
			auto* self = reinterpret_cast<ManagerPageInstance*>(GetWindowLongPtrW(window, DWLP_USER));
			if (!self) return FALSE;
			if (message == WM_COMMAND && LOWORD(w) == IDC_MANAGER_LOOK && HIWORD(w) == CBN_SELCHANGE) {
				self->m_callback->on_state_changed();
				return TRUE;
			}
			if (message == WM_NCDESTROY) {
				SetWindowLongPtrW(window, DWLP_USER, 0);
				self->m_window = nullptr;
			}
			return FALSE;
		} catch (...) {
			return FALSE;
		}
	}

	void show(bool symbols) {
		SendDlgItemMessageW(m_window, IDC_MANAGER_LOOK, CB_SETCURSEL, symbols ? 1 : 0, 0);
	}

	bool symbols_shown() const {
		return SendDlgItemMessageW(m_window, IDC_MANAGER_LOOK, CB_GETCURSEL, 0, 0) == 1;
	}

	const preferences_page_callback::ptr m_callback;
	HWND m_window = nullptr;
	fb2k::CCoreDarkModeHooks m_dark;
};

class ManagerPage : public preferences_page_v3 {
public:
	const char* get_name() override {
		return "Unison Playlist Manager";
	}
	GUID get_guid() override {
		return guid_manager_page;
	}
	GUID get_parent_guid() override {
		return guid_preferences_page;
	}
	preferences_page_instance::ptr instantiate(fb2k::hwnd_t parent, preferences_page_callback::ptr callback) override {
		return fb2k::service_new<ManagerPageInstance>(parent, callback);
	}
};

preferences_page_factory_t<ManagerPage> manager_page_factory;

}

}
