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
	return base.size() == 4 && (base.compare(0, 3, "COM") == 0 || base.compare(0, 3, "LPT") == 0) && base[3] >= '1' && base[3] <= '9';
}

bool refused_by_windows(char c) {
	return static_cast<unsigned char>(c) < 0x20 || std::string_view("<>:\"/\\|?*").find(c) != std::string_view::npos;
}

bool digit(char c) {
	return c >= '0' && c <= '9';
}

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
	return candidate + ".fpl";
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
		if (names.size() <= kBackupsKept) continue;
		BackupPrune prune;
		prune.excess = names.size() - kBackupsKept;
		for (const std::string& name : names) {
			if (name != just_written) prune.candidates.push_back(name);
		}
		plans.push_back(std::move(prune));
	}
	return plans;
}

}
