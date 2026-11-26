#include "host/pch.h"

#include "host/log.h"
#include "host/message_window.h"

namespace unison {

namespace {

const wchar_t* const kClassName = L"foo_unison message window";
constexpr std::uint64_t kLongestTimerMs = 0x7FFFFFFF;

}

MessageWindow& MessageWindow::instance() {
	static MessageWindow window;
	return window;
}

bool MessageWindow::create() {
	if (m_window) return true;
	WNDCLASSW window_class = {};
	window_class.lpfnWndProc = &MessageWindow::window_proc;
	window_class.hInstance = core_api::get_my_instance();
	window_class.lpszClassName = kClassName;
	if (!RegisterClassW(&window_class) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
		log::line("could not register its window class, error " + std::to_string(GetLastError()));
		return false;
	}
	m_window = CreateWindowExW(0, kClassName, L"", 0, 0, 0, 0, 0, HWND_MESSAGE, nullptr, core_api::get_my_instance(), nullptr);
	if (!m_window) {
		log::line("could not create its message window, error " + std::to_string(GetLastError()));
		return false;
	}
	return true;
}

void MessageWindow::destroy() {
	if (!m_window) return;
	for (const auto& timer : m_timers) KillTimer(m_window, timer.first);
	m_timers.clear();
	DestroyWindow(m_window);
	m_window = nullptr;
	UnregisterClassW(kClassName, core_api::get_my_instance());
}

bool MessageWindow::start_timer(TimerId id, std::uint64_t delay_ms, Handler handler) {
	if (!m_window) return false;
	const UINT_PTR key = static_cast<UINT_PTR>(id);
	const UINT delay = static_cast<UINT>((std::min)(delay_ms, kLongestTimerMs));
	if (SetTimer(m_window, key, delay, nullptr) == 0) {
		m_timers.erase(key);
		log::line("could not start a timer, error " + std::to_string(GetLastError()));
		return false;
	}
	m_timers[key] = std::move(handler);
	return true;
}

void MessageWindow::stop_timer(TimerId id) {
	if (!m_window) return;
	const UINT_PTR key = static_cast<UINT_PTR>(id);
	if (m_timers.erase(key) > 0) KillTimer(m_window, key);
}

void MessageWindow::on_timer(UINT_PTR id) {
	KillTimer(m_window, id);
	const auto found = m_timers.find(id);
	if (found == m_timers.end()) return;
	const Handler handler = std::move(found->second);
	m_timers.erase(found);
	if (handler) handler();
}

LRESULT CALLBACK MessageWindow::window_proc(HWND window, UINT message, WPARAM w, LPARAM l) {
	if (message == WM_TIMER) {
		MessageWindow& self = instance();
		if (self.m_window == window) {
			try {
				self.on_timer(static_cast<UINT_PTR>(w));
			} catch (const std::exception& error) {
				log::line(std::string("a timer step failed: ") + error.what());
			} catch (...) {
				log::line("a timer step failed");
			}
		}
		return 0;
	}
	return DefWindowProcW(window, message, w, l);
}

}
