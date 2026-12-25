#include <helpers/foobar2000+atl.h>
#include <helpers/BumpableElem.h>
#include <helpers/DarkMode.h>
#include <helpers/CListControlFb2kColors.h>
#include <libPPUI/CListControlOwnerData.h>
#include <libPPUI/pp-COM-macros.h>
#include <SDK/autoplaylist.h>
#include <SDK/contextmenu_manager.h>
#include <SDK/message_loop.h>
#include <SDK/metadb_callbacks.h>
#include <SDK/ole_interaction.h>

#include "host/follower_role.h"
#include "host/log.h"
#include "host/playlists.h"
#include "host/sync_status.h"

#include <algorithm>
#include <cstring>
#include <exception>
#include <functional>
#include <memory>
#include <set>
#include <string>
#include <vector>

namespace {

constexpr GUID guid_element = {0xc604665b, 0x6ba2, 0x4176, {0x83, 0x61, 0x48, 0x33, 0xb1, 0x55, 0x4e, 0x34}};
constexpr GUID guid_drop_target = {0x2f0c8a17, 0x9d4e, 0x4b63, {0xa8, 0x15, 0x7c, 0x39, 0xe2, 0x6b, 0x04, 0xd1}};

constexpr std::size_t kColumns = 5;
constexpr std::size_t kName = 0;
constexpr std::size_t kItems = 1;
constexpr std::size_t kDuration = 2;
constexpr std::size_t kSize = 3;
constexpr std::size_t kSync = 4;
const char* const kColumnNames[kColumns] = {"Playlist name", "Items", "Duration", "Total size", "Sync"};
constexpr DWORD kColumnFormats[kColumns] = {HDF_LEFT, HDF_RIGHT, HDF_RIGHT, HDF_RIGHT, HDF_LEFT};
constexpr std::uint8_t kConfigVersion = 1;
constexpr UINT_PTR kTotalsTimer = 1;
constexpr UINT kTotalsAfterMs = 400;
constexpr UINT_PTR kReasonTimer = 2;
constexpr UINT kReasonShownMs = 8000;
constexpr UINT kOff = MF_GRAYED | MF_DISABLED;
constexpr UINT kMsgRename = WM_USER + 50;

void add_name_text(IDataObject* data, const char* name) {
	pfc::stringcvt::string_wide_from_utf8 wide(name);
	const std::size_t bytes = (std::wcslen(wide.get_ptr()) + 1) * sizeof(wchar_t);
	HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, bytes);
	if (memory == NULL) return;
	void* target = GlobalLock(memory);
	if (target == nullptr) {
		GlobalFree(memory);
		return;
	}
	std::memcpy(target, wide.get_ptr(), bytes);
	GlobalUnlock(memory);
	FORMATETC format = {CF_UNICODETEXT, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
	STGMEDIUM medium = {};
	medium.tymed = TYMED_HGLOBAL;
	medium.hGlobal = memory;
	if (FAILED(data->SetData(&format, &medium, TRUE))) GlobalFree(memory);
}

bool holds_files(pfc::com_ptr_t<IDataObject> data) {
	DWORD effect = DROPEFFECT_NONE;
	bool native = false;
	return SUCCEEDED(ole_interaction::get()->check_dataobject(data, effect, native)) && effect != DROPEFFECT_NONE;
}

using PlaylistMark = service_ptr_t<service_base>;

PlaylistMark mark_playlist(std::size_t playlist) {
	auto manager = playlist_manager_v2::get();
	PlaylistMark mark;
	if (playlist >= manager->get_playlist_count()) return mark;
	if (!manager->playlist_get_runtime_property(playlist, guid_drop_target, mark)) {
		mark = fb2k::makeString("");
		manager->playlist_set_runtime_property(playlist, guid_drop_target, mark);
	}
	return mark;
}

std::size_t find_marked(const PlaylistMark& mark) {
	if (mark.is_empty()) return SIZE_MAX;
	auto manager = playlist_manager_v2::get();
	const std::size_t count = manager->get_playlist_count();
	for (std::size_t i = 0; i < count; ++i) {
		PlaylistMark found;
		if (manager->playlist_get_runtime_property(i, guid_drop_target, found) && found == mark) return i;
	}
	return SIZE_MAX;
}

class KeyFilter : public message_filter_impl_base {
public:
	explicit KeyFilter(std::function<bool(const MSG&)> handler) : m_handler(std::move(handler)) {}
	bool pretranslate_message(MSG* message) override {
		if (message == nullptr) return false;
		try {
			return m_handler(*message);
		} catch (...) {
			return true;
		}
	}

private:
	std::function<bool(const MSG&)> m_handler;
};

struct Layout {
	bool shown[kColumns] = {true, true, false, false, true};
	float width[kColumns] = {200.0f, 50.0f, 75.0f, 75.0f, 75.0f};
};

Layout read_layout(ui_element_config::ptr config) {
	Layout layout;
	const auto* data = static_cast<const std::uint8_t*>(config->get_data());
	const std::size_t size = config->get_data_size();
	if (size != 2 + kColumns * sizeof(float) || data[0] != kConfigVersion) return layout;
	for (std::size_t i = 0; i < kColumns; ++i) layout.shown[i] = (data[1] >> i) & 1;
	layout.shown[kName] = true;
	for (std::size_t i = 0; i < kColumns; ++i) {
		float value = 0;
		std::memcpy(&value, data + 2 + i * sizeof(float), sizeof(float));
		if (value >= 8.0f && value <= 4000.0f) layout.width[i] = value;
	}
	return layout;
}

ui_element_config::ptr write_layout(const Layout& layout) {
	std::vector<std::uint8_t> data(2 + kColumns * sizeof(float));
	data[0] = kConfigVersion;
	for (std::size_t i = 0; i < kColumns; ++i) if (layout.shown[i]) data[1] |= static_cast<std::uint8_t>(1 << i);
	for (std::size_t i = 0; i < kColumns; ++i) std::memcpy(data.data() + 2 + i * sizeof(float), &layout.width[i], sizeof(float));
	return ui_element_config::g_create(guid_element, data.data(), data.size());
}

struct Totals {
	bool valid = false;
	double length = 0;
	bool length_unknown = false;
	std::uint64_t size = 0;
	bool size_unknown = false;
};

Totals measure(std::size_t playlist) {
	Totals totals;
	metadb_handle_list items;
	playlist_manager::get()->playlist_get_all_items(playlist, items);
	std::set<std::string> files;
	for (std::size_t i = 0; i < items.get_count(); ++i) {
		const metadb_handle_ptr& item = items[i];
		metadb_info_container::ptr info;
		if (item->get_info_ref(info) && info->info().get_length() > 0) totals.length += info->info().get_length();
		else totals.length_unknown = true;
		if (!files.insert(item->get_path()).second) continue;
		const t_filesize size = item->get_filestats().m_size;
		if (size == filesize_invalid) totals.size_unknown = true;
		else totals.size += size;
	}
	totals.valid = true;
	return totals;
}

enum class DropMark { none, between, onto };

class ManagerList : public CListControlFb2kColorsUIElem<CListControlOwnerData> {
public:
	using Reason = std::function<std::string(std::size_t, std::size_t)>;
	using Accept = std::function<DWORD(IDataObject*, DropMark&)>;
	using Drop = std::function<void(IDataObject*, CPoint)>;

