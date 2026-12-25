#pragma once

#include <helpers/foobar2000+atl.h>

#include "host/dialogs.h"

#include <initializer_list>
#include <string>
#include <vector>

namespace unison {

struct Row {
	std::string key;
	std::vector<std::string> cells;
};

struct Column {
	const wchar_t* title = L"";
	int share = 1;
};

class RowList {
public:
	void attach(HWND dialog, int control, std::initializer_list<Column> columns);
	void show(const std::vector<Row>& rows);
	void fit_columns();
	void select_all();
	std::vector<std::size_t> selected() const;
	HWND window() const { return m_list; }

private:
	void remove(std::size_t row);
	void insert(std::size_t row, const Row& what);
	void update(std::size_t row, const Row& what);

	CListViewCtrl m_list;
	std::vector<int> m_shares;
	std::vector<Row> m_rows;
};

}
