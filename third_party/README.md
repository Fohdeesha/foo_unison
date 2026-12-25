# Third-party code

## foobar2000-sdk

The foobar2000 SDK, release 2026-10-01, from https://www.foobar2000.org/SDK (`SDK-2026-10-01.7z`), unpacked as shipped.
Its licence is `foobar2000-sdk/sdk-license.txt`; `pfc` and `libPPUI` carry their own licence files in their folders.

One edit was made, and nothing else may be changed here:

- `foobar2000/SDK/foobar2000-versions.h`: `FOOBAR2000_TARGET_VERSION` is 80 instead of 81, by moving the comment
  marker from the line for 80 to the line for 81. Target 80 is what lets the 32-bit build run in foobar2000 1.6 as well
  as in 2.x. The header offers no way to set this from outside.

The files keep their original line endings (`.gitattributes` turns off line-ending conversion for this folder).

Built and linked: `pfc`, `foobar2000/SDK`, `foobar2000/foobar2000_component_client`, `foobar2000/helpers`, `libPPUI` and
the import libraries in `foobar2000/shared`. The sample component is not used.

## wtl

The headers of the Windows Template Library 10.0.10320 (`WTL10_10320_Release.zip` from its SourceForge project), unpacked as
shipped. Their licence is the Microsoft Public License, `wtl/MS-PL.txt`. libPPUI needs them, and through it the Unison
Playlist Manager and the Decisions and Restore windows. Nothing may be changed here.
