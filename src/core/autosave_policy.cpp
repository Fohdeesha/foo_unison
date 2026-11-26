#include "core/autosave_policy.h"

#include <algorithm>

namespace unison {

namespace {

constexpr std::uint64_t kMsPerMinute = 60000;

}

AutosaveSettings sanitized(AutosaveSettings settings) {
	settings.delay_minutes = std::clamp(settings.delay_minutes, kAutosaveMinDelayMinutes, kAutosaveMaxMinutes);
	settings.fallback_minutes = std::min(settings.fallback_minutes, kAutosaveMaxMinutes);
	return settings;
}

void AutosavePolicy::configure(const AutosaveSettings& settings, std::uint64_t now_ms) {
	m_settings = sanitized(settings);
	if (!m_started) {
		m_started = true;
		m_reference = now_ms;
	}
}

void AutosavePolicy::note_change(std::uint64_t now_ms) {
	if (m_dirty) return;
	m_dirty = true;
	m_first_change = now_ms;
}

void AutosavePolicy::note_save(bool succeeded, std::uint64_t now_ms) {
	if (succeeded) {
		m_dirty = false;
		m_retry = false;
		m_reference = now_ms;
		return;
	}
	m_retry = true;
	m_retry_at = now_ms + kAutosaveRetryMs;
}

std::optional<std::uint64_t> AutosavePolicy::due_at() const {
	if (!m_started || !m_settings.enabled) return std::nullopt;
	if (m_retry) return m_retry_at;
	std::optional<std::uint64_t> due;
	if (m_dirty) due = m_first_change + m_settings.delay_minutes * kMsPerMinute;
	if (m_settings.fallback_minutes > 0) {
		const std::uint64_t fallback = m_reference + m_settings.fallback_minutes * kMsPerMinute;
		if (!due || fallback < *due) due = fallback;
	}
	return due;
}

bool AutosavePolicy::save_due(std::uint64_t now_ms) const {
	const auto due = due_at();
	return due && now_ms >= *due;
}

std::optional<std::uint64_t> AutosavePolicy::wait_ms(std::uint64_t now_ms) const {
	const auto due = due_at();
	if (!due) return std::nullopt;
	return *due > now_ms ? *due - now_ms : 0;
}

}