	ManagerList(ui_element_instance_callback::ptr callback, IListControlOwnerDataSource* source, Reason reason)
		: CListControlFb2kColorsUIElem<CListControlOwnerData>(callback, source), m_reason(std::move(reason)) {}

	void take_drops(Accept accept, Drop drop) {
		m_accept = std::move(accept);
		m_drop = std::move(drop);
		RevokeDragDrop(m_hWnd);
		m_target = new Target(this);
		if (FAILED(RegisterDragDrop(m_hWnd, m_target.get_ptr()))) m_target.release();
	}

	void forget_drops() {
		if (m_target.is_valid()) m_target->detach();
		m_target.release();
		if (m_hWnd) RevokeDragDrop(m_hWnd);
	}

protected:
	bool GetTooltipData(CPoint point, pfc::string_base& text, CRect& rect, CFontHandle& font) const override {
		std::size_t item = SIZE_MAX;
		std::size_t sub = SIZE_MAX;
		if (GetItemAtPointAbsEx(point, item, sub)) {
			const std::string reason = m_reason(item, sub);
			if (!reason.empty()) {
				text = reason.c_str();
				rect = GetSubItemRectAbs(item, sub);
				font = GetFont();
				return true;
			}
		}
		return CListControlFb2kColorsUIElem<CListControlOwnerData>::GetTooltipData(point, text, rect, font);
	}

	bool AccGetItemDescription(std::size_t item, pfc::string_base& out) const override {
		pfc::string8 text;
		CListControlFb2kColorsUIElem<CListControlOwnerData>::AccGetItemDescription(item, text);
		for (std::size_t sub = 0; sub < GetColumnCount(); ++sub) {
			const std::string reason = m_reason(item, sub);
			if (reason.empty()) continue;
			if (!text.is_empty()) text << "; ";
			text << reason.c_str();
		}
		if (text.is_empty()) return false;
		out = text;
		return true;
	}

private:
	class Target : public ImplementCOMRefCounter<IDropTarget> {
	public:
		explicit Target(ManagerList* owner) : m_owner(owner) {}
		void detach() { m_owner = nullptr; }

		COM_QI_BEGIN()
			COM_QI_ENTRY(IUnknown)
			COM_QI_ENTRY(IDropTarget)
		COM_QI_END()

		HRESULT STDMETHODCALLTYPE DragEnter(IDataObject* data, DWORD, POINTL point, DWORD* effect) override {
			if (data == nullptr || effect == nullptr) return E_INVALIDARG;
			m_effect = DROPEFFECT_NONE;
			m_mark = DropMark::none;
			if (m_owner) m_effect = m_owner->accept_drop(data, *effect, m_mark);
			if (m_owner) m_owner->track_drop(point, m_effect == DROPEFFECT_NONE ? DropMark::none : m_mark);
			*effect = m_effect;
			return S_OK;
		}
		HRESULT STDMETHODCALLTYPE DragOver(DWORD, POINTL point, DWORD* effect) override {
			if (effect == nullptr) return E_INVALIDARG;
			if (m_owner) m_owner->track_drop(point, m_effect == DROPEFFECT_NONE ? DropMark::none : m_mark);
			*effect = m_effect;
			return S_OK;
		}
		HRESULT STDMETHODCALLTYPE DragLeave() override {
			if (m_owner) m_owner->end_drop();
			return S_OK;
		}
		HRESULT STDMETHODCALLTYPE Drop(IDataObject* data, DWORD, POINTL point, DWORD* effect) override {
			if (effect == nullptr) return E_INVALIDARG;
			if (m_owner) m_owner->end_drop();
			if (m_owner && data != nullptr && m_effect != DROPEFFECT_NONE) m_owner->finish_drop(data, CPoint(point.x, point.y));
			*effect = m_effect;
			return S_OK;
		}

	private:
		ManagerList* m_owner;
		DWORD m_effect = DROPEFFECT_NONE;
		DropMark m_mark = DropMark::none;
	};

