#!/bin/bash
set -u
root=$(cd "$(dirname "$0")/.." && pwd)
key=${UNISON_KEY:-$USERPROFILE/.ssh/egm-vm-testing.key}
locks=${UNISON_LOCKS:-/c/work/LOCKS}
slots=${UNISON_SLOTS:-192.168.1.92:vm2-lane:5 192.168.1.92:vm2-rust2:5 192.168.1.92:vm2-rust:5 192.168.1.27:vm-rust2:8 192.168.1.27:vm-rust:8}
windows=jon@192.168.1.93
base=/root/foo_unison
options=(-i "$key" -o BatchMode=yes -o ConnectTimeout=10 -o LogLevel=ERROR)
host=
slot=
jobs=4

usage() {
	echo "usage: tools/linux.sh tests [name] [effort]     core tests, a few times faster than on Windows"
	echo "       tools/linux.sh checked [name] [effort]   the same under address and undefined-behaviour checkers"
	echo "       tools/linux.sh mutations [name ...]      breaks the guards of the core, several at a time"
	echo "       tools/linux.sh syntax [file ...]         compiles the Windows sources with clang, without making programs"
	echo "       tools/linux.sh clean                     removes what this project keeps on both machines"
	exit 2
}

far() {
	ssh "${options[@]}" "root@$host" "$@"
}

release() {
	[ -n "$slot" ] && mv "$locks/$slot" "$locks/$slot.released-foo_unison-$(date +%m%d-%H%M%S)"
	slot=
}

take_slot() {
	local entry name count
	for _ in $(seq 1 200); do
		for entry in $slots; do
			IFS=: read -r host name count <<< "$entry"
			[ -n "${2:-}" ] && [ "$host" != "$2" ] && continue
			mkdir "$locks/$name" 2>/dev/null || continue
			slot=$name
			jobs=$count
			trap release EXIT
			trap 'exit 143' TERM INT HUP
			echo "foo_unison: $1, $jobs processes, nice 19; $(date '+%Y-%m-%d %H:%M')" > "$locks/$slot/holder.txt"
			echo "on $host ($slot)"
			return
		done
		sleep 3
	done
	echo "no slot was free within ten minutes"
	exit 9
}

send() {
	local folder=$1
	shift
	tar cf - -C "$root" "$@" | far "mkdir -p $base/$folder/work && cd $base/$folder && rm -rf in && mkdir in && tar xf - -C in && cd in && find . -type f | while read -r f; do cmp -s \"\$f\" \"../work/\$f\" || { mkdir -p \"../work/\$(dirname \"\$f\")\"; cp \"\$f\" \"../work/\$f\"; }; done; cd ../work && find src tests -type f | while read -r f; do [ -e \"../in/\$f\" ] || rm -f \"\$f\"; done"
}

run_tests() {
	local out=$1 checks=$2 name=${3:-} effort=${4:-1}
	send core src/core src/host/platform_win.h tests/core_tests tests/linux
	far "cd $base/core/work && nice -n 19 make -k -s -f tests/linux/Makefile -j $jobs $checks OUT=$out > make.log 2>&1 || { grep -E 'error|multiple|undefined' make.log | head -40; exit 1; }" || { echo "DID NOT BUILD"; exit 1; }
	if [ -n "$name" ]; then
		far "cd $base/core/work && nice -n 19 $out/core_tests $name $effort 2>&1 | grep -v '^ok '"
		return
	fi
	far "cd $base/core/work && rm -rf logs && mkdir logs && printf '%s\n' -random_ \$(grep -ho 'TEST(random_[a-z_]*' tests/core_tests/random_history_tests.cpp | cut -c6-) | xargs -P $jobs -I{} sh -c 'nice -n 19 $out/core_tests {} $effort > logs/{} 2>&1'; cat logs/* | grep -v '^ok '"
}

run_mutations() {
	send mutations src/core src/host/platform_win.h tests/core_tests tests/linux tests/mutations.json
	far "cd $base/mutations/work && nice -n 19 python3 tests/linux/mutations.py -j $jobs $*"
}

send_headers() {
	far "test -d $base/windows/um" && return
	echo "copying the headers of the Windows build machine"
	far "mkdir -p $base/windows"
	local kit tools
	kit=$(ssh "${options[@]}" "$windows" "(Get-ChildItem 'C:\Program Files (x86)\Windows Kits\10\Include' | Sort-Object Name | Select-Object -Last 1).FullName" | tr -d '\r')
	tools=$(ssh "${options[@]}" "$windows" "(Get-ChildItem 'C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Tools\MSVC' | Sort-Object Name | Select-Object -Last 1).FullName" | tr -d '\r')
	ssh "${options[@]}" "$windows" "cmd /c \"tar czf - -C \"\"$kit\"\" ucrt shared um -C \"\"$tools\"\" include -C \"\"$tools\atlmfc\"\" include\"" | far "tar xzf - -C $base/windows"
}

run_syntax() {
	local files="$*"
	[ -z "$files" ] && files=$(cd "$root" && ls src/net/*.cpp src/host/*.cpp tests/net_tests/*.cpp | tr '\n' ' ')
	send_headers
	far "test -d $base/syntax/third_party" || tar czf - -C "$root" --exclude='*.lib' third_party | far "mkdir -p $base/syntax && tar xzf - -C $base/syntax"
	tar czf - -C "$root" src tests | far "cd $base/syntax && rm -rf src tests && tar xzf -"
	far "cd $base/syntax && python3 tests/linux/overlay.py $base/windows $base/syntax && printf '%s\n' $files | xargs -P 4 -I{} nice -n 19 sh tests/linux/syntax.sh $base/windows {}"
}

clean() {
	local entry name count
	for entry in 192.168.1.92 192.168.1.27; do
		host=$entry
		far "rm -rf $base; ls $base 2>/dev/null"
		echo "$host: nothing of this project is left"
	done
}

[ $# -gt 0 ] || usage
task=$1
shift
case $task in
	tests) take_slot "core tests" && run_tests build/fast CHECKS= "$@" ;;
	checked) take_slot "core tests under memory checkers" && run_tests build/checked "" "$@" ;;
	mutations) take_slot "mutation cases of the core" && run_mutations "$@" ;;
	syntax) take_slot "syntax check of the Windows sources" 192.168.1.92 && run_syntax "$@" ;;
	clean) clean ;;
	*) usage ;;
esac
