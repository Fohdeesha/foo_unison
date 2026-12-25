#include "host/row_list.h"

#include "host/backups.h"
#include "host/log.h"
#include "host/resource.h"
#include "host/restore.h"
#include "host/settings.h"

#include <memory>

namespace unison::restore {

namespace {

std::string saved_at(const std::string& folder) {
	std::string text = folder.substr(0, 16);
	if (text.size() == 16) text[13] = ':';
	return text;
}

std::string saved_why(const std::string& folder) {
	return folder.size() > 20 ? folder.substr(20) : std::string();
}

class Window : public CDialogImpl<Window> {
public:
	enum { IDD = IDD_RESTORE };

	BEGIN_MSG_MAP_EX(Window)
		MSG_WM_INITDIALOG(OnInitDialog)
		COMMAND_ID_HANDLER_EX(IDOK, OnRestore)
		COMMAND_ID_HANDLER_EX(IDCANCEL, OnClose)
		NOTIFY_HANDLER_EX(IDC_BACKUP_LIST, LVN_ITEMCHANGED, OnSelection)
	END_MSG_MAP()

private:
	BOOL OnInitDialog(CWindow, LPARAM) {
		m_dark.AddDialogWithControls(m_hWnd);
		m_list.attach(m_hWnd, IDC_BACKUP_LIST, {{L"Saved", 4}, {L"Why", 6}, {L"Playlists", 2}});
		std::vector<Row> rows;
		m_backups = backups::list();
		for (const backups::Saved& backup : m_backups) rows.push_back(Row{backup.folder, {saved_at(backup.folder), saved_why(backup.folder), std::to_string(backup.playlists)}});
		m_list.show(rows);
		if (m_backups.empty()) set_text(m_hWnd, IDC_RESTORE_RESULT, "There is no backup yet.");
		else if (settings::sync().role == settings::Role::main) set_text(m_hWnd, IDC_RESTORE_RESULT, "This PC is the leader, so its followers get these playlists too.");
		enable_restore();
		::SetFocus(m_list.window());
		return FALSE;
	}

	LRESULT OnSelection(NMHDR*) {
		enable_restore();
		return 0;
	}

	void OnClose(UINT, int, CWindow) { EndDialog(IDCANCEL); }

	void OnRestore(UINT, int, CWindow) {
		const std::vector<std::size_t> chosen = m_list.selected();
		if (chosen.size() != 1 || *m_busy) return;
		*m_busy = true;
		enable_restore();
		set_text(m_hWnd, IDC_RESTORE_RESULT, "Putting the playlists back ...");
		backups::restore(m_backups[chosen.front()].folder, [this, alive = std::weak_ptr<bool>(m_busy)](std::size_t playlists, const std::string& error) {
			if (alive.lock()) finished(playlists, error);
		});
	}

	void finished(std::size_t playlists, const std::string& error) {
		*m_busy = false;
		const std::string added = std::to_string(playlists) + (playlists == 1 ? " playlist was" : " playlists were") + " added at the end of the list.";
		set_text(m_hWnd, IDC_RESTORE_RESULT, error.empty() ? added : added + " Not everything came back: " + error);
		enable_restore();
		SendMessage(WM_NEXTDLGCTL, reinterpret_cast<WPARAM>(GetDlgItem(IDCANCEL).m_hWnd), TRUE);
	}

	void enable_restore() {
		::EnableWindow(GetDlgItem(IDOK), m_list.selected().size() == 1 && !*m_busy ? TRUE : FALSE);
	}

	fb2k::CCoreDarkModeHooks m_dark;
	RowList m_list;
	std::vector<backups::Saved> m_backups;
	const std::shared_ptr<bool> m_busy = std::make_shared<bool>(false);
};

}

void show(HWND parent) {
	Window window;
	window.DoModal(parent);
}

}
