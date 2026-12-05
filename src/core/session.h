#pragma once

#include "core/bytes.h"
#include "core/entry_codec.h"
#include "core/messages.h"
#include "core/model.h"
#include "core/platform.h"

#include <deque>
#include <memory>
#include <optional>
#include <string>
#include <variant>
#include <vector>

namespace unison {

inline constexpr std::uint64_t kHandshakeTimeoutMs = 10000;
inline constexpr std::uint64_t kPingAfterMs = 30000;
inline constexpr std::uint64_t kSilenceTimeoutMs = 90000;
inline constexpr std::uint64_t kTransferStallMs = 60000;
inline constexpr std::size_t kMaxQueuedRequests = 8;
inline constexpr std::size_t kMaxQueuedOutput = std::size_t{2} << 20;
inline constexpr std::uint32_t kMaxParts = 65536;

struct SessionTimings {
	std::uint64_t handshake_ms = kHandshakeTimeoutMs;
	std::uint64_t ping_after_ms = kPingAfterMs;
	std::uint64_t silence_ms = kSilenceTimeoutMs;
	std::uint64_t stall_ms = kTransferStallMs;
};

struct Identity {
	Id id;
	std::string name;
	std::string key;
};

enum class CloseReason {
	none,
	refused_version,
	refused_key,
	refused_not_serving,
	refused_full,
	version_mismatch,
	other_main,
	main_failed_key_check,
	protocol_error,
	timeout,
	peer_said_bye,
	stalled,
	flooded,
};

const char* describe(CloseReason reason);

class OutputQueue {
public:
	ByteView pending() const { return ByteView(m_data.data() + m_sent, m_data.size() - m_sent); }
	void consumed(std::size_t count);
	bool empty() const { return m_sent == m_data.size(); }
	std::size_t size() const { return m_data.size() - m_sent; }
	bool add(const Message& message);

private:
	Bytes m_data;
	std::size_t m_sent = 0;
};

struct PlaylistWanted {
	Id id;
};

struct FollowerAccepted {
	Id follower_id;
	std::string name;
	std::uint8_t minor = 0;
};

struct SessionClosed {
	CloseReason reason = CloseReason::none;
	std::string detail;
};

using MainEvent = std::variant<PlaylistWanted, FollowerAccepted, SessionClosed>;

class MainSession {
public:
	enum class Admission { welcome, full, not_serving };

	MainSession(Platform& platform, Identity identity, Admission admission, std::uint64_t now_ms, const SessionTimings& timings = SessionTimings());

	void receive(ByteView data, std::uint64_t now_ms);
	void tick(std::uint64_t now_ms);
	void offer_manifest(std::shared_ptr<const Manifest> manifest);
	void provide_playlist(const Id& id, std::vector<Entry> entries);
	void provide_shared_playlist(const Id& id, std::shared_ptr<const std::vector<Entry>> entries);
	void playlist_missing(const Id& id);
	void say_bye();
	void set_room(bool has_room) { m_room = has_room; }

	ByteView output();
	void consumed(std::size_t count);
	bool has_output();
	std::vector<MainEvent> take_events();
	std::optional<std::uint64_t> next_deadline() const;

	bool accepted() const { return m_state == State::serving; }
	bool closed() const { return m_state == State::closed; }
	const Id& follower_id() const { return m_follower_id; }
	const std::string& follower_name() const { return m_follower_name; }
	std::uint64_t last_received() const { return m_last_received; }

private:
	enum class State { awaiting_hello, serving, closed };

	struct Transfer {
		Id id;
		ContentHash hash;
		std::shared_ptr<const std::vector<Entry>> entries;
		std::size_t next_entry = 0;
		std::uint32_t part_index = 0;
		EntryEncoder encoder;
	};

	void handle(const Message& message, std::uint64_t now_ms);
	void on_hello(const Hello& hello);
	void close(CloseReason reason, std::string detail = {});
	void send(const Message& message);
	void fill_output();
	void ask_for_next();
	void note_output(bool was_empty);

	Platform& m_platform;
	Identity m_identity;
	State m_state = State::awaiting_hello;
	Nonce m_nonce{};
	Id m_follower_id;
	std::string m_follower_name;
	FrameReader m_reader;
	OutputQueue m_output;
	std::vector<MainEvent> m_events;
	std::shared_ptr<const Manifest> m_pending_manifest;
	std::deque<Id> m_requests;
	bool m_waiting_for_host = false;
	bool m_room = true;
	std::optional<Transfer> m_transfer;
	std::uint64_t m_started = 0;
	std::uint64_t m_last_received = 0;
	std::uint64_t m_now = 0;
	std::uint64_t m_drain_mark = 0;
	SessionTimings m_timings;
};

struct Established {
	Id main_id;
	std::string main_name;
	std::uint8_t minor = 0;
	bool key_required = false;
};

struct ManifestReceived {
	Manifest manifest;
};

struct PlaylistReceived {
	Id id;
	ContentHash hash;
	std::vector<Entry> entries;
};

struct PlaylistGone {
	Id id;
};

using FollowerEvent = std::variant<Established, ManifestReceived, PlaylistReceived, PlaylistGone, SessionClosed>;

class FollowerSession {
public:
	FollowerSession(Platform& platform, Identity identity, std::optional<Id> expected_main, std::uint64_t now_ms, const SessionTimings& timings = SessionTimings());

	void receive(ByteView data, std::uint64_t now_ms);
	void tick(std::uint64_t now_ms);
	bool request(const Id& id, std::uint64_t now_ms);
	void say_bye();

	ByteView output() const { return m_output.pending(); }
	void consumed(std::size_t count) { m_output.consumed(count); }
	bool has_output() const { return !m_output.empty(); }
	std::vector<FollowerEvent> take_events();
	std::optional<std::uint64_t> next_deadline() const;

	bool established() const { return m_state == State::established; }
	bool closed() const { return m_state == State::closed; }
	bool busy() const { return m_request.has_value(); }
	const Id& main_id() const { return m_main_id; }
	std::uint8_t main_major() const { return m_main_major; }
	std::uint8_t main_minor() const { return m_main_minor; }

private:
	enum class State { awaiting_challenge, awaiting_welcome, established, closed };

	struct Request {
		Id id;
		bool started = false;
		ContentHash hash;
		std::uint32_t total = 0;
		std::uint32_t next_part = 0;
		std::unique_ptr<EntryDecoder> decoder;
		std::vector<Entry> entries;
		std::uint64_t last_progress = 0;
	};

	void handle(const Message& message, std::uint64_t now_ms);
	void on_challenge(const Challenge& challenge, std::uint64_t now_ms);
	void on_welcome(const Welcome& welcome);
	void on_part(const PlaylistPart& part, std::uint64_t now_ms);
	void close(CloseReason reason, std::string detail = {});
	void send(const Message& message);

	Platform& m_platform;
	Identity m_identity;
	std::optional<Id> m_expected_main;
	State m_state = State::awaiting_challenge;
	Nonce m_nonce{};
	Nonce m_main_nonce{};
	Id m_main_id;
	std::uint8_t m_main_major = 0;
	std::uint8_t m_main_minor = 0;
	bool m_key_required = false;
	FrameReader m_reader;
	OutputQueue m_output;
	std::vector<FollowerEvent> m_events;
	std::optional<Request> m_request;
	std::uint64_t m_started = 0;
	std::uint64_t m_last_received = 0;
	std::uint64_t m_last_sent = 0;
	std::uint64_t m_now = 0;
	std::uint64_t m_ping_token = 0;
	SessionTimings m_timings;
};

}
