#include "host/pch.h"

#include "host/dialogs.h"
#include "host/version.h"

namespace unison {

bool ask(HWND parent, const std::string& question) {
	constexpr UINT kStyle = MB_YESNO | MB_ICONQUESTION | MB_DEFBUTTON2;
	if (core_version_info_v2::get()->test_version(2, 0, 0, 0)) return popup_message_v3::get()->messageBox(parent, question.c_str(), UNISON_DISPLAY_NAME, kStyle) == IDYES;
	return uMessageBox(parent, question.c_str(), UNISON_DISPLAY_NAME, kStyle) == IDYES;
}

void set_text(HWND dialog, int control, const std::string& text) {
	const HWND window = GetDlgItem(dialog, control);
	pfc::string8 shown;
	uGetWindowText(window, shown);
	if (text != shown.get_ptr()) uSetWindowText(window, text.c_str());
}

}
