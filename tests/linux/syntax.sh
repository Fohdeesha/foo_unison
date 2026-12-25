#!/bin/sh
windows=$1
source=$2
sdk=$PWD/third_party/foobar2000-sdk
compiler=$(ls /usr/lib/llvm-*/bin/clang-cl | sort -V | tail -1)
bad=0
for target in i686-pc-windows-msvc x86_64-pc-windows-msvc; do
	out=$("$compiler" --target=$target /Zs /std:c++20 /EHsc /MD /W4 /utf-8 -fms-compatibility-version=19.44 -ferror-limit=30 \
		-Wno-unused-command-line-argument -Wno-missing-field-initializers -Wno-unknown-pragmas -Wno-overloaded-virtual -Wno-pragma-pack \
		-Wno-invalid-noreturn -Wno-delete-non-abstract-non-virtual-dtor -Wno-unused-value -Wno-sign-compare \
		-Wshadow -Wshorten-64-to-32 -Wimplicit-int-conversion \
		-Xclang -ivfsoverlay -Xclang "$PWD/overlay.json" \
		/imsvc "$windows/include" /imsvc "$windows/ucrt" /imsvc "$windows/shared" /imsvc "$windows/um" \
		/imsvc "$sdk" /imsvc "$sdk/foobar2000" /imsvc "$PWD/third_party/wtl/Include" /Isrc /Itests/net_tests /Itests/core_tests \
		-DNDEBUG -DUNICODE -D_UNICODE -D_DISABLE_CONSTEXPR_MUTEX_CONSTRUCTOR -D_WIN32_WINNT=0x0601 -DWINVER=0x0601 -D_WINDLL "$source" 2>&1)
	code=$?
	[ $code -eq 0 ] && [ -z "$out" ] && continue
	bad=1
	echo "== $source for $target"
	echo "$out" | head -60
done
[ $bad -eq 0 ] && echo "ok $source"
exit $bad
