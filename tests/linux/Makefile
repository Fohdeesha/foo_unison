CXX ?= g++
CHECKS ?= -fsanitize=address,undefined -fno-omit-frame-pointer -D_GLIBCXX_SANITIZE_VECTOR -D_GLIBCXX_ASSERTIONS
FLAGS = -std=c++20 -O1 -g -Wall -Wextra -Wno-missing-field-initializers -Isrc -Itests/core_tests $(CHECKS)
OUT ?= build/linux
SOURCES = $(wildcard src/core/*.cpp) tests/linux/platform_standin.cpp $(wildcard tests/core_tests/*.cpp)
OBJECTS = $(patsubst %.cpp,$(OUT)/%.o,$(notdir $(SOURCES)))
VPATH = src/core:tests/linux:tests/core_tests

$(OUT)/core_tests: $(OBJECTS)
	$(CXX) $(CHECKS) $^ -o $@

$(OUT)/%.o: %.cpp tests/linux/Makefile
	@mkdir -p $(OUT)
	$(CXX) $(FLAGS) -MMD -c $< -o $@

-include $(OBJECTS:.o=.d)
