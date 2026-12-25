#include "host/row_list.h"

#include <helpers/WindowPositionUtils.h>
#include <libPPUI/CDialogResizeHelper.h>

#include "host/decisions.h"
#include "host/follower_role.h"
#include "host/log.h"
#include "host/resource.h"
#include "host/sync_status.h"

#include <functional>
#include <memory>

namespace unison::decisions {

namespace {

constexpr GUID guid_position = {0x9d1e64b3, 0x50c7, 0x4f28, {0xb8, 0x3a, 0x6e, 0x27, 0xf1, 0x05, 0xcc, 0x7d}};

cfgDialogPosition g_position(guid_position);

constexpr CDialogResizeHelper::Param kSizing[] = {
	{IDC_CLASH_TEXT, 0, 0, 1, 0},
	{IDC_CLASH_LIST, 0, 0, 1, 0.6f},
	{IDC_CLASH_KEEP, 0, 0.6f, 0, 0.6f},
	{IDC_CLASH_REPLACE, 0, 0.6f, 0, 0.6f},
	{IDC_CLASH_SKIP, 0, 0.6f, 0, 0.6f},
	{IDC_CLASH_KEEP_ALL, 0, 0.6f, 0, 0.6f},
	{IDC_CLASH_REPLACE_ALL, 0, 0.6f, 0, 0.6f},
	{IDC_CLASH_SKIP_ALL, 0, 0.6f, 0, 0.6f},
	{IDC_DELETE_TEXT, 0, 0.6f, 1, 0.6f},
	{IDC_DELETE_LIST, 0, 0.6f, 1, 0.8f},
	{IDC_DELETE_YES, 0, 0.8f, 0, 0.8f},
	{IDC_DELETE_NO, 0, 0.8f, 0, 0.8f},
	{IDC_SKIPPED_TEXT, 0, 0.8f, 1, 0.8f},
	{IDC_SKIPPED_LIST, 0, 0.8f, 1, 1},
	{IDC_SKIPPED_AGAIN, 0, 1, 0, 1},
	{IDCANCEL, 1, 1, 1, 1},
};

std::string many(std::size_t count, const char* one, const char* more) {
	return count == 1 ? std::string(one) : std::to_string(count) + " " + more;
}

std::string difference(const Clash& clash) {
	if (!clash.compared) return "not compared yet";
	if (clash.only_here == 0 && clash.only_on_leader == 0) return "the same tracks in another order";
	std::string text;
	if (clash.only_here > 0) text = std::to_string(clash.only_here) + " only here";
	if (clash.only_on_leader > 0) text += (text.empty() ? "" : ", ") + std::to_string(clash.only_on_leader) + " only on the leader";
	return text;
}

std::string question_for(ClashChoice choice, std::size_t count) {
	const bool one = count == 1;
	switch (choice) {
	case ClashChoice::keep_mine: return "Keep " + many(count, "your playlist", "playlists of yours") + " as " + (one ? "a local copy" : "local copies") + "? " + (one ? "It is" : "They are") + " renamed to \"... (local)\", and the leader's " + (one ? "playlist is" : "playlists are") + " mirrored beside " + (one ? "it." : "them.");
	case ClashChoice::replace_mine: return "Replace " + many(count, "your playlist", "playlists of yours") + " with the leader's? " + (one ? "It is" : "They are") + " saved to a backup first.";
	case ClashChoice::do_not_mirror: return "Leave " + many(count, "this playlist", "playlists") + " of the leader's out on this PC? Yours " + (one ? "stays as it is, and the leader's is" : "stay as they are, and the leader's are") + " listed below, where Mirror again brings " + (one ? "it" : "them") + " back.";
	}
	return std::string();
}

class Window : public CDialogImpl<Window> {
public:
	enum { IDD = IDD_DECISIONS };

	BEGIN_MSG_MAP_EX(Window)
		CHAIN_MSG_MAP_MEMBER(m_resizer)
		CHAIN_MSG_MAP_MEMBER(m_position)
		MSG_WM_INITDIALOG(OnInitDialog)
		MSG_WM_SIZE(OnSize)
		MSG_WM_DESTROY(OnDestroy)
		COMMAND_ID_HANDLER_EX(IDCANCEL, OnClose)
		COMMAND_CODE_HANDLER_EX(BN_CLICKED, OnButton)
		NOTIFY_HANDLER_EX(IDC_CLASH_LIST, NM_DBLCLK, OnOpen)
		NOTIFY_CODE_HANDLER_EX(LVN_ITEMCHANGED, OnSelection)
		NOTIFY_CODE_HANDLER_EX(LVN_KEYDOWN, OnListKey)
	END_MSG_MAP()

