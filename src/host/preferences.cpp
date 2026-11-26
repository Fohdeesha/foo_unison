#include "host/pch.h"

#include "host/autosave.h"
#include "host/resource.h"
#include "host/settings.h"
#include "host/version.h"

namespace unison {

namespace {

constexpr GUID guid_preferences_page = {0x478e4c81, 0x075a, 0x4232, {0x80, 0x8a, 0x20, 0xd3, 0xdb, 0x2f, 0xa4, 0xd7}};
constexpr UINT_PTR kStatusTimer = 1;
constexpr UINT kStatusIntervalMs = 2000;

class PageInstance : public preferences_page_instance {
public:
	PageInstance(HWND parent, preferences_page_callback::ptr callback) : m_callback(callback) {
		m_window = CreateDialogParamW(core_api::get_my_instance(), MAKEINTRESOURCEW(IDD_PREFERENCES), parent, &PageInstance::dialog_proc, reinterpret_cast<LPARAM>(this));
	}

	~PageInstance() {
		if (m_window) DestroyWindow(m_window);
	}

	t_uint32 get_state() override {
		t_uint32 result = preferences_state::resettable | preferences_state::dark_mode_supported;
		if (m_window && shown() != settings::autosave()) result |= preferences_state::changed;
		return result;
	}

	fb2k::hwnd_t get_wnd() override {
		return m_window;
	}

	void apply() override {
		if (!m_window) return;
		const AutosaveSettings value = shown();
		settings::set_autosave(value);
		autosave::settings_changed();
		show(value);
		show_status();
		m_callback->on_state_changed();
	}

	void reset() override {
		if (!m_window) return;
		show(AutosaveSettings());
		m_callback->on_state_changed();
	}

private:
	static INT_PTR CALLBACK dialog_proc(HWND window, UINT message, WPARAM w, LPARAM l) {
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
		SendDlgItemMessageW(m_window, IDC_AUTOSAVE_DELAY, EM_SETLIMITTEXT, 4, 0);
		SendDlgItemMessageW(m_window, IDC_AUTOSAVE_FALLBACK, EM_SETLIMITTEXT, 4, 0);
		show(settings::autosave());
		show_status();
		SetTimer(m_window, kStatusTimer, kStatusIntervalMs, nullptr);
	}

	void on_command(WORD control, WORD code) {
		if (m_loading) return;
		const bool edited = (control == IDC_AUTOSAVE_ENABLED && code == BN_CLICKED) || ((control == IDC_AUTOSAVE_DELAY || control == IDC_AUTOSAVE_FALLBACK) && code == EN_CHANGE);
		if (!edited) return;
		enable_controls();
		m_callback->on_state_changed();
	}

	std::uint32_t number_in(int control, std::uint32_t when_empty) const {
		BOOL valid = FALSE;
		const UINT value = GetDlgItemInt(m_window, control, &valid, FALSE);
		return valid ? value : when_empty;
	}

	AutosaveSettings shown() const {
		AutosaveSettings value;
		value.enabled = IsDlgButtonChecked(m_window, IDC_AUTOSAVE_ENABLED) == BST_CHECKED;
		value.delay_minutes = number_in(IDC_AUTOSAVE_DELAY, kAutosaveMinDelayMinutes);
		value.fallback_minutes = number_in(IDC_AUTOSAVE_FALLBACK, 0);
		return sanitized(value);
	}

	void show(const AutosaveSettings& value) {
		m_loading = true;
		CheckDlgButton(m_window, IDC_AUTOSAVE_ENABLED, value.enabled ? BST_CHECKED : BST_UNCHECKED);
		SetDlgItemInt(m_window, IDC_AUTOSAVE_DELAY, value.delay_minutes, FALSE);
		SetDlgItemInt(m_window, IDC_AUTOSAVE_FALLBACK, value.fallback_minutes, FALSE);
		m_loading = false;
		enable_controls();
	}

	void enable_controls() {
		const bool applies = autosave::applies_to_this_foobar2000();
		const bool on = applies && IsDlgButtonChecked(m_window, IDC_AUTOSAVE_ENABLED) == BST_CHECKED;
		EnableWindow(GetDlgItem(m_window, IDC_AUTOSAVE_ENABLED), applies);
		for (int control : {IDC_AUTOSAVE_DELAY_LABEL, IDC_AUTOSAVE_DELAY, IDC_AUTOSAVE_FALLBACK_LABEL, IDC_AUTOSAVE_FALLBACK}) {
			EnableWindow(GetDlgItem(m_window, control), on);
		}
	}

	void show_status() {
		if (!m_window) return;
		const std::wstring text = pfc::stringcvt::string_wide_from_utf8(autosave::status_text().c_str()).get_ptr();
		if (text == m_status) return;
		m_status = text;
		SetDlgItemTextW(m_window, IDC_AUTOSAVE_STATUS, text.c_str());
	}

	const preferences_page_callback::ptr m_callback;
	HWND m_window = nullptr;
	bool m_loading = false;
	std::wstring m_status;
	fb2k::CCoreDarkModeHooks m_dark;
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
