#include "host/row_list.h"

#include <algorithm>
#include <numeric>

namespace unison {

namespace {

std::wstring wide(const std::string& text) {
	return std::wstring(pfc::stringcvt::string_wide_from_utf8(text.c_str()).get_ptr());
}

}

void RowList::attach(HWND dialog, int control, std::initializer_list<Column> columns) {
	m_list = ::GetDlgItem(dialog, control);
	m_list.SetExtendedListViewStyle(LVS_EX_FULLROWSELECT | LVS_EX_DOUBLEBUFFER | LVS_EX_LABELTIP);
	int index = 0;
	for (const Column& column : columns) {
		m_list.InsertColumn(index++, column.title, LVCFMT_LEFT, 10);
		m_shares.push_back(column.share);
	}
	fit_columns();
}

void RowList::fit_columns() {
	CRect area;
	if (!m_list.IsWindow() || !m_list.GetClientRect(&area)) return;
	const int width = area.Width() - ((m_list.GetStyle() & WS_VSCROLL) ? 0 : GetSystemMetrics(SM_CXVSCROLL));
	const int shares = std::accumulate(m_shares.begin(), m_shares.end(), 0);
	int used = 0;
	for (std::size_t i = 0; i < m_shares.size(); ++i) {
		const int next = i + 1 == m_shares.size() ? width - used : width * m_shares[i] / shares;
		m_list.SetColumnWidth(static_cast<int>(i), (std::max)(next, 20));
		used += next;
	}
}

void RowList::show(const std::vector<Row>& rows) {
	const auto row_of = [](const std::vector<Row>& list, const std::string& key, std::size_t from) {
		return static_cast<std::size_t>(std::find_if(list.begin() + static_cast<std::ptrdiff_t>(from), list.end(), [&key](const Row& row) { return row.key == key; }) - list.begin());
	};
	for (std::size_t i = m_rows.size(); i-- > 0;) {
		if (row_of(rows, m_rows[i].key, 0) == rows.size()) remove(i);
	}
	for (std::size_t i = 0; i < rows.size(); ++i) {
		const std::size_t now = row_of(m_rows, rows[i].key, i);
		if (now == i && i < m_rows.size()) {
			update(i, rows[i]);
			continue;
		}
		if (now < m_rows.size()) remove(now);
		insert(i, rows[i]);
	}
	while (m_rows.size() > rows.size()) remove(m_rows.size() - 1);
}

void RowList::remove(std::size_t row) {
	m_list.DeleteItem(static_cast<int>(row));
	m_rows.erase(m_rows.begin() + static_cast<std::ptrdiff_t>(row));
}

void RowList::insert(std::size_t row, const Row& what) {
	m_list.InsertItem(static_cast<int>(row), wide(what.cells.front()).c_str());
	for (std::size_t cell = 1; cell < what.cells.size(); ++cell) m_list.SetItemText(static_cast<int>(row), static_cast<int>(cell), wide(what.cells[cell]).c_str());
	m_rows.insert(m_rows.begin() + static_cast<std::ptrdiff_t>(row), what);
}

void RowList::update(std::size_t row, const Row& what) {
	for (std::size_t cell = 0; cell < what.cells.size(); ++cell) {
		if (what.cells[cell] != m_rows[row].cells[cell]) m_list.SetItemText(static_cast<int>(row), static_cast<int>(cell), wide(what.cells[cell]).c_str());
	}
	m_rows[row] = what;
}

void RowList::select_all() {
	m_list.SetItemState(-1, LVIS_SELECTED, LVIS_SELECTED);
}

std::vector<std::size_t> RowList::selected() const {
	std::vector<std::size_t> result;
	for (int item = m_list.GetNextItem(-1, LVNI_SELECTED); item >= 0 && static_cast<std::size_t>(item) < m_rows.size(); item = m_list.GetNextItem(item, LVNI_SELECTED)) result.push_back(static_cast<std::size_t>(item));
	return result;
}

}