	void refresh();
	void OnFinalMessage(HWND) override;

private:
	BOOL OnInitDialog(CWindow, LPARAM) {
		m_dark.AddDialogWithControls(m_hWnd);
		m_clash_list.attach(m_hWnd, IDC_CLASH_LIST, {{L"Playlist", 8}, {L"Tracks here", 3}, {L"On the leader", 3}, {L"What differs", 7}});
		m_delete_list.attach(m_hWnd, IDC_DELETE_LIST, {{L"Playlist"}});
		m_skipped_list.attach(m_hWnd, IDC_SKIPPED_LIST, {{L"Playlist"}});
		modeless_dialog_manager::g_add(m_hWnd);
		m_listener = std::make_unique<sync_status::Listener>([this] { guarded([this] { refresh(); }); });
		guarded([this] { refresh(); });
		::SetFocus(m_clash_list.window());
		return FALSE;
	}

	void OnSize(UINT, CSize) {
		SetMsgHandled(FALSE);
		for (RowList* list : {&m_clash_list, &m_delete_list, &m_skipped_list}) list->fit_columns();
	}

	void OnDestroy() {
		SetMsgHandled(FALSE);
		m_listener.reset();
		modeless_dialog_manager::g_remove(m_hWnd);
		guarded([] { follower_role::compare_waiting(false); });
	}

	void OnClose(UINT, int, CWindow) { DestroyWindow(); }

	LRESULT OnSelection(NMHDR*) {
		if (!m_refreshing) enable_buttons();
		return 0;
	}

	LRESULT OnListKey(NMHDR* header) {
		const auto* const key = reinterpret_cast<const NMLVKEYDOWN*>(header);
		if (key->wVKey != 'A' || GetKeyState(VK_CONTROL) >= 0) return 0;
		for (RowList* list : {&m_clash_list, &m_skipped_list}) {
			if (list->window() == header->hwndFrom) list->select_all();
		}
		return 0;
	}

	LRESULT OnOpen(NMHDR* header) {
		const int row = reinterpret_cast<const NMITEMACTIVATE*>(header)->iItem;
		guarded([this, row] {
			if (row < 0 || static_cast<std::size_t>(row) >= m_clashes.size()) return;
			const auto index = follower_role::row_of_waiting(m_clashes[static_cast<std::size_t>(row)].id);
			if (index) playlist_manager::get()->set_active_playlist(*index);
		});
		return 0;
	}

	void OnButton(UINT, int id, CWindow) {
		guarded([this, id] {
			switch (id) {
			case IDC_CLASH_KEEP: answer(ClashChoice::keep_mine, false); break;
			case IDC_CLASH_REPLACE: answer(ClashChoice::replace_mine, false); break;
			case IDC_CLASH_SKIP: answer(ClashChoice::do_not_mirror, false); break;
			case IDC_CLASH_KEEP_ALL: answer(ClashChoice::keep_mine, true); break;
			case IDC_CLASH_REPLACE_ALL: answer(ClashChoice::replace_mine, true); break;
			case IDC_CLASH_SKIP_ALL: answer(ClashChoice::do_not_mirror, true); break;
			case IDC_DELETE_YES: answer_deletions(true); break;
			case IDC_DELETE_NO: answer_deletions(false); break;
			case IDC_SKIPPED_AGAIN: mirror_again(); break;
			default: break;
			}
		});
	}

	template <typename Work>
	static void guarded(Work work) {
		try {
			work();
		} catch (const std::exception& error) {
			log::line(std::string("the Decisions window could not finish that: ") + error.what());
		} catch (...) {
			log::line("the Decisions window could not finish that");
		}
	}

	void answer(ClashChoice choice, bool all);
	void answer_deletions(bool delete_them);
	void mirror_again();
	void enable_buttons();
	void enable(int button, bool on);

