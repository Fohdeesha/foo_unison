#pragma once

#include <sstream>
#include <string>

namespace test {

using Function = void (*)();

struct Registrar {
	Registrar(const char* name, Function function);
};

void fail(const char* file, int line, const std::string& what);

template <typename T>
concept Printable = requires(std::ostream& out, const T& value) { out << value; };

template <typename T>
void describe(std::ostream& out, const T& value) {
	if constexpr (Printable<T>) out << value;
	else out << "a value that cannot be printed";
}

template <typename A, typename B>
void check_equal(const A& a, const B& b, const char* a_text, const char* b_text, const char* file, int line) {
	if (a == b) return;
	std::ostringstream text;
	text << a_text << " == " << b_text << ": ";
	describe(text, a);
	text << " against ";
	describe(text, b);
	fail(file, line, text.str());
}

int run_all(int argc, char** argv);
unsigned effort();

}

#define TEST(name) \
	static void name(); \
	static const ::test::Registrar registrar_##name(#name, &name); \
	static void name()

#define CHECK(condition) \
	do { \
		if (!(condition)) ::test::fail(__FILE__, __LINE__, #condition); \
	} while (false)

#define CHECK_EQ(a, b) ::test::check_equal((a), (b), #a, #b, __FILE__, __LINE__)
