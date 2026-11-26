#pragma once

#include <cstdint>
#include <optional>

namespace unison {

inline constexpr std::uint32_t kAutosaveDefaultDelayMinutes = 5;
inline constexpr std::uint32_t kAutosaveDefaultFallbackMinutes = 60;
inline constexpr std::uint32_t kAutosaveMinDelayMinutes = 1;
inline constexpr std::uint32_t kAutosaveMaxMinutes = 1440;
inline constexpr std::uint64_t kAutosaveRetryMs = 30000;

struct AutosaveSettings {
	bool enabled = true;
	std::uint32_t delay_minutes = kAutosaveDefaultDelayMinutes;
	std::uint32_t fallback_minutes = kAutosaveDefaultFallbackMinutes;

	friend bool operator==(const AutosaveSettings&, const AutosaveSettings&) = default;
};

AutosaveSettings sanitized(AutosaveSettings settings);

class AutosavePolicy {
public:
	void configure(const AutosaveSettings& settings, std::uint64_t now_ms);
	void note_change(std::uint64_t now_ms);
	void note_save(bool succeeded, std::uint64_t now_ms);

	bool save_due(std::uint64_t now_ms) const;
	std::optional<std::uint64_t> wait_ms(std::uint64_t now_ms) const;
	bool has_unsaved_change() const { return m_dirty; }
	const AutosaveSettings& settings() const { return m_settings; }

private:
	std::optional<std::uint64_t> due_at() const;

	AutosaveSettings m_settings;
	bool m_started = false;
	bool m_dirty = false;
	bool m_retry = false;
	std::uint64_t m_first_change = 0;
	std::uint64_t m_reference = 0;
	std::uint64_t m_retry_at = 0;
};

}
