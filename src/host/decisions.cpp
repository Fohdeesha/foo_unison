#include "host/pch.h"

#include "host/decisions.h"
#include "host/follower_role.h"
#include "host/resource.h"

namespace unison::decisions {

namespace {

constexpr UINT_PTR kRefreshTimer = 1;
constexpr UINT kRefreshIntervalMs = 1000;
constexpr std::size_t kNamesShown = 12;

struct State {
	HWND window = nullptr;
	unsigned revision = 0;
	std::vector<Clash> clashes;
	std::vector<PendingDeletion> deletions;
	std::vector<NotWanted> skipped;
	std::unique_ptr<fb2k::CCoreDarkModeHooks> dark;
};

State& state() {
	static State instance;
	return instance;
}

void add_line(HWND window, int list, const std::string& text) {
	const pfc::stringcvt::string_wide_from_utf8 wide(text.c_str());
	SendDlgItemMessageW(window, list, LB_ADDSTRING, 0, reinterpret_cast<LPARAM>(wide.get_ptr()));
}

std::size_t selected(HWND window, int list, std::size_t count) {
	const LRESULT index = SendDlgItemMessageW(window, list, LB_GETCURSEL, 0, 0);
	return index >= 0 && static_cast<std::size_t>(index) < count ? static_cast<std::size_t>(index) : count;
}

std::string tracks(std::size_t count) {
	return std::to_string(count) + (count == 1 ? " track" : " tracks");
}

void enable_buttons(HWND window) {
	State& s = state();
	const bool clash = selected(window, IDC_CLASH_LIST, s.clashes.size()) < s.clashes.size();
	for (int button : {IDC_CLASH_KEEP, IDC_CLASH_REPLACE, IDC_CLASH_SKIP}) EnableWindow(GetDlgItem(window, button), clash);
	for (int button : {IDC_CLASH_KEEP_ALL, IDC_CLASH_REPLACE_ALL, IDC_CLASH_SKIP_ALL}) EnableWindow(GetDlgItem(window, button), !s.clashes.empty());
	for (int button : {IDC_DELETE_YES, IDC_DELETE_NO}) EnableWindow(GetDlgItem(window, button), !s.deletions.empty());
	EnableWindow(GetDlgItem(window, IDC_SKIPPED_AGAIN), selected(window, IDC_SKIPPED_LIST, s.skipped.size()) < s.skipped.size());
}

void refresh(HWND window) {
	State& s = state();
	s.revision = follower_role::decisions_revision();
	const bool clash_chosen = selected(window, IDC_CLASH_LIST, s.clashes.size()) < s.clashes.size();
	const std::size_t clash_before = selected(window, IDC_CLASH_LIST, s.clashes.size());
	const std::size_t skipped_before = selected(window, IDC_SKIPPED_LIST, s.skipped.size());
	s.clashes = follower_role::clashes();
	s.deletions = follower_role::pending_deletions();
	s.skipped = follower_role::not_wanted();

	SendDlgItemMessageW(window, IDC_CLASH_LIST, LB_RESETCONTENT, 0, 0);
	for (const Clash& clash : s.clashes) add_line(window, IDC_CLASH_LIST, "\"" + clash.name + "\": " + tracks(clash.local_entries) + " here, " + tracks(clash.main_entries) + " on the leader");
	if (clash_chosen && !s.clashes.empty()) SendDlgItemMessageW(window, IDC_CLASH_LIST, LB_SETCURSEL, (std::min)(clash_before, s.clashes.size() - 1), 0);

	std::string question = "The leader removed no playlists that need a decision.";
	if (!s.deletions.empty()) {
		question = "The leader removed " + std::to_string(s.deletions.size()) + (s.deletions.size() == 1 ? " playlist: " : " playlists: ");
		for (std::size_t i = 0; i < s.deletions.size() && i < kNamesShown; ++i) question += (i == 0 ? "\"" : ", \"") + s.deletions[i].name + "\"";
		if (s.deletions.size() > kNamesShown) question += " and " + std::to_string(s.deletions.size() - kNamesShown) + " more";
		question += s.deletions.size() == 1 ? ". Delete it here too?" : ". Delete them here too?";
	}
	uSetDlgItemText(window, IDC_DELETE_TEXT, question.c_str());
	uSetDlgItemText(window, IDC_DELETE_YES, s.deletions.size() == 1 ? "Delete it" : "Delete them");
	uSetDlgItemText(window, IDC_DELETE_NO, s.deletions.size() == 1 ? "Keep it" : "Keep them");

	SendDlgItemMessageW(window, IDC_SKIPPED_LIST, LB_RESETCONTENT, 0, 0);
	for (const NotWanted& item : s.skipped) add_line(window, IDC_SKIPPED_LIST, item.name.empty() ? std::string("(no name)") : item.name);
	if (!s.skipped.empty() && skipped_before < s.skipped.size()) SendDlgItemMessageW(window, IDC_SKIPPED_LIST, LB_SETCURSEL, skipped_before, 0);
	enable_buttons(window);
}

void decide_clash(HWND window, ClashChoice choice) {
	State& s = state();
	const std::size_t index = selected(window, IDC_CLASH_LIST, s.clashes.size());
	if (index >= s.clashes.size()) return;
	follower_role::resolve_clash(s.clashes[index].id, choice);
	refresh(window);
}

void decide_all_clashes(HWND window, ClashChoice choice) {
	State& s = state();
	if (s.clashes.empty()) return;
	std::vector<Id> ids;
	for (const Clash& clash : s.clashes) ids.push_back(clash.id);
	if (choice == ClashChoice::replace_mine) {
		const std::string question = "Replace " + std::string(ids.size() == 1 ? "your playlist" : "all " + std::to_string(ids.size()) + " of your playlists") + " listed here with the leader's? Each one is saved to a backup first.";
		const pfc::stringcvt::string_wide_from_utf8 wide(question.c_str());
		if (MessageBoxW(window, wide.get_ptr(), L"Unison", MB_YESNO | MB_ICONQUESTION | MB_DEFBUTTON2) != IDYES) return;
	}
	for (const Id& id : ids) follower_role::resolve_clash(id, choice);
	refresh(window);
}

void decide_deletions(HWND window, bool delete_them) {
	State& s = state();
	if (s.deletions.empty()) return;
	std::vector<Id> shown;
	for (const PendingDeletion& item : s.deletions) shown.push_back(item.id);
	follower_role::resolve_deletions(delete_them, shown);
	refresh(window);
}

void mirror_again(HWND window) {
	State& s = state();
	const std::size_t index = selected(window, IDC_SKIPPED_LIST, s.skipped.size());
	if (index >= s.skipped.size()) return;
	follower_role::mirror_again(s.skipped[index].id);
	refresh(window);
}

void on_command(HWND window, WORD control, WORD code) {
	switch (control) {
	case IDC_CLASH_LIST:
	case IDC_SKIPPED_LIST:
		if (code == LBN_SELCHANGE) enable_buttons(window);
		break;
	case IDC_CLASH_KEEP:
		if (code == BN_CLICKED) decide_clash(window, ClashChoice::keep_mine);
		break;
	case IDC_CLASH_REPLACE:
		if (code == BN_CLICKED) decide_clash(window, ClashChoice::replace_mine);
		break;
	case IDC_CLASH_SKIP:
		if (code == BN_CLICKED) decide_clash(window, ClashChoice::do_not_mirror);
		break;
	case IDC_CLASH_KEEP_ALL:
		if (code == BN_CLICKED) decide_all_clashes(window, ClashChoice::keep_mine);
		break;
	case IDC_CLASH_REPLACE_ALL:
		if (code == BN_CLICKED) decide_all_clashes(window, ClashChoice::replace_mine);
		break;
	case IDC_CLASH_SKIP_ALL:
		if (code == BN_CLICKED) decide_all_clashes(window, ClashChoice::do_not_mirror);
		break;
	case IDC_DELETE_YES:
		if (code == BN_CLICKED) decide_deletions(window, true);
		break;
	case IDC_DELETE_NO:
		if (code == BN_CLICKED) decide_deletions(window, false);
		break;
	case IDC_SKIPPED_AGAIN:
		if (code == BN_CLICKED) mirror_again(window);
		break;
	case IDCANCEL:
		DestroyWindow(window);
		break;
	default: break;
	}
}

INT_PTR CALLBACK dialog_proc(HWND window, UINT message, WPARAM w, LPARAM) {
	State& s = state();
	try {
		switch (message) {
		case WM_INITDIALOG:
			s.window = window;
			s.dark = std::make_unique<fb2k::CCoreDarkModeHooks>();
			s.dark->AddDialogWithControls(window);
			modeless_dialog_manager::g_add(window);
			refresh(window);
			SetTimer(window, kRefreshTimer, kRefreshIntervalMs, nullptr);
			return TRUE;
		case WM_COMMAND:
			on_command(window, LOWORD(w), HIWORD(w));
			return TRUE;
		case WM_TIMER:
			if (w != kRefreshTimer) return FALSE;
			if (!follower_role::running()) DestroyWindow(window);
			else if (follower_role::decisions_revision() != s.revision) refresh(window);
			return TRUE;
		case WM_CLOSE:
			DestroyWindow(window);
			return TRUE;
		case WM_DESTROY:
			KillTimer(window, kRefreshTimer);
			modeless_dialog_manager::g_remove(window);
			s.window = nullptr;
			s.dark.reset();
			s.clashes.clear();
			s.deletions.clear();
			s.skipped.clear();
			return TRUE;
		default:
			return FALSE;
		}
	} catch (...) {
		return FALSE;
	}
}

}

void show() {
	State& s = state();
	if (!follower_role::running()) return;
	if (s.window) {
		refresh(s.window);
		ShowWindow(s.window, SW_SHOWNORMAL);
		SetForegroundWindow(s.window);
		return;
	}
	const HWND made = CreateDialogParamW(core_api::get_my_instance(), MAKEINTRESOURCEW(IDD_DECISIONS), core_api::get_main_window(), &dialog_proc, 0);
	if (made) ShowWindow(made, SW_SHOWNORMAL);
}

void close() {
	State& s = state();
	if (s.window) DestroyWindow(s.window);
}

}
