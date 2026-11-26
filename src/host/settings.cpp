#include "host/pch.h"

#include "host/settings.h"
#include "host/version.h"

namespace unison::settings {

namespace {

constexpr GUID guid_autosave_enabled = {0x5da9f73f, 0xe06f, 0x4fe0, {0x84, 0x0a, 0x77, 0x1d, 0x1e, 0x8f, 0x7e, 0x7b}};
constexpr GUID guid_autosave_delay = {0xd9f270d4, 0xf8e9, 0x4c2c, {0x9c, 0x8b, 0x88, 0xef, 0x31, 0xd9, 0x9b, 0xb4}};
constexpr GUID guid_autosave_fallback = {0xfaad94b6, 0x8f18, 0x4327, {0xbd, 0x82, 0x78, 0x3b, 0xa8, 0x11, 0xec, 0x9b}};
constexpr GUID guid_advanced_branch = {0xbda736fc, 0x7d59, 0x495e, {0xaf, 0x2b, 0x2c, 0x6f, 0x81, 0x9c, 0x5a, 0x95}};
constexpr GUID guid_verbose_log = {0x7df7d1c7, 0x817a, 0x48c9, {0xa4, 0x6e, 0x56, 0xa2, 0x1f, 0xce, 0x0a, 0x0b}};

cfg_bool cfg_autosave_enabled(guid_autosave_enabled, true);
cfg_uint cfg_autosave_delay(guid_autosave_delay, kAutosaveDefaultDelayMinutes);
cfg_uint cfg_autosave_fallback(guid_autosave_fallback, kAutosaveDefaultFallbackMinutes);

advconfig_branch_factory advanced_branch(UNISON_DISPLAY_NAME, guid_advanced_branch, advconfig_branch::guid_branch_tools, 0);
advconfig_checkbox_factory advanced_verbose_log("Write every sync and save step to the console", guid_verbose_log, guid_advanced_branch, 0, false);

}

AutosaveSettings autosave() {
	AutosaveSettings value;
	value.enabled = cfg_autosave_enabled.get();
	value.delay_minutes = cfg_autosave_delay.get();
	value.fallback_minutes = cfg_autosave_fallback.get();
	return sanitized(value);
}

void set_autosave(const AutosaveSettings& value) {
	const AutosaveSettings clean = sanitized(value);
	cfg_autosave_enabled = clean.enabled;
	cfg_autosave_delay = clean.delay_minutes;
	cfg_autosave_fallback = clean.fallback_minutes;
}

bool verbose_log() {
	return advanced_verbose_log.get();
}

}
