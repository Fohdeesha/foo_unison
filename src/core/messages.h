#pragma once

#include "core/bytes.h"
#include "core/model.h"

#include <optional>
#include <string>
#include <variant>
#include <vector>

namespace unison {

enum class MessageType : std::uint8_t {
	challenge = 1,
	hello = 2,
	welcome = 3,
	refused = 4,
	manifest = 5,
	get = 6,
	playlist_part = 7,
	gone = 8,
	ping = 9,
	pong = 10,
	bye = 11,
};

enum class RefusedReason : std::uint8_t {
	version = 1,
	key = 2,
	full = 4,
	same_identity = 5,
};

inline constexpr std::uint8_t kFlagKeyRequired = 1;
inline constexpr std::size_t kFrameHeaderBytes = 5;

struct Challenge {
	std::uint8_t major = kProtocolMajor;
	std::uint8_t minor = kProtocolMinor;
	Id main_id;
	Nonce nonce{};
	std::uint8_t flags = 0;
	friend bool operator==(const Challenge&, const Challenge&) = default;
};

struct Hello {
	std::uint8_t major = kProtocolMajor;
	std::uint8_t minor = kProtocolMinor;
	Id follower_id;
	Nonce nonce{};
	Proof proof{};
	std::string name;
	friend bool operator==(const Hello&, const Hello&) = default;
};

struct Welcome {
	Proof proof{};
	std::string name;
	friend bool operator==(const Welcome&, const Welcome&) = default;
};

struct Refused {
	RefusedReason reason = RefusedReason::version;
	friend bool operator==(const Refused&, const Refused&) = default;
};

struct Get {
	Id id;
	friend bool operator==(const Get&, const Get&) = default;
};

struct PlaylistPart {
	Id id;
	ContentHash hash;
	std::uint32_t total_entries = 0;
	std::uint32_t part_index = 0;
	bool last = false;
	Bytes data;
	friend bool operator==(const PlaylistPart&, const PlaylistPart&) = default;
};

struct Gone {
	Id id;
	friend bool operator==(const Gone&, const Gone&) = default;
};

struct Ping {
	std::uint64_t token = 0;
	friend bool operator==(const Ping&, const Ping&) = default;
};

struct Pong {
	std::uint64_t token = 0;
	friend bool operator==(const Pong&, const Pong&) = default;
};

struct Bye {
	friend bool operator==(const Bye&, const Bye&) = default;
};

using Message = std::variant<Challenge, Hello, Welcome, Refused, Manifest, Get, PlaylistPart, Gone, Ping, Pong, Bye>;

bool encode_frame(const Message& message, Bytes& out);
bool encode_frame(const Manifest& manifest, Bytes& out);
bool fits_in_a_frame(const Manifest& manifest);
std::optional<Message> decode_message(std::uint8_t type, ByteView payload);

class FrameReader {
public:
	enum class Status { frame, need_more, invalid };

	void feed(ByteView data);
	Status next(std::uint8_t& type, Bytes& payload);
	std::size_t buffered() const { return m_buffer.size() - m_start; }

private:
	Bytes m_buffer;
	std::size_t m_start = 0;
	bool m_invalid = false;
};

inline constexpr std::size_t kDiscoveryNonceBytes = 8;
using DiscoveryNonce = std::array<std::uint8_t, kDiscoveryNonceBytes>;

struct DiscoveryQuery {
	std::uint8_t major = kProtocolMajor;
	DiscoveryNonce nonce{};
	friend bool operator==(const DiscoveryQuery&, const DiscoveryQuery&) = default;
};

struct DiscoveryAnnounce {
	std::uint8_t major = kProtocolMajor;
	DiscoveryNonce nonce{};
	Id main_id;
	std::uint16_t tcp_port = 0;
	std::uint8_t flags = 0;
	std::string name;
	friend bool operator==(const DiscoveryAnnounce&, const DiscoveryAnnounce&) = default;
};

Bytes encode_discovery(const DiscoveryQuery& query);
Bytes encode_discovery(const DiscoveryAnnounce& announce);
std::optional<DiscoveryQuery> decode_discovery_query(ByteView datagram);
std::optional<DiscoveryAnnounce> decode_discovery_announce(ByteView datagram);

}
