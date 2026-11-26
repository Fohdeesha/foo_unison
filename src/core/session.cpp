#include "core/session.h"

#include <algorithm>

namespace unison {

namespace {

constexpr std::size_t kCompactOutputAt = 65536;

template <typename... Ts>
struct Overloaded : Ts... {
	using Ts::operator()...;
};
template <typename... Ts>
Overloaded(Ts...) -> Overloaded<Ts...>;

std::uint64_t elapsed(std::uint64_t now, std::uint64_t then) {
	return now > then ? now - then : 0;
}

std::size_t path_bytes(const std::vector<Entry>& entries) {
	std::size_t total = 0;
	for (const Entry& entry : entries) total += entry.path.size();
	return total;
}

std::string version_text(std::uint8_t major, std::uint8_t minor) {
	return std::to_string(major) + "." + std::to_string(minor);
}

bool has_duplicate_ids(const Manifest& manifest) {
	std::vector<Id> ids;
	ids.reserve(manifest.entries.size());
	for (const ManifestEntry& entry : manifest.entries) ids.push_back(entry.id);
	std::sort(ids.begin(), ids.end());
	return std::adjacent_find(ids.begin(), ids.end()) != ids.end();
}

}

const char* describe(CloseReason reason) {
	switch (reason) {
	case CloseReason::none: return "closed";
	case CloseReason::refused_version: return "the main PC speaks another version of the protocol";
	case CloseReason::refused_key: return "the main PC refused the network key";
	case CloseReason::refused_not_serving: return "the main PC is not serving";
	case CloseReason::refused_full: return "the main PC has no room for another follower";
	case CloseReason::version_mismatch: return "the other side speaks another version of the protocol";
	case CloseReason::other_main: return "another main PC answered at that address";
	case CloseReason::main_failed_key_check: return "the main PC does not have this network key";
	case CloseReason::protocol_error: return "the other side sent something that is not part of the protocol";
	case CloseReason::timeout: return "the other side stopped answering";
	case CloseReason::peer_said_bye: return "the other side closed the connection";
	case CloseReason::stalled: return "a playlist transfer stopped making progress";
	case CloseReason::flooded: return "the other side does not read what it asks for";
	}
	return "closed";
}

void OutputQueue::consumed(std::size_t count) {
	m_sent += (std::min)(count, m_data.size() - m_sent);
	if (m_sent == m_data.size()) {
		m_data.clear();
		m_sent = 0;
	} else if (m_sent >= kCompactOutputAt) {
		m_data.erase(m_data.begin(), m_data.begin() + static_cast<std::ptrdiff_t>(m_sent));
		m_sent = 0;
	}
}

bool OutputQueue::add(const Message& message) {
	return encode_frame(message, m_data);
}

MainSession::MainSession(Platform& platform, Identity identity, Admission admission, std::uint64_t now_ms, const SessionTimings& timings)
	: m_platform(platform), m_identity(std::move(identity)), m_started(now_ms), m_last_received(now_ms), m_now(now_ms), m_drain_mark(now_ms), m_timings(timings) {
	if (admission == Admission::full) {
		send(Refused{RefusedReason::full});
		close(CloseReason::refused_full);
		return;
	}
	if (admission == Admission::not_serving) {
		send(Refused{RefusedReason::not_serving});
		close(CloseReason::refused_not_serving);
		return;
	}
	m_platform.random(m_nonce);
	Challenge challenge;
	challenge.main_id = m_identity.id;
	challenge.nonce = m_nonce;
	challenge.flags = m_identity.key.empty() ? std::uint8_t{0} : kFlagKeyRequired;
	send(challenge);
}

void MainSession::note_output(bool was_empty) {
	if (was_empty && !m_output.empty()) m_drain_mark = m_now;
}

void MainSession::consumed(std::size_t count) {
	m_output.consumed(count);
	if (count > 0) m_drain_mark = m_now;
}

void MainSession::send(const Message& message) {
	const bool was_empty = m_output.empty();
	if (!m_output.add(message)) {
		close(CloseReason::protocol_error, "a message could not be encoded");
		return;
	}
	note_output(was_empty);
	if (m_output.size() > kMaxQueuedOutput) close(CloseReason::flooded);
}

void MainSession::close(CloseReason reason, std::string detail) {
	if (m_state == State::closed) return;
	m_state = State::closed;
	m_transfer.reset();
	m_requests.clear();
	m_pending_manifest.reset();
	m_waiting_for_host = false;
	m_events.push_back(SessionClosed{reason, std::move(detail)});
}

void MainSession::receive(ByteView data, std::uint64_t now_ms) {
	if (m_state == State::closed) return;
	m_now = now_ms;
	m_reader.feed(data);
	for (;;) {
		std::uint8_t type = 0;
		Bytes payload;
		const FrameReader::Status status = m_reader.next(type, payload);
		if (status == FrameReader::Status::need_more) return;
		if (status == FrameReader::Status::invalid) {
			close(CloseReason::protocol_error, "a frame was larger than allowed");
			return;
		}
		const auto message = decode_message(type, payload);
		if (!message) {
			close(CloseReason::protocol_error, "message type " + std::to_string(type) + " could not be read");
			return;
		}
		m_last_received = now_ms;
		handle(*message, now_ms);
		if (m_state == State::closed) return;
	}
}

void MainSession::handle(const Message& message, std::uint64_t) {
	if (m_state == State::awaiting_hello) {
		if (const Hello* hello = std::get_if<Hello>(&message)) {
			on_hello(*hello);
		} else if (std::holds_alternative<Bye>(message)) {
			close(CloseReason::peer_said_bye);
		} else {
			close(CloseReason::protocol_error, "something other than a greeting came first");
		}
		return;
	}
	std::visit(Overloaded{
		[this](const Get& get) {
			if (get.id.is_zero() || m_requests.size() >= kMaxQueuedRequests) {
				close(CloseReason::protocol_error, "too many playlist requests at once");
				return;
			}
			m_requests.push_back(get.id);
			ask_for_next();
		},
		[this](const Ping& ping) { send(Pong{ping.token}); },
		[](const Pong&) {},
		[this](const Bye&) { close(CloseReason::peer_said_bye); },
		[this](const auto&) { close(CloseReason::protocol_error, "a message that only a main PC sends arrived"); },
	}, message);
}

void MainSession::on_hello(const Hello& hello) {
	if (hello.major != kProtocolMajor) {
		send(Refused{RefusedReason::version});
		close(CloseReason::refused_version, "follower speaks " + version_text(hello.major, hello.minor));
		return;
	}
	if (hello.follower_id.is_zero()) {
		close(CloseReason::protocol_error, "the follower sent no id");
		return;
	}
	if (!m_identity.key.empty()) {
		const Proof expected = follower_proof(m_platform, m_identity.key, m_nonce, hello.nonce, hello.follower_id, m_identity.id);
		if (!equal_in_constant_time(expected, hello.proof)) {
			send(Refused{RefusedReason::key});
			close(CloseReason::refused_key);
			return;
		}
	}
	if (!m_room) {
		send(Refused{RefusedReason::full});
		close(CloseReason::refused_full);
		return;
	}
	m_follower_id = hello.follower_id;
	m_follower_name = hello.name;
	Welcome welcome;
	welcome.proof = main_proof(m_platform, m_identity.key, m_nonce, hello.nonce, hello.follower_id, m_identity.id);
	welcome.name = m_identity.name;
	send(welcome);
	if (m_state == State::closed) return;
	m_state = State::serving;
	m_events.push_back(FollowerAccepted{m_follower_id, m_follower_name, (std::min)(hello.minor, kProtocolMinor)});
}

void MainSession::ask_for_next() {
	if (m_state != State::serving || m_waiting_for_host || m_transfer || m_requests.empty()) return;
	m_waiting_for_host = true;
	m_events.push_back(PlaylistWanted{m_requests.front()});
}

void MainSession::provide_playlist(const Id& id, std::vector<Entry> entries) {
	if (m_state != State::serving || !m_waiting_for_host || m_requests.empty() || m_requests.front() != id) return;
	const bool sendable = entries.size() <= kMaxPlaylistEntries && path_bytes(entries) <= kMaxPlaylistPathBytes && std::all_of(entries.begin(), entries.end(), [](const Entry& entry) { return valid_path(entry.path); });
	if (!sendable) {
		playlist_missing(id);
		return;
	}
	m_waiting_for_host = false;
	m_requests.pop_front();
	Transfer transfer;
	transfer.id = id;
	transfer.hash = content_hash(m_platform, entries);
	transfer.entries = std::move(entries);
	m_transfer = std::move(transfer);
}

void MainSession::playlist_missing(const Id& id) {
	if (m_state != State::serving || !m_waiting_for_host || m_requests.empty() || m_requests.front() != id) return;
	m_waiting_for_host = false;
	m_requests.pop_front();
	send(Gone{id});
	ask_for_next();
}

void MainSession::offer_manifest(std::shared_ptr<const Manifest> manifest) {
	if (m_state == State::closed) return;
	m_pending_manifest = std::move(manifest);
}

void MainSession::say_bye() {
	if (m_state == State::closed) return;
	const bool was_empty = m_output.empty();
	m_output.add(Bye{});
	note_output(was_empty);
	close(CloseReason::none);
}

void MainSession::fill_output() {
	if (m_state != State::serving || !m_output.empty()) return;
	if (m_transfer) {
		Transfer& transfer = *m_transfer;
		PlaylistPart part;
		part.id = transfer.id;
		part.hash = transfer.hash;
		part.total_entries = static_cast<std::uint32_t>(transfer.entries.size());
		part.part_index = transfer.part_index++;
		const std::size_t room = kMaxPartBytes - (3 * kMaxVarintBytes + kMaxPathBytes);
		while (transfer.next_entry < transfer.entries.size() && part.data.size() <= room) {
			transfer.encoder.append(transfer.entries[transfer.next_entry++], part.data);
		}
		part.last = transfer.next_entry == transfer.entries.size();
		const bool finished = part.last;
		send(part);
		if (m_state == State::closed) return;
		if (finished) {
			m_transfer.reset();
			ask_for_next();
		}
		return;
	}
	if (m_pending_manifest) {
		const std::shared_ptr<const Manifest> manifest = std::move(m_pending_manifest);
		m_pending_manifest.reset();
		if (!m_output.add(*manifest)) close(CloseReason::protocol_error, "the playlist list is too large to send");
		note_output(true);
	}
}

ByteView MainSession::output() {
	fill_output();
	return m_output.pending();
}

bool MainSession::has_output() {
	fill_output();
	return !m_output.empty();
}

std::vector<MainEvent> MainSession::take_events() {
	std::vector<MainEvent> events;
	events.swap(m_events);
	return events;
}

void MainSession::tick(std::uint64_t now_ms) {
	if (m_state == State::closed) return;
	m_now = now_ms;
	if (m_state == State::awaiting_hello && elapsed(now_ms, m_started) >= m_timings.handshake_ms) {
		close(CloseReason::timeout, "no greeting arrived");
	} else if (m_state == State::serving && elapsed(now_ms, m_last_received) >= m_timings.silence_ms) {
		close(CloseReason::timeout);
	} else if (m_state == State::serving && !m_output.empty() && elapsed(now_ms, m_drain_mark) >= m_timings.stall_ms) {
		close(CloseReason::stalled, "the follower stopped reading");
	}
}

std::optional<std::uint64_t> MainSession::next_deadline() const {
	if (m_state == State::awaiting_hello) return m_started + m_timings.handshake_ms;
	if (m_state != State::serving) return std::nullopt;
	std::uint64_t deadline = m_last_received + m_timings.silence_ms;
	if (!m_output.empty()) deadline = (std::min)(deadline, m_drain_mark + m_timings.stall_ms);
	return deadline;
}

FollowerSession::FollowerSession(Platform& platform, Identity identity, std::optional<Id> expected_main, std::uint64_t now_ms, const SessionTimings& timings)
	: m_platform(platform), m_identity(std::move(identity)), m_expected_main(expected_main), m_started(now_ms), m_last_received(now_ms), m_last_sent(now_ms), m_now(now_ms), m_timings(timings) {}

void FollowerSession::send(const Message& message) {
	if (!m_output.add(message)) {
		close(CloseReason::protocol_error, "a message could not be encoded");
		return;
	}
	m_last_sent = m_now;
	if (m_output.size() > kMaxQueuedOutput) close(CloseReason::flooded);
}

void FollowerSession::close(CloseReason reason, std::string detail) {
	if (m_state == State::closed) return;
	m_state = State::closed;
	m_request.reset();
	m_events.push_back(SessionClosed{reason, std::move(detail)});
}

void FollowerSession::receive(ByteView data, std::uint64_t now_ms) {
	if (m_state == State::closed) return;
	m_now = now_ms;
	m_reader.feed(data);
	for (;;) {
		std::uint8_t type = 0;
		Bytes payload;
		const FrameReader::Status status = m_reader.next(type, payload);
		if (status == FrameReader::Status::need_more) return;
		if (status == FrameReader::Status::invalid) {
			close(CloseReason::protocol_error, "a frame was larger than allowed");
			return;
		}
		const auto message = decode_message(type, payload);
		if (!message) {
			close(CloseReason::protocol_error, "message type " + std::to_string(type) + " could not be read");
			return;
		}
		m_last_received = now_ms;
		handle(*message, now_ms);
		if (m_state == State::closed) return;
	}
}

void FollowerSession::handle(const Message& message, std::uint64_t now_ms) {
	if (const Refused* refused = std::get_if<Refused>(&message)) {
		if (m_state == State::established) {
			close(CloseReason::protocol_error, "a refusal arrived after the greeting");
			return;
		}
		switch (refused->reason) {
		case RefusedReason::version: close(CloseReason::refused_version); break;
		case RefusedReason::key: close(CloseReason::refused_key); break;
		case RefusedReason::not_serving: close(CloseReason::refused_not_serving); break;
		case RefusedReason::full: close(CloseReason::refused_full); break;
		}
		return;
	}
	if (std::holds_alternative<Bye>(message)) {
		close(CloseReason::peer_said_bye);
		return;
	}
	if (m_state == State::awaiting_challenge) {
		if (const Challenge* challenge = std::get_if<Challenge>(&message)) on_challenge(*challenge, now_ms);
		else close(CloseReason::protocol_error, "the main PC did not start with its challenge");
		return;
	}
	if (m_state == State::awaiting_welcome) {
		if (const Welcome* welcome = std::get_if<Welcome>(&message)) on_welcome(*welcome);
		else close(CloseReason::protocol_error, "the main PC did not answer the greeting");
		return;
	}
	std::visit(Overloaded{
		[this](const Manifest& manifest) {
			if (has_duplicate_ids(manifest)) {
				close(CloseReason::protocol_error, "the playlist list names one playlist twice");
				return;
			}
			m_events.push_back(ManifestReceived{manifest});
		},
		[this, now_ms](const PlaylistPart& part) { on_part(part, now_ms); },
		[this](const Gone& gone) {
			if (!m_request || m_request->started || m_request->id != gone.id) {
				close(CloseReason::protocol_error, "a playlist was reported gone that was not asked for");
				return;
			}
			m_request.reset();
			m_events.push_back(PlaylistGone{gone.id});
		},
		[this](const Ping& ping) { send(Pong{ping.token}); },
		[](const Pong&) {},
		[this](const auto&) { close(CloseReason::protocol_error, "a message that only a follower sends arrived"); },
	}, message);
}

void FollowerSession::on_challenge(const Challenge& challenge, std::uint64_t) {
	m_main_major = challenge.major;
	m_main_minor = challenge.minor;
	if (challenge.major != kProtocolMajor) {
		close(CloseReason::version_mismatch, "main PC speaks " + version_text(challenge.major, challenge.minor) + ", this PC " + version_text(kProtocolMajor, kProtocolMinor));
		return;
	}
	if (challenge.main_id.is_zero()) {
		close(CloseReason::protocol_error, "the main PC sent no id");
		return;
	}
	if (m_expected_main && *m_expected_main != challenge.main_id) {
		close(CloseReason::other_main, to_hex(challenge.main_id.view()));
		return;
	}
	m_main_id = challenge.main_id;
	m_main_nonce = challenge.nonce;
	m_key_required = (challenge.flags & kFlagKeyRequired) != 0;
	m_platform.random(m_nonce);
	Hello hello;
	hello.follower_id = m_identity.id;
	hello.nonce = m_nonce;
	hello.proof = follower_proof(m_platform, m_identity.key, m_main_nonce, m_nonce, m_identity.id, m_main_id);
	hello.name = m_identity.name;
	send(hello);
	if (m_state != State::closed) m_state = State::awaiting_welcome;
}

void FollowerSession::on_welcome(const Welcome& welcome) {
	if (!m_identity.key.empty()) {
		const Proof expected = main_proof(m_platform, m_identity.key, m_main_nonce, m_nonce, m_identity.id, m_main_id);
		if (!equal_in_constant_time(expected, welcome.proof)) {
			close(CloseReason::main_failed_key_check);
			return;
		}
	}
	m_state = State::established;
	m_events.push_back(Established{m_main_id, welcome.name, (std::min)(m_main_minor, kProtocolMinor), m_key_required});
}

bool FollowerSession::request(const Id& id, std::uint64_t now_ms) {
	if (m_state != State::established || m_request || id.is_zero()) return false;
	m_now = now_ms;
	Request wanted;
	wanted.id = id;
	wanted.last_progress = now_ms;
	m_request = std::move(wanted);
	send(Get{id});
	return m_state == State::established;
}

void FollowerSession::on_part(const PlaylistPart& part, std::uint64_t now_ms) {
	if (!m_request || m_request->id != part.id) {
		close(CloseReason::protocol_error, "playlist data arrived that was not asked for");
		return;
	}
	Request& wanted = *m_request;
	if (!wanted.started) {
		wanted.started = true;
		wanted.hash = part.hash;
		wanted.total = part.total_entries;
		wanted.decoder = std::make_unique<EntryDecoder>(part.total_entries);
		wanted.entries.reserve((std::min)(part.total_entries, std::uint32_t{65536}));
	}
	if (part.part_index != wanted.next_part || part.part_index >= kMaxParts || part.hash != wanted.hash || part.total_entries != wanted.total) {
		close(CloseReason::protocol_error, "the parts of a playlist do not fit together");
		return;
	}
	++wanted.next_part;
	wanted.last_progress = now_ms;
	if (!wanted.decoder->feed(part.data, wanted.entries)) {
		close(CloseReason::protocol_error, "the entries of a playlist could not be read");
		return;
	}
	if (!part.last) return;
	if (!wanted.decoder->complete() || content_hash(m_platform, wanted.entries) != wanted.hash) {
		close(CloseReason::protocol_error, "a playlist arrived incomplete or changed on the way");
		return;
	}
	PlaylistReceived received;
	received.id = wanted.id;
	received.hash = wanted.hash;
	received.entries = std::move(wanted.entries);
	m_request.reset();
	m_events.push_back(std::move(received));
}

void FollowerSession::say_bye() {
	if (m_state == State::closed) return;
	m_output.add(Bye{});
	close(CloseReason::none);
}

std::vector<FollowerEvent> FollowerSession::take_events() {
	std::vector<FollowerEvent> events;
	events.swap(m_events);
	return events;
}

void FollowerSession::tick(std::uint64_t now_ms) {
	if (m_state == State::closed) return;
	m_now = now_ms;
	if (m_state != State::established) {
		if (elapsed(now_ms, m_started) >= m_timings.handshake_ms) close(CloseReason::timeout, "the main PC did not finish the greeting");
		return;
	}
	if (elapsed(now_ms, m_last_received) >= m_timings.silence_ms) {
		close(CloseReason::timeout);
		return;
	}
	if (m_request && elapsed(now_ms, m_request->last_progress) >= m_timings.stall_ms) {
		close(CloseReason::stalled);
		return;
	}
	if (elapsed(now_ms, m_last_sent) >= m_timings.ping_after_ms) send(Ping{++m_ping_token});
}

std::optional<std::uint64_t> FollowerSession::next_deadline() const {
	if (m_state == State::closed) return std::nullopt;
	if (m_state != State::established) return m_started + m_timings.handshake_ms;
	std::uint64_t deadline = m_last_received + m_timings.silence_ms;
	deadline = (std::min)(deadline, m_last_sent + m_timings.ping_after_ms);
	if (m_request) deadline = (std::min)(deadline, m_request->last_progress + m_timings.stall_ms);
	return deadline;
}

}