	DWORD accept_drop(IDataObject* data, DWORD allowed, DropMark& mark) {
		if (IsOwnDDActive()) {
			mark = DropMark::between;
			return allowed & DROPEFFECT_MOVE;
		}
		DWORD wanted = DROPEFFECT_NONE;
		try {
			if (m_accept) wanted = m_accept(data, mark);
		} catch (...) {
			wanted = DROPEFFECT_NONE;
		}
		if (wanted == DROPEFFECT_NONE) return DROPEFFECT_NONE;
		for (const DWORD choice : {wanted, static_cast<DWORD>(DROPEFFECT_COPY), static_cast<DWORD>(DROPEFFECT_LINK)}) {
			if (allowed & choice) return choice;
		}
		return DROPEFFECT_NONE;
	}

	void track_drop(POINTL screen, DropMark mark) {
		CPoint point(screen.x, screen.y);
		ScreenToClient(&point);
		ToggleDDScroll(mark != DropMark::none);
		if (mark == DropMark::between) {
			SetDropMark(InsertIndexFromPoint(point), false);
			return;
		}
		std::size_t item = SIZE_MAX;
		if (mark == DropMark::onto && ItemFromPoint(point, item) && item < GetItemCount()) SetDropMark(item, true);
		else if (mark == DropMark::onto) SetDropMark(GetItemCount(), false);
		else ClearDropMark();
	}

	void end_drop() {
		ClearDropMark();
		ToggleDDScroll(false);
	}

	void finish_drop(IDataObject* data, CPoint screen) {
		if (IsOwnDDActive() || !m_drop) return;
		try {
			m_drop(data, screen);
		} catch (const std::exception& error) {
			unison::log::line(std::string("the Unison Playlist Manager could not take that drop: ") + error.what());
		} catch (...) {
			unison::log::line("the Unison Playlist Manager could not take that drop");
		}
	}

