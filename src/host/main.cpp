#include "host/pch.h"

#include "host/version.h"

DECLARE_COMPONENT_VERSION(
	UNISON_DISPLAY_NAME,
	UNISON_VERSION_TEXT,
	"Mirrors the playlists of one foobar2000 on other PCs on the local network.\n"
	"On foobar2000 1.x it also saves configuration and playlists to disk shortly after they change.");

VALIDATE_COMPONENT_FILENAME(UNISON_FILE_NAME);
