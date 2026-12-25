#include "test.h"

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <vector>

namespace test {

namespace {

struct Case {
	const char* name;
	Function function;
};

std::vector<Case>& cases() {
	static std::vector<Case> list;
	return list;
}

int g_failures_in_case = 0;
unsigned g_effort = 1;

}

Registrar::Registrar(const char* name, Function function) {
	cases().push_back({name, function});
}

void fail(const char* file, int line, const std::string& what) {
	++g_failures_in_case;
	if (g_failures_in_case <= 20) std::printf("    FAILED %s(%d): %s\n", file, line, what.c_str());
}

unsigned effort() {
	return g_effort;
}

int run_all(int argc, char** argv) {
	std::setvbuf(stdout, nullptr, _IONBF, 0);
	const char* filter = argc > 1 ? argv[1] : nullptr;
	if (argc > 2) g_effort = static_cast<unsigned>((std::max)(1, std::atoi(argv[2])));
	int ran = 0;
	int failed = 0;
	for (const Case& entry : cases()) {
		if (filter && *filter == '-' ? std::strstr(entry.name, filter + 1) != nullptr : filter && !std::strstr(entry.name, filter)) continue;
		g_failures_in_case = 0;
		try {
			entry.function();
		} catch (const std::exception& error) {
			fail(entry.name, 0, std::string("exception: ") + error.what());
		} catch (...) {
			fail(entry.name, 0, "unknown exception");
		}
		++ran;
		if (g_failures_in_case > 0) {
			++failed;
			std::printf("FAIL %s (%d checks)\n", entry.name, g_failures_in_case);
		} else {
			std::printf("ok   %s\n", entry.name);
		}
	}
	std::printf("%d tests, %d failed\n", ran, failed);
	if (ran == 0) return 2;
	return failed == 0 ? 0 : 1;
}

}

int main(int argc, char** argv) {
	return test::run_all(argc, argv);
}
