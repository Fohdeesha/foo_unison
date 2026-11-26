#pragma once

#include "core/autosave_policy.h"

namespace unison::settings {

AutosaveSettings autosave();
void set_autosave(const AutosaveSettings& value);

bool verbose_log();

}
