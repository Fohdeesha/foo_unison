#pragma once

#include "core/bytes.h"
#include "core/local_changes.h"
#include "core/model.h"
#include "core/platform.h"

#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <vector>

namespace unison {

struct MirrorTag {
	Id main_id;
	Id playlist_id;
	ContentHash applied_hash;
	std::string applied_name;
	bool needs_content = false;
	std::optional<ContentHash> split_hash;
	LocalChanges local;
	std::optional<ContentHash> shown_hash;
	bool refresh = false;

	ContentHash shown() const { return shown_hash ? *shown_hash : applied_hash; }
	friend bool operator==(const MirrorTag&, const MirrorTag&) = default;
};

Bytes encode_tag(const MirrorTag& tag);
std::optional<MirrorTag> decode_tag(ByteView data);

struct LocalPlaylist {
	std::string name;
	bool locked = false;
	bool autoplaylist = false;
	std::optional<MirrorTag> tag;
};

enum class ReplaceResult { done, refused_unchanged, failed_changed };

enum class BackupReason { started_following, deleting_mirrors, taking_over, making_exact_copies };
enum class BackupProgress { writing, written, failed };

class PlaylistHost {
public:
	virtual ~PlaylistHost() = default;
	virtual std::size_t count() = 0;
	virtual LocalPlaylist describe(std::size_t index) = 0;
	virtual std::vector<Entry> entries(std::size_t index) = 0;
	virtual std::optional<std::size_t> create(std::string_view name, std::size_t position) = 0;
	virtual std::optional<std::size_t> create_copy(std::size_t source, std::string_view name, std::size_t position) = 0;
	virtual bool rename(std::size_t index, std::string_view name) = 0;
	virtual bool remove(std::size_t index) = 0;
	virtual bool prepare(std::span<const Entry> entries) = 0;
	virtual void discard_prepared() = 0;
	virtual ReplaceResult replace_range(std::size_t index, std::size_t first, std::size_t removed) = 0;
	virtual bool set_tag(std::size_t index, const MirrorTag* tag) = 0;
	virtual std::optional<std::size_t> active() = 0;
	virtual void activate(std::size_t index) = 0;
	virtual std::optional<std::uint64_t> back_up(std::span<const std::size_t> indices, BackupReason reason) = 0;
	virtual BackupProgress backup_progress(std::uint64_t ticket) = 0;
};

class IgnoreList {
public:
	IgnoreList() = default;
	IgnoreList(Platform& platform, const std::vector<std::string>& names);

	bool contains(Platform& platform, std::string_view name) const;
	bool empty() const { return m_folded.empty(); }

private:
	std::vector<std::string> m_folded;
};

std::vector<std::string> split_lines(std::string_view text);
std::string local_copy_name(std::string_view base, const std::vector<std::string>& taken);

struct ContentDifference {
	std::size_t first = 0;
	std::size_t removed = 0;
	std::size_t inserted = 0;
};

ContentDifference difference(std::span<const Entry> current, std::span<const Entry> wanted);

bool deletions_need_a_question(std::size_t missing, std::size_t mirrors);

}
