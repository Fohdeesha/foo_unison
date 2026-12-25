#include "core/backup_names.h"

#include <algorithm>
#include <map>

namespace unison {

namespace {

bool reserved(std::string_view name) {
	std::string base(name.substr(0, name.find('.')));
	while (!base.empty() && base.back() == ' ') base.pop_back();
	for (char& c : base) {
		if (c >= 'a' && c <= 'z') c = static_cast<char>(c - 'a' + 'A');
	}
	if (base == "CON" || base == "PRN" || base == "AUX" || base == "NUL") return true;
	if (base.size() < 4 || (base.compare(0, 3, "COM") != 0 && base.compare(0, 3, "LPT") != 0)) return false;
	const std::string_view number = std::string_view(base).substr(3);
	if (number.size() == 1) return number[0] >= '0' && number[0] <= '9';
	return number == "\xC2\xB9" || number == "\xC2\xB2" || number == "\xC2\xB3";
}

bool refused_by_windows(char c) {
	return static_cast<unsigned char>(c) < 0x20 || std::string_view("<>:\"/\\|?*").find(c) != std::string_view::npos;
}

bool digit(char c) {
	return c >= '0' && c <= '9';
}

constexpr std::string_view kEscaped = "\\\t\r\n";
constexpr std::string_view kEscapes = "\\trn";

}

const char* backup_reason_words(BackupReason reason) {
	switch (reason) {
	case BackupReason::started_following: return "before following";
	case BackupReason::deleting_mirrors: return "before deleting mirrors";
	case BackupReason::taking_over: return "before taking over playlists";
	case BackupReason::making_exact_copies: return "before making exact copies";
	}
	return "backup";
}

std::string backup_folder_name(std::string_view stamp, BackupReason reason) {
	return std::string(stamp) + " " + backup_reason_words(reason);
}

bool backup_folder_stamped(std::string_view name) {
	if (name.size() < 21) return false;
	for (std::size_t i = 0; i < 19; ++i) {
		const char c = name[i];
		if (i == 10) {
			if (c != ' ') return false;
		} else if (i == 4 || i == 7 || i == 13 || i == 16) {
			if (c != '-') return false;
		} else if (!digit(c)) {
			return false;
		}
	}
	return name[19] == ' ';
}

std::string BackupFileNames::next(std::string_view playlist_name) {
	std::string clean;
	clean.reserve(playlist_name.size());
	for (const char c : playlist_name) clean += refused_by_windows(c) ? '_' : c;
	if (clean.size() > kLongestBackupFileName) {
		std::size_t cut = kLongestBackupFileName;
		while (cut > 0 && (static_cast<unsigned char>(clean[cut]) & 0xC0) == 0x80) --cut;
		clean.resize(cut);
	}
	while (!clean.empty() && (clean.back() == ' ' || clean.back() == '.')) clean.pop_back();
	const std::size_t first = clean.find_first_not_of(' ');
	clean = first == std::string::npos ? std::string() : clean.substr(first);
	if (clean.empty()) clean = "Playlist";
	if (reserved(clean)) clean = "_" + clean;
	std::string candidate = clean;
	for (int number = 2; std::find(m_taken.begin(), m_taken.end(), m_platform.fold_case(candidate)) != m_taken.end(); ++number) candidate = clean + " (" + std::to_string(number) + ")";
	m_taken.push_back(m_platform.fold_case(candidate));
	return candidate + std::string(kBackupPlaylistSuffix);
}

std::string encode_backup_names(const std::vector<SavedPlaylist>& playlists) {
	std::string text;
	for (const SavedPlaylist& playlist : playlists) {
		text += playlist.file + "\t";
		for (const char c : playlist.name) {
			const std::size_t which = kEscaped.find(c);
			if (which == std::string_view::npos) text += c;
			else text += {'\\', kEscapes[which]};
		}
		text += "\r\n";
	}
	return text;
}

std::vector<SavedPlaylist> decode_backup_names(std::string_view text) {
	std::vector<SavedPlaylist> playlists;
	while (!text.empty()) {
		const std::size_t end = (std::min)(text.find('\n'), text.size());
		std::string_view line = text.substr(0, end);
		text.remove_prefix((std::min)(end + 1, text.size()));
		if (!line.empty() && line.back() == '\r') line.remove_suffix(1);
		const std::size_t tab = line.find('\t');
		if (tab == 0 || tab == std::string_view::npos) continue;
		SavedPlaylist playlist{std::string(line.substr(0, tab)), std::string()};
		const std::string_view written = line.substr(tab + 1);
		for (std::size_t i = 0; i < written.size(); ++i) {
			const std::size_t which = written[i] == '\\' && i + 1 < written.size() ? kEscapes.find(written[i + 1]) : std::string_view::npos;
			playlist.name += which == std::string_view::npos ? written[i] : kEscaped[which];
			if (which != std::string_view::npos) ++i;
		}
		playlists.push_back(std::move(playlist));
	}
	return playlists;
}

std::vector<SavedPlaylist> playlists_in_backup(std::string_view names_text, std::vector<std::string> files) {
	std::vector<SavedPlaylist> playlists;
	for (SavedPlaylist& listed : decode_backup_names(names_text)) {
		const auto file = std::find(files.begin(), files.end(), listed.file);
		if (file == files.end()) continue;
		files.erase(file);
		playlists.push_back(std::move(listed));
	}
	std::sort(files.begin(), files.end());
	for (const std::string& file : files) {
		const std::size_t stem = file.size() > kBackupPlaylistSuffix.size() ? file.size() - kBackupPlaylistSuffix.size() : file.size();
		playlists.push_back(SavedPlaylist{file, file.substr(0, stem)});
	}
	return playlists;
}

BackupFolders sort_backup_folders(const std::vector<std::string>& names) {
	BackupFolders folders;
	for (const std::string& name : names) {
		if (!backup_folder_stamped(name)) continue;
		const bool unfinished = name.size() >= kBackupWritingSuffix.size() && std::string_view(name).substr(name.size() - kBackupWritingSuffix.size()) == kBackupWritingSuffix;
		(unfinished ? folders.unfinished : folders.finished).push_back(name);
	}
	std::sort(folders.finished.begin(), folders.finished.end());
	std::sort(folders.unfinished.begin(), folders.unfinished.end());
	return folders;
}

std::string backup_folder_kind(std::string_view name) {
	std::string_view kind = name.size() > 20 ? name.substr(20) : std::string_view();
	if (kind.size() >= 4 && kind.back() == ')') {
		const std::size_t open = kind.rfind(" (");
		if (open != std::string_view::npos && open + 3 < kind.size()) {
			const std::string_view number = kind.substr(open + 2, kind.size() - open - 3);
			if (std::all_of(number.begin(), number.end(), digit)) kind = kind.substr(0, open);
		}
	}
	return std::string(kind);
}

std::vector<BackupPrune> plan_backup_prune(const BackupFolders& folders, std::string_view just_written) {
	std::map<std::string, std::vector<std::string>> kinds;
	for (const std::string& name : folders.finished) kinds[backup_folder_kind(name)].push_back(name);
	std::vector<BackupPrune> plans;
	for (const auto& [kind, names] : kinds) {
		const bool keep_first = kind == backup_reason_words(BackupReason::started_following);
		const std::size_t rotating = names.size() - (keep_first ? 1 : 0);
		if (rotating <= kBackupsKept) continue;
		BackupPrune prune;
		prune.excess = rotating - kBackupsKept;
		for (std::size_t i = keep_first ? 1 : 0; i < names.size(); ++i) {
			if (names[i] != just_written) prune.candidates.push_back(names[i]);
		}
		plans.push_back(std::move(prune));
	}
	return plans;
}

}
