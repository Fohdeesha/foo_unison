#pragma once

#include <functional>
#include <map>

namespace unison {

enum class TimerId : UINT_PTR {
	autosave = 1,
};

class MessageWindow {
public:
	using Handler = std::function<void()>;

	static MessageWindow& instance();

	bool create();
	void destroy();
	bool exists() const { return m_window != nullptr; }
	HWND handle() const { return m_window; }

	bool start_timer(TimerId id, std::uint64_t delay_ms, Handler handler);
	void stop_timer(TimerId id);

private:
	MessageWindow() = default;

	static LRESULT CALLBACK window_proc(HWND window, UINT message, WPARAM w, LPARAM l);
	void on_timer(UINT_PTR id);

	HWND m_window = nullptr;
	std::map<UINT_PTR, Handler> m_timers;
};

}
