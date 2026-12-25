#pragma once

#include "core/autosave_policy.h"
#include "core/follower_engine.h"
#include "core/model.h"

#include <string>
#include <vector>

namespace unison::settings {

enum class Role : std::uint32_t { off = 0, main = 1, follower = 2 };

struct Sync {
	Role role = Role::off;
	std::string name;
	std::uint16_t port = kDefaultPort;
	std::string key;
	std::string ignore_text;

	friend bool operator==(const Sync&, const Sync&) = default;
};

struct Follow {
	Id main_id;
	std::string main_name;
	std::string address;
	bool deleted_mirrors_return = false;
	bool read_tags = true;
	bool keep_order = true;
	bool keep_removed = true;
	bool keep_added = true;

	friend bool operator==(const Follow&, const Follow&) = default;
};

inline constexpr const char* kDefaultIgnoreText = "Selection\r\nLibrary Viewer Selection";

Follow follow();
void set_follow(const Follow& value);
std::vector<NotWanted> not_wanted();
void set_not_wanted(const std::vector<NotWanted>& value);
std::vector<NotWanted> mirrors_at_stop();
void set_mirrors_at_stop(const std::vector<NotWanted>& value);
std::vector<NotWanted> deletions_waiting();
void set_deletions_waiting(const std::vector<NotWanted>& value);
std::vector<Answer> answers(const Id& main_id);
void set_answers(const Id& main_id, const std::vector<Answer>& value);
std::string backed_up_for();
void set_backed_up_for(const std::string& value);
Id last_leader();
void set_last_leader(const Id& value);
bool tags_waiting();
void set_tags_waiting(bool value);

AutosaveSettings autosave();
void set_autosave(const AutosaveSettings& value);

Sync sync();
void set_sync(const Sync& value);
Sync sync_defaults();
std::vector<std::string> ignore_names();

Id instance_id();
Id new_instance_id();
std::string trimmed(const std::string& text);
std::string computer_name();
std::uint16_t discovery_port();
bool verbose_log();

}