	const Reason m_reason;
	Accept m_accept;
	Drop m_drop;
	pfc::com_ptr_t<Target> m_target;
};

class ManagerPanel : public ui_element_instance,
					 public CWindowImpl<ManagerPanel>,
					 private IListControlOwnerDataSource,
					 private playlist_callback_impl_base,
					 private metadb_io_callback_dynamic_impl_base {
public:
	DECLARE_WND_CLASS_EX(TEXT("{C604665B-6BA2-4176-8361-4833B1554E34}"), CS_DBLCLKS, (-1));

	ManagerPanel(ui_element_config::ptr config, ui_element_instance_callback_ptr callback)
		: playlist_callback_impl_base(kPlaylistFlags),
		  m_callback(callback),
		  m_layout(read_layout(config)),
		  m_list(callback, this, [this](std::size_t item, std::size_t sub) { return column_kind(sub) == kSync ? unison::sync_status::describe(item).sentence : std::string(); }),
		  m_statusListener([this] { status_changed(); }) {}

	BEGIN_MSG_MAP_EX(ManagerPanel)
		MSG_WM_CREATE(OnCreate)
		MSG_WM_SIZE(OnSize)
		MSG_WM_SETFOCUS(OnSetFocus)
		MSG_WM_CONTEXTMENU(OnContextMenu)
		MSG_WM_TIMER(OnTimer)
		MSG_WM_DESTROY(OnDestroy)
		MESSAGE_HANDLER_EX(kMsgRename, OnRenameLater)
	END_MSG_MAP()

	void initialize_window(HWND parent) { WIN32_OP(Create(parent, nullptr, nullptr, WS_CHILD | WS_CLIPCHILDREN) != NULL); }
	HWND get_wnd() override { return *this; }
	void set_configuration(ui_element_config::ptr config) override {
		m_layout = read_layout(config);
		if (m_list.m_hWnd) rebuild_columns(false);
	}
	ui_element_config::ptr get_configuration() override {
		capture_widths();
		return write_layout(m_layout);
	}
	static GUID g_get_guid() { return guid_element; }
	static GUID g_get_subclass() { return ui_element_subclass_utility; }
	static void g_get_name(pfc::string_base& out) { out = "Unison Playlist Manager"; }
	static ui_element_config::ptr g_get_default_configuration() { return write_layout(Layout()); }
	static const char* g_get_description() { return "Lists the playlists like the Playlist Manager, with a column for what Unison does with each one."; }

	void notify(const GUID& what, t_size, const void*, t_size) override {
		if (what == ui_element_notify_colors_changed) m_list.ui_colors_changed();
		if (what == ui_element_notify_font_changed) m_list.SetFont(m_callback->query_font_ex(ui_font_lists));
	}

private:
	static constexpr t_uint32 kPlaylistFlags = flag_on_items_added | flag_on_items_removed | flag_on_items_replaced | flag_on_playlist_activate |
		flag_on_playlist_created | flag_on_playlists_reorder | flag_on_playlists_removed | flag_on_playlist_renamed | flag_on_playlist_locked;

	enum : UINT {
		IdActivate = 1,
		IdRename,
		IdRemove,
		IdCreate,
		IdAutoplaylist,
		IdCut,
		IdCopy,
		IdPaste,
		IdRevert,
		IdDetach,
		IdColumnBase = 100,
		IdRestoreBase = 200,
		IdRestoreLast = 999,
		IdContentsBase = 1000,
		IdContentsLast = 0x7FFF,
	};

	int OnCreate(LPCREATESTRUCT) {
		WIN32_OP_D(m_list.Create(*this, NULL, NULL, 0, 0) != NULL);
		m_list.take_drops([this](IDataObject* data, DropMark& mark) { return accept_drop(data, mark); }, [this](IDataObject* data, CPoint point) { drop(data, point); });
		m_list.InitializeHeaderCtrl(HDS_FULLDRAG);
		m_list.SetFont(m_callback->query_font_ex(ui_font_lists));
		rebuild_columns();
		reload();
		m_keys = std::make_unique<KeyFilter>([this](const MSG& message) { return filter_key(message); });
		return 0;
	}

	void OnDestroy() {
		if (m_clipboard.is_valid() && OleIsCurrentClipboard(m_clipboard.get_ptr()) == S_OK) OleFlushClipboard();
		m_clipboard.release();
		m_keys.reset();
		m_list.forget_drops();
		m_statusText.release();
		SetMsgHandled(FALSE);
	}

	void OnSize(UINT, CSize size) {
		if (m_list.m_hWnd) m_list.SetWindowPos(NULL, 0, 0, size.cx, size.cy, SWP_NOZORDER | SWP_NOACTIVATE);
	}

	void OnSetFocus(CWindow) {
		if (m_list.m_hWnd) m_list.SetFocus();
	}

	LRESULT OnRenameLater(UINT, WPARAM, LPARAM) {
		const std::size_t index = m_renameIndex;
		m_renameIndex = SIZE_MAX;
		if (index >= playlist_manager::get()->get_playlist_count()) return 0;
		m_list.SelectSingle(index);
		m_list.EnsureItemVisible(index);
		m_list.TableEdit_Start(index, 0);
		return 0;
	}

	void OnTimer(UINT_PTR id) {
		KillTimer(id);
		if (id == kReasonTimer) m_statusText.release();
		if (id != kTotalsTimer) return;
		m_totalsStale = false;
		for (auto& totals : m_totals) totals.valid = false;
		m_list.ReloadItems(pfc::bit_array_true());
	}

	void status_changed() {
		if (!m_list.m_hWnd) return;
		m_statusText.release();
		m_list.ReloadItems(pfc::bit_array_true());
	}

	void show_reason() {
		m_statusText.release();
		if (!m_layout.shown[kSync] || ::GetFocus() != m_list.m_hWnd) return;
		const std::size_t row = selected_single();
		if (row == SIZE_MAX) return;
		const auto status = unison::sync_status::describe(row);
		if (status.ordinary || !ui_control::get()->override_status_text_create(m_statusText)) return;
		m_statusText->override_text(status.sentence.c_str());
		SetTimer(kReasonTimer, kReasonShownMs);
	}

	void rebuild_columns(bool keep_live_widths = true) {
		if (keep_live_widths) capture_widths();
		for (auto& totals : m_totals) totals.valid = false;
		m_list.ResetColumns(false);
		m_shown.clear();
		for (std::size_t i = 0; i < kColumns; ++i) {
			if (!m_layout.shown[i]) continue;
			m_shown.push_back(i);
			m_list.AddColumnF(kColumnNames[i], m_layout.width[i], kColumnFormats[i], false);
		}
		m_list.ReloadData();
	}

	void capture_widths() {
		if (!m_list.m_hWnd) return;
		for (std::size_t i = 0; i < m_shown.size() && i < m_list.GetColumnCount(); ++i) {
			const float width = m_list.GetColumnWidthF(i);
			if (width >= 8.0f) m_layout.width[m_shown[i]] = width;
		}
	}

	void reload() {
		m_totals.assign(playlist_manager::get()->get_playlist_count(), Totals());
		m_list.ReloadData();
	}

	std::size_t column_kind(std::size_t sub) const { return sub < m_shown.size() ? m_shown[sub] : SIZE_MAX; }

	const Totals& totals(std::size_t item) {
		if (m_totals.size() != playlist_manager::get()->get_playlist_count()) m_totals.assign(playlist_manager::get()->get_playlist_count(), Totals());
		if (!m_totals[item].valid) m_totals[item] = measure(item);
		return m_totals[item];
	}

	size_t listGetItemCount(ctx_t) override { return playlist_manager::get()->get_playlist_count(); }

	pfc::string8 listGetSubItemText(ctx_t, size_t item, size_t sub) override {
		auto manager = playlist_manager::get();
		if (item >= manager->get_playlist_count()) return "";
		pfc::string8 out;
		switch (column_kind(sub)) {
		case kName:
			manager->playlist_get_name(item, out);
			return out;
		case kItems:
			out << pfc::format_uint(manager->playlist_get_item_count(item));
			return out;
		case kDuration: {
			const Totals& t = totals(item);
			out = t.length_unknown && manager->playlist_get_item_count(item) > 0 ? "> " : "";
			out << pfc::format_time(static_cast<std::uint64_t>(t.length));
			return out;
		}
		case kSize: {
			const Totals& t = totals(item);
			out = t.size_unknown ? "> " : "";
			out << pfc::format_file_size_short(t.size);
			return out;
		}
		case kSync: {
			return unison::sync_status::describe(item).word.c_str();
		}
		default:
			return "";
		}
	}

	bool listCanReorderItems(ctx_t) override { return true; }

	bool listReorderItems(ctx_t, const size_t* order, size_t count) override {
		pfc::vartoggle_t<bool> busy(m_ownChange, true);
		if (!playlist_manager::get()->reorder(order, count)) return false;
		reload_totals_order(order, count);
		return true;
	}

	bool listRemoveItems(ctx_t, pfc::bit_array const& mask) override {
		pfc::vartoggle_t<bool> busy(m_ownChange, true);
		const std::size_t before = playlist_manager::get()->get_playlist_count();
		if (!playlist_manager::get()->remove_playlists(mask)) return false;
		std::vector<Totals> kept;
		for (std::size_t i = 0; i < m_totals.size() && i < before; ++i) if (!mask[i]) kept.push_back(m_totals[i]);
		m_totals = std::move(kept);
		return true;
	}

	void listItemAction(ctx_t, size_t item) override {
		if (item < playlist_manager::get()->get_playlist_count()) playlist_manager::get()->set_active_playlist(item);
	}

	bool listIsColumnEditable(ctx_t, size_t sub) override { return column_kind(sub) == kName; }

	pfc::string8 listGetEditField(ctx_t, size_t item, size_t, size_t& lineCount) override {
		lineCount = 1;
		pfc::string8 name;
		if (item < playlist_manager::get()->get_playlist_count()) playlist_manager::get()->playlist_get_name(item, name);
		return name;
	}

	void listSetEditField(ctx_t, size_t item, size_t sub, const char* value) override {
		if (column_kind(sub) != kName || item >= playlist_manager::get()->get_playlist_count()) return;
		playlist_manager::get()->playlist_rename(item, value, SIZE_MAX);
	}

	bool listEditCanAdvanceHere(ctx_t, size_t, size_t, uint32_t) override { return false; }

	void listFocusChanged(ctx_t) override { show_reason(); }
	void listSelChanged(ctx_t) override { show_reason(); }

	bool listKeyDown(ctx_t, UINT key, UINT, UINT) override { return own_key(key); }

	bool filter_key(const MSG& message) {
		if (message.message != WM_KEYDOWN || message.hwnd != m_list.m_hWnd) return false;
		return own_key(static_cast<UINT>(message.wParam));
	}

	bool own_key(UINT key) {
		const bool ctrl = (GetKeyState(VK_CONTROL) & 0x8000) != 0;
		const bool alt = (GetKeyState(VK_MENU) & 0x8000) != 0;
		const bool shift = (GetKeyState(VK_SHIFT) & 0x8000) != 0;
		if (alt) return false;
		if (!ctrl && !shift && key == VK_F2) {
			rename_focused();
			return true;
		}
		if (!ctrl && !shift && key == VK_DELETE) {
			remove_selected();
			return true;
		}
		if (ctrl && !shift && key == 'N') {
			create_new();
			return true;
		}
		if (ctrl && !shift && key == 'C') {
			copy_selected();
			return true;
		}
		if (ctrl && !shift && key == 'X') {
			if (copy_selected()) remove_selected();
			return true;
		}
		if (ctrl && !shift && key == 'V') {
			paste(paste_target());
			return true;
		}
		return false;
	}

	uint32_t listQueryDragDropTypes(ctx_t) const override { return CListControlWithSelectionBase::dragDrop_external; }

	DWORD accept_drop(IDataObject* object, DropMark& mark) {
		pfc::com_ptr_t<IDataObject> data(object);
		if (SUCCEEDED(ole_interaction::get()->check_dataobject_playlists(data))) {
			mark = DropMark::between;
			return DROPEFFECT_COPY;
		}
		if (holds_files(data)) {
			mark = DropMark::onto;
			return DROPEFFECT_LINK;
		}
		return DROPEFFECT_NONE;
	}

	pfc::com_ptr_t<IDataObject> listMakeDataObject(ctx_t) override {
		playlist_dataobject_desc_impl desc;
		desc.set_from_playlist_manager(m_list.GetSelectionMask());
		return ole_interaction_v2::get()->create_dataobject(desc);
	}

	void drop(IDataObject* object, CPoint point) {
		pfc::com_ptr_t<IDataObject> data(object);
		CPoint client = point;
		m_list.ScreenToClient(&client);
		if (SUCCEEDED(ole_interaction::get()->check_dataobject_playlists(data))) {
			bool inside = false;
			insert_playlists(data, m_list.InsertIndexFromPointEx(client, inside));
			return;
		}
		std::size_t target = SIZE_MAX;
		if (!m_list.ItemFromPoint(client, target) || target >= playlist_manager::get()->get_playlist_count()) target = SIZE_MAX;
		add_files(data, target);
	}

	DWORD listDragDropSourceEffects(ctx_t) override { return DROPEFFECT_COPY | DROPEFFECT_MOVE; }

	void listBeforeDrawItemText(ctx_t, size_t item, CDCHandle dc) override {
		if (item == playlist_manager::get()->get_active_playlist() && !m_list.IsItemSelected(item)) dc.SetTextColor(m_callback->getSysColor(COLOR_HOTLIGHT));
	}

	std::size_t selected_single() {
		const std::size_t count = playlist_manager::get()->get_playlist_count();
		const auto mask = m_list.GetSelectionMask();
		return mask.calc_count(true, 0, count) == 1 ? mask.find_first(true, 0, count) : SIZE_MAX;
	}

	std::size_t paste_target() const {
		const std::size_t focus = m_list.GetFocusItem();
		const std::size_t count = playlist_manager::get()->get_playlist_count();
		return focus < count ? focus : count;
	}

	void rename_focused() {
		const std::size_t focus = m_list.GetFocusItem();
		if (focus >= playlist_manager::get()->get_playlist_count()) return;
		m_list.SelectSingle(focus);
		m_list.TableEdit_Start(focus, 0);
	}

	void remove_selected() {
		const auto mask = m_list.GetSelectionMask();
		if (mask.find_first(true, 0, playlist_manager::get()->get_playlist_count()) >= playlist_manager::get()->get_playlist_count()) return;
		playlist_manager::get()->remove_playlists(mask);
	}

	std::vector<std::size_t> selected_rows() {
		const std::size_t count = playlist_manager::get()->get_playlist_count();
		const auto mask = m_list.GetSelectionMask();
		std::vector<std::size_t> rows;
		for (std::size_t i = mask.find_first(true, 0, count); i < count; i = mask.find_next(true, i, count)) rows.push_back(i);
		return rows;
	}

	void create_new() {
		auto manager = playlist_manager::get();
		const std::size_t index = manager->create_playlist_autoname(SIZE_MAX);
		if (index == SIZE_MAX) return;
		manager->set_active_playlist(index);
		m_list.SelectSingle(index);
		m_list.EnsureItemVisible(index);
		m_renameIndex = index;
		PostMessage(kMsgRename, 0, 0);
	}

	bool copy_selected() {
		const auto mask = m_list.GetSelectionMask();
		if (mask.find_first(true, 0, playlist_manager::get()->get_playlist_count()) >= playlist_manager::get()->get_playlist_count()) return false;
		playlist_dataobject_desc_impl desc;
		desc.set_from_playlist_manager(mask);
		auto data = ole_interaction_v2::get()->create_dataobject(desc);
		if (desc.get_entry_count() == 1) {
			pfc::string8 name;
			desc.get_entry_name(0, name);
			add_name_text(data.get_ptr(), name);
		}
		if (FAILED(OleSetClipboard(data.get_ptr()))) return false;
		m_clipboard = data;
		return true;
	}

	bool clipboard_pasteable() {
		pfc::com_ptr_t<IDataObject> data;
		if (FAILED(OleGetClipboard(data.receive_ptr()))) return false;
		return SUCCEEDED(ole_interaction::get()->check_dataobject_playlists(data)) || holds_files(data);
	}

	void paste(std::size_t at) {
		pfc::com_ptr_t<IDataObject> data;
		if (FAILED(OleGetClipboard(data.receive_ptr()))) return;
		if (SUCCEEDED(ole_interaction::get()->check_dataobject_playlists(data))) {
			insert_playlists(data, at);
			return;
		}
		add_files(data, SIZE_MAX);
	}

	void add_files(pfc::com_ptr_t<IDataObject> data, std::size_t target) {
		if (!holds_files(data)) return;
		auto done = process_locations_notify::create([mark = mark_playlist(target)](metadb_handle_list_cref items) {
			if (items.get_count() == 0) return;
			auto manager = playlist_manager::get();
			std::size_t index = find_marked(mark);
			if (index == SIZE_MAX) index = manager->create_playlist_autoname(SIZE_MAX);
			if (index != SIZE_MAX) manager->playlist_add_items(index, items, pfc::bit_array_false());
		});
		playlist_incoming_item_filter_v2::get()->process_dropped_files_async(data.get_ptr(), playlist_incoming_item_filter_v2::op_flag_delay_ui, *this, done);
	}

	void insert_playlists(pfc::com_ptr_t<IDataObject> data, std::size_t at) {
		playlist_dataobject_desc_impl desc;
		if (FAILED(ole_interaction_v2::get()->parse_dataobject_playlists(data, desc))) return;
		auto manager = playlist_manager_v4::get();
		std::size_t index = (std::min)(at, manager->get_playlist_count());
		std::size_t first = SIZE_MAX;
		for (std::size_t i = 0; i < desc.get_entry_count(); ++i) {
			pfc::string8 name;
			metadb_handle_list content;
			mem_block_container_impl side;
			desc.get_entry_name(i, name);
			desc.get_entry_content(i, content);
			desc.get_side_data(i, side);
			stream_reader_memblock_ref reader(side.get_ptr(), side.get_size());
			const std::size_t made = manager->create_playlist_ex(name, SIZE_MAX, index, content, &reader, fb2k::noAbort);
			if (made == SIZE_MAX) continue;
			unison::playlists::forget_copied_ids(made);
			if (first == SIZE_MAX) first = made;
			index = made + 1;
		}
		if (first != SIZE_MAX) m_list.SelectSingle(first);
	}

	void reload_totals_order(const size_t* order, size_t count) {
		if (m_totals.size() != count) {
			m_totals.assign(count, Totals());
			return;
		}
		std::vector<Totals> moved(count);
		for (std::size_t i = 0; i < count; ++i) moved[i] = m_totals[order[i]];
		m_totals = std::move(moved);
	}

	void OnContextMenu(CWindow window, CPoint point) {
		if (window != m_list && window != m_list.GetHeaderCtrl()) {
			SetMsgHandled(FALSE);
			return;
		}
		guarded([&] {
			if (point != CPoint(-1, -1)) {
				CRect header;
				if (m_list.GetHeaderCtrl().IsWindow() && m_list.GetHeaderCtrl().GetWindowRect(&header) && header.PtInRect(point)) {
					header_menu(point);
					return;
				}
			}
			point = m_list.GetContextMenuPoint(point);
			if (point == CPoint(-1, -1)) {
				CRect list;
				m_list.GetWindowRect(&list);
				point = list.TopLeft();
			}
			item_menu(point);
		});
	}

	template <typename Work>
	static void guarded(Work&& work) {
		try {
			work();
		} catch (const std::exception& error) {
			unison::log::line(std::string("the Unison Playlist Manager could not finish that: ") + error.what());
		} catch (...) {
			unison::log::line("the Unison Playlist Manager could not finish that");
		}
	}

	void header_menu(CPoint point) {
		CMenu menu;
		CMenu columns;
		WIN32_OP_D(menu.CreatePopupMenu());
		WIN32_OP_D(columns.CreatePopupMenu());
		for (std::size_t i = 1; i < kColumns; ++i) {
			columns.AppendMenu(MF_STRING | (m_layout.shown[i] ? MF_CHECKED : 0), IdColumnBase + static_cast<UINT>(i), pfc::stringcvt::string_os_from_utf8(kColumnNames[i]).get_ptr());
		}
		menu.AppendMenu(MF_POPUP, reinterpret_cast<UINT_PTR>(columns.Detach()), L"Columns");
		const int command = menu.TrackPopupMenu(TPM_RIGHTBUTTON | TPM_NONOTIFY | TPM_RETURNCMD, point.x, point.y, *this);
		if (command <= IdColumnBase || command >= IdColumnBase + static_cast<int>(kColumns)) return;
		const std::size_t which = static_cast<std::size_t>(command - IdColumnBase);
		m_layout.shown[which] = !m_layout.shown[which];
		rebuild_columns();
	}

	void item_menu(CPoint point) {
		auto manager = playlist_manager_v3::get();
		const std::size_t count = manager->get_playlist_count();
		const auto mask = m_list.GetSelectionMask();
		const std::size_t selected = mask.calc_count(true, 0, count);
		const std::size_t single = selected == 1 ? mask.find_first(true, 0, count) : SIZE_MAX;
		const bool any = selected > 0;
		const bool pasteable = clipboard_pasteable();
		const bool autoplaylist = single != SIZE_MAX && autoplaylist_manager::get()->is_client_present(single);
		const bool follower = unison::follower_role::running();
		const std::vector<std::size_t> rows = follower ? selected_rows() : std::vector<std::size_t>();
		const bool revertible = std::any_of(rows.begin(), rows.end(), &unison::follower_role::can_revert);
		const bool mirrored = std::any_of(rows.begin(), rows.end(), &unison::follower_role::is_mirror);

		CMenu menu;
		WIN32_OP_D(menu.CreatePopupMenu());
		menu.AppendMenu(MF_STRING | (single != SIZE_MAX ? 0 : kOff), IdActivate, L"Activate\tEnter");
		menu.SetMenuDefaultItem(IdActivate);
		menu.AppendMenu(MF_STRING | (single != SIZE_MAX ? 0 : kOff), IdRename, L"Rename\tF2");
		menu.AppendMenu(MF_STRING | (any ? 0 : kOff), IdRemove, L"Remove\tDel");
		menu.AppendMenu(MF_STRING, IdCreate, L"Create new\tCtrl+N");
		if (follower) {
			menu.AppendMenu(MF_SEPARATOR);
			menu.AppendMenu(MF_STRING | (revertible ? 0 : kOff), IdRevert, L"Revert to leader");
			menu.AppendMenu(MF_STRING | (mirrored ? 0 : kOff), IdDetach, L"Detach from leader");
		}
		if (autoplaylist) {
			menu.AppendMenu(MF_SEPARATOR);
			menu.AppendMenu(MF_STRING, IdAutoplaylist, L"Autoplaylist ...");
		}
		menu.AppendMenu(MF_SEPARATOR);
		menu.AppendMenu(MF_STRING | (any ? 0 : kOff), IdCut, L"Cut\tCtrl+X");
		menu.AppendMenu(MF_STRING | (any ? 0 : kOff), IdCopy, L"Copy\tCtrl+C");
		menu.AppendMenu(MF_STRING | (pasteable ? 0 : kOff), IdPaste, L"Paste\tCtrl+V");

		const std::size_t removed = manager->recycler_get_count();
		std::vector<std::string> restore_names;
		if (removed > 0) {
			CMenu restore;
			WIN32_OP_D(restore.CreatePopupMenu());
			for (std::size_t i = 0; i < removed && IdRestoreBase + i <= IdRestoreLast; ++i) {
				pfc::string8 name;
				manager->recycler_get_name(i, name);
				restore_names.emplace_back(name.get_ptr());
				std::string shown;
				for (const char c : restore_names.back()) shown += c == '&' ? std::string("&&") : std::string(1, c == '\t' ? ' ' : c);
				restore.AppendMenu(MF_STRING, IdRestoreBase + static_cast<UINT>(i), pfc::stringcvt::string_os_from_utf8(shown.c_str()).get_ptr());
			}
			menu.AppendMenu(MF_POPUP, reinterpret_cast<UINT_PTR>(restore.Detach()), L"Restore");
		}

		contextmenu_manager::ptr contents;
		metadb_handle_list tracks;
		if (any) {
			for (std::size_t i = 0; i < count; ++i) {
				if (!mask[i]) continue;
				metadb_handle_list part;
				manager->playlist_get_all_items(i, part);
				tracks.add_items(part);
			}
		}
		if (tracks.get_count() > 0) {
			contents = contextmenu_manager::g_create();
			contextmenu_manager_v2::ptr contents2;
			if (contents->cast(contents2)) contents2->init_context_ex(tracks, contextmenu_manager::flag_view_reduced, contextmenu_item::caller_playlist_manager);
			else contents->init_context(tracks, contextmenu_manager::flag_view_reduced);
			if (contents->get_root() != nullptr) {
				CMenu sub;
				WIN32_OP_D(sub.CreatePopupMenu());
				contextmenu_manager::win32_build_menu(sub, contents->get_root(), static_cast<int>(IdContentsBase), static_cast<int>(IdContentsLast - IdContentsBase));
				menu.AppendMenu(MF_SEPARATOR);
				menu.AppendMenu(MF_POPUP, reinterpret_cast<UINT_PTR>(sub.Detach()), L"Contents");
			}
		}

		const int command = menu.TrackPopupMenu(TPM_RIGHTBUTTON | TPM_NONOTIFY | TPM_RETURNCMD, point.x, point.y, *this);
		if (command <= 0) return;
		if (command >= IdContentsBase && contents.is_valid()) {
			contents->execute_by_id(static_cast<unsigned>(command - IdContentsBase));
			return;
		}
		if (command >= IdRestoreBase && command <= IdRestoreLast) {
			const std::size_t which = static_cast<std::size_t>(command - IdRestoreBase);
			if (which >= restore_names.size()) return;
			const std::size_t now = manager->recycler_get_count();
			std::size_t target = SIZE_MAX;
			pfc::string8 name;
			if (which < now) {
				manager->recycler_get_name(which, name);
				if (restore_names[which] == name.get_ptr()) target = which;
			}
			for (std::size_t i = 0; target == SIZE_MAX && i < now; ++i) {
				manager->recycler_get_name(i, name);
				if (restore_names[which] == name.get_ptr()) target = i;
			}
			if (target != SIZE_MAX) manager->recycler_restore(target);
			return;
		}
		const std::size_t chosen = selected_single();
		switch (command) {
		case IdActivate:
			if (chosen != SIZE_MAX) manager->set_active_playlist(chosen);
			break;
		case IdRename:
			if (chosen != SIZE_MAX) {
				m_list.SelectSingle(chosen);
				m_list.TableEdit_Start(chosen, 0);
			}
			break;
		case IdRemove:
			remove_selected();
			break;
		case IdCreate:
			create_new();
			break;
		case IdAutoplaylist:
			if (chosen != SIZE_MAX && autoplaylist_manager::get()->is_client_present(chosen)) {
				autoplaylist_client::ptr client = autoplaylist_manager::get()->query_client(chosen);
				if (client.is_valid()) client->show_ui(chosen);
			}
			break;
		case IdCut:
			if (copy_selected()) remove_selected();
			break;
		case IdCopy:
			copy_selected();
			break;
		case IdPaste:
			paste(paste_target());
			break;
		case IdRevert:
			unison::follower_role::revert_to_leader(selected_rows());
			break;
		case IdDetach:
			unison::follower_role::detach(selected_rows());
			break;
		default:
			break;
		}
	}

	void on_items_added(t_size playlist, t_size, metadb_handle_list_cref, const bit_array&) override { changed(playlist); }
	void on_items_removed(t_size playlist, const bit_array&, t_size, t_size) override { changed(playlist); }
	void on_items_replaced(t_size playlist, const bit_array&, const pfc::list_base_const_t<t_on_items_replaced_entry>&) override { changed(playlist); }
	void on_playlist_activate(t_size, t_size) override {
		if (m_list.m_hWnd) m_list.UpdateItemsAll();
	}
	void on_playlist_renamed(t_size playlist, const char*, t_size) override {
		if (m_list.m_hWnd) m_list.ReloadItem(playlist);
	}
	void on_playlist_locked(t_size playlist, bool) override {
		if (m_list.m_hWnd) m_list.ReloadItem(playlist);
	}

	void on_playlist_created(t_size playlist, const char*, t_size) override {
		m_list.TableEdit_Abort(false);
		if (m_renameIndex != SIZE_MAX && playlist <= m_renameIndex) ++m_renameIndex;
		if (playlist <= m_totals.size()) m_totals.insert(m_totals.begin() + static_cast<std::ptrdiff_t>(playlist), Totals());
		if (m_list.m_hWnd) m_list.OnItemsInserted(playlist, 1, false);
	}

	void on_playlists_reorder(const t_size* order, t_size count) override {
		m_list.TableEdit_Abort(false);
		if (m_renameIndex != SIZE_MAX) {
			std::size_t moved = SIZE_MAX;
			for (std::size_t i = 0; i < count; ++i) {
				if (order[i] == m_renameIndex) moved = i;
			}
			m_renameIndex = moved;
		}
		if (m_ownChange) return;
		reload_totals_order(order, count);
		if (m_list.m_hWnd) m_list.OnItemsReordered(order, count);
	}

	void on_playlists_removed(const bit_array& mask, t_size before, t_size) override {
		m_list.TableEdit_Abort(false);
		if (m_renameIndex != SIZE_MAX) {
			if (m_renameIndex >= before || mask[m_renameIndex]) {
				m_renameIndex = SIZE_MAX;
			} else {
				std::size_t below = 0;
				for (std::size_t i = 0; i < m_renameIndex; ++i) if (mask[i]) ++below;
				m_renameIndex -= below;
			}
		}
		if (m_ownChange) return;
		std::vector<Totals> kept;
		for (std::size_t i = 0; i < m_totals.size() && i < before; ++i) if (!mask[i]) kept.push_back(m_totals[i]);
		m_totals = std::move(kept);
		if (m_list.m_hWnd) m_list.OnItemsRemoved(mask, before);
	}

	void on_changed_sorted(metadb_handle_list_cref, bool) override {
		if (m_totalsStale || !m_list.m_hWnd || !(m_layout.shown[kDuration] || m_layout.shown[kSize])) return;
		m_totalsStale = true;
		SetTimer(kTotalsTimer, kTotalsAfterMs);
	}

	void changed(std::size_t playlist) {
		if (playlist < m_totals.size()) m_totals[playlist].valid = false;
		if (m_list.m_hWnd) m_list.ReloadItem(playlist);
	}

	const ui_element_instance_callback_ptr m_callback;
	Layout m_layout;
	std::vector<std::size_t> m_shown;
	std::vector<Totals> m_totals;
	bool m_totalsStale = false;
	bool m_ownChange = false;
	std::size_t m_renameIndex = SIZE_MAX;
	pfc::com_ptr_t<IDataObject> m_clipboard;
	std::unique_ptr<KeyFilter> m_keys;
	service_ptr_t<ui_status_text_override> m_statusText;
	ManagerList m_list;
	const unison::sync_status::Listener m_statusListener;

protected:
	friend class ImplementBumpableElem<ManagerPanel>;
};

class ManagerElement : public ui_element_impl_withpopup<ManagerPanel> {};

static service_factory_single_t<ManagerElement> g_manager_element;

}