	CDialogResizeHelper m_resizer{kSizing, CRect(320, 250, 0, 0)};
	cfgDialogPositionTracker m_position{g_position};
	fb2k::CCoreDarkModeHooks m_dark;
	std::unique_ptr<sync_status::Listener> m_listener;
	RowList m_clash_list;
	RowList m_delete_list;
	RowList m_skipped_list;
	std::vector<Clash> m_clashes;
	std::vector<PendingDeletion> m_deletions;
	std::vector<NotWanted> m_skipped;
	bool m_refreshing = false;
};

std::unique_ptr<Window> g_window;

void Window::OnFinalMessage(HWND) {
	g_window.reset();
}

void Window::refresh() {
	follower_role::compare_waiting(true);
	m_clashes = follower_role::clashes();
	m_deletions = follower_role::pending_deletions();
	m_skipped = follower_role::not_wanted();
	pfc::vartoggle_t<bool> busy(m_refreshing, true);

	std::vector<Row> rows;
	for (const Clash& clash : m_clashes) rows.push_back(Row{to_hex(clash.id.view()), {clash.name, std::to_string(clash.local_entries), std::to_string(clash.main_entries), difference(clash)}});
	m_clash_list.show(rows);
	set_text(m_hWnd, IDC_CLASH_TEXT, m_clashes.empty() ? "No playlists that are here and on the leader under one name with different tracks." : "These playlists are here and on the leader under one name, but differ. A double click opens yours.");

	rows.clear();
	for (const PendingDeletion& item : m_deletions) rows.push_back(Row{to_hex(item.id.view()), {item.name}});
	m_delete_list.show(rows);
	const bool one = m_deletions.size() == 1;
	set_text(m_hWnd, IDC_DELETE_TEXT, m_deletions.empty() ? std::string("No deletions to decide.") : "The leader deleted " + many(m_deletions.size(), "this playlist", "playlists") + ". Delete " + (one ? "it" : "them") + " here too? " + (one ? "It is" : "They are") + " saved to a backup first.");
	set_text(m_hWnd, IDC_DELETE_YES, one ? "D&elete it" : "D&elete them");
	set_text(m_hWnd, IDC_DELETE_NO, one ? "Keep &it" : "Keep &them");

	rows.clear();
	for (const NotWanted& item : m_skipped) rows.push_back(Row{to_hex(item.id.view()), {item.name.empty() ? std::string("(no name)") : item.name}});
	m_skipped_list.show(rows);
	enable_buttons();
}

void Window::enable(int button, bool on) {
	const HWND window = GetDlgItem(button);
	if (!on && ::GetFocus() == window) SendMessage(WM_NEXTDLGCTL, reinterpret_cast<WPARAM>(m_clash_list.window()), TRUE);
	::EnableWindow(window, on ? TRUE : FALSE);
}

void Window::enable_buttons() {
	const bool clash_chosen = !m_clash_list.selected().empty();
	for (const int button : {IDC_CLASH_KEEP, IDC_CLASH_REPLACE, IDC_CLASH_SKIP}) enable(button, clash_chosen);
	for (const int button : {IDC_CLASH_KEEP_ALL, IDC_CLASH_REPLACE_ALL, IDC_CLASH_SKIP_ALL}) enable(button, !m_clashes.empty());
	for (const int button : {IDC_DELETE_YES, IDC_DELETE_NO}) enable(button, !m_deletions.empty());
	enable(IDC_SKIPPED_AGAIN, !m_skipped_list.selected().empty());
}

void Window::answer(ClashChoice choice, bool all) {
	std::vector<Id> ids;
	if (all) {
		for (const Clash& clash : m_clashes) ids.push_back(clash.id);
	} else {
		for (const std::size_t row : m_clash_list.selected()) ids.push_back(m_clashes[row].id);
	}
	if (ids.empty()) return;
	const HWND window = m_hWnd;
	if ((all || ids.size() > 1) && !ask(window, question_for(choice, ids.size()))) return;
	if (!g_window || g_window->m_hWnd != window) return;
	follower_role::resolve_clashes(ids, choice);
	refresh();
}

void Window::answer_deletions(bool delete_them) {
	std::vector<Id> ids;
	for (const PendingDeletion& item : m_deletions) ids.push_back(item.id);
	follower_role::resolve_deletions(delete_them, ids);
	refresh();
}

void Window::mirror_again() {
	std::vector<Id> ids;
	for (const std::size_t row : m_skipped_list.selected()) ids.push_back(m_skipped[row].id);
	follower_role::mirror_again(ids);
	refresh();
}

}

void show() {
	if (!follower_role::running()) return;
	if (g_window) {
		g_window->refresh();
	} else {
		g_window = std::make_unique<Window>();
		if (!g_window->Create(core_api::get_main_window())) {
			g_window.reset();
			return;
		}
	}
	g_window->ShowWindow(SW_SHOW);
	SetForegroundWindow(g_window->m_hWnd);
}

void close() {
	if (g_window) g_window->DestroyWindow();
}

}
