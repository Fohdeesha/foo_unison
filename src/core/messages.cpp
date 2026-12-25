#include "core/messages.h"

#include <algorithm>
#include <cstring>

namespace unison {

namespace {

constexpr std::uint8_t kDiscoveryMagic[4] = {'F', 'U', 'N', 'I'};
constexpr std::uint8_t kDiscoveryQueryKind = 1;
constexpr std::uint8_t kDiscoveryAnnounceKind = 2;
constexpr std::size_t kCompactThreshold = 65536;
constexpr std::size_t kManifestHeadBytes = 12;
constexpr std::size_t kManifestEntryBytes = 55;

bool put_name(ByteWriter& writer, std::string_view name) {
	if (name.size() > kMaxNameBytes) return false;
	writer.u16(static_cast<std::uint16_t>(name.size()));
	writer.text(name);
	return true;
}

bool get_name(ByteReader& reader, std::string& name) {
	std::uint16_t size = 0;
	if (!reader.u16(size) || size > kMaxNameBytes) return false;
	if (!reader.text(size, name)) return false;
	return name.find('\0') == std::string::npos;
}

struct Encoder {
	ByteWriter& writer;
	MessageType type = MessageType::bye;
	bool valid = true;

	void operator()(const Challenge& message) {
		type = MessageType::challenge;
		writer.u8(message.major);
		writer.u8(message.minor);
		writer.raw(message.main_id.view());
		writer.raw(message.nonce);
		writer.u8(message.flags);
	}
	void operator()(const Hello& message) {
		type = MessageType::hello;
		writer.u8(message.major);
		writer.u8(message.minor);
		writer.raw(message.follower_id.view());
		writer.raw(message.nonce);
		writer.raw(message.proof);
		valid = put_name(writer, message.name);
	}
	void operator()(const Welcome& message) {
		type = MessageType::welcome;
		writer.raw(message.proof);
		valid = put_name(writer, message.name);
	}
	void operator()(const Refused& message) {
		type = MessageType::refused;
		writer.u8(static_cast<std::uint8_t>(message.reason));
	}
	void operator()(const Manifest& message) {
		type = MessageType::manifest;
		if (message.entries.size() > kMaxManifestEntries) {
			valid = false;
			return;
		}
		writer.u64(message.generation);
		writer.u32(static_cast<std::uint32_t>(message.entries.size()));
		for (const ManifestEntry& entry : message.entries) {
			writer.raw(entry.id.view());
			writer.raw(entry.hash.view());
			writer.u32(entry.entry_count);
			writer.raw(entry.origin.view());
			writer.u8(entry.flags);
			if (!put_name(writer, entry.name)) valid = false;
		}
	}
	void operator()(const Get& message) {
		type = MessageType::get;
		writer.raw(message.id.view());
	}
	void operator()(const PlaylistPart& message) {
		type = MessageType::playlist_part;
		if (message.data.size() > kMaxPartBytes) {
			valid = false;
			return;
		}
		writer.raw(message.id.view());
		writer.raw(message.hash.view());
		writer.u32(message.total_entries);
		writer.u32(message.part_index);
		writer.u8(static_cast<std::uint8_t>(message.last ? 1 : 0));
		writer.raw(message.data);
	}
	void operator()(const Gone& message) {
		type = MessageType::gone;
		writer.raw(message.id.view());
	}
	void operator()(const Ping& message) {
		type = MessageType::ping;
		writer.u64(message.token);
	}
	void operator()(const Pong& message) {
		type = MessageType::pong;
		writer.u64(message.token);
	}
	void operator()(const Bye&) {
		type = MessageType::bye;
	}
};

std::optional<Message> decode_challenge(ByteReader& reader) {
	Challenge message;
	if (!reader.u8(message.major) || !reader.u8(message.minor) || !reader.fill(message.main_id.bytes) || !reader.fill(message.nonce) || !reader.u8(message.flags)) return std::nullopt;
	return message;
}

std::optional<Message> decode_hello(ByteReader& reader) {
	Hello message;
	if (!reader.u8(message.major) || !reader.u8(message.minor) || !reader.fill(message.follower_id.bytes) || !reader.fill(message.nonce) || !reader.fill(message.proof) || !get_name(reader, message.name)) return std::nullopt;
	return message;
}

std::optional<Message> decode_welcome(ByteReader& reader) {
	Welcome message;
	if (!reader.fill(message.proof) || !get_name(reader, message.name)) return std::nullopt;
	return message;
}

std::optional<Message> decode_refused(ByteReader& reader) {
	std::uint8_t reason = 0;
	if (!reader.u8(reason)) return std::nullopt;
	switch (static_cast<RefusedReason>(reason)) {
	case RefusedReason::version:
	case RefusedReason::key:
	case RefusedReason::full:
	case RefusedReason::same_identity: return Refused{static_cast<RefusedReason>(reason)};
	}
	return std::nullopt;
}

std::optional<Message> decode_manifest(ByteReader& reader) {
	Manifest message;
	std::uint32_t count = 0;
	if (!reader.u64(message.generation) || !reader.u32(count) || count > kMaxManifestEntries) return std::nullopt;
	message.entries.reserve((std::min)(count, std::uint32_t{1024}));
	for (std::uint32_t i = 0; i < count; ++i) {
		ManifestEntry entry;
		if (!reader.fill(entry.id.bytes) || !reader.fill(entry.hash.bytes) || !reader.u32(entry.entry_count) || !reader.fill(entry.origin.bytes) || !reader.u8(entry.flags) || !get_name(reader, entry.name)) return std::nullopt;
		if (entry.id.is_zero() || entry.entry_count > kMaxPlaylistEntries) return std::nullopt;
		message.entries.push_back(std::move(entry));
	}
	return message;
}

std::optional<Message> decode_playlist_part(ByteReader& reader) {
	PlaylistPart message;
	std::uint8_t last = 0;
	if (!reader.fill(message.id.bytes) || !reader.fill(message.hash.bytes) || !reader.u32(message.total_entries) || !reader.u32(message.part_index) || !reader.u8(last)) return std::nullopt;
	if (last > 1 || message.total_entries > kMaxPlaylistEntries || reader.remaining() > kMaxPartBytes) return std::nullopt;
	message.last = last == 1;
	ByteView data;
	if (!reader.raw(reader.remaining(), data)) return std::nullopt;
	message.data.assign(data.begin(), data.end());
	return message;
}

template <typename T>
std::optional<Message> decode_id_message(ByteReader& reader) {
	T message;
	if (!reader.fill(message.id.bytes)) return std::nullopt;
	return message;
}

template <typename T>
std::optional<Message> decode_token_message(ByteReader& reader) {
	T message;
	if (!reader.u64(message.token)) return std::nullopt;
	return message;
}

}

namespace {

template <typename Write>
bool framed(Bytes& out, Write write) {
	const std::size_t start = out.size();
	ByteWriter writer(out);
	writer.u32(0);
	writer.u8(0);
	Encoder encoder{writer};
	write(encoder);
	const std::size_t payload = out.size() - start - kFrameHeaderBytes;
	if (!encoder.valid || payload > kMaxFramePayload) {
		out.resize(start);
		return false;
	}
	for (int i = 0; i < 4; ++i) out[start + static_cast<std::size_t>(i)] = static_cast<std::uint8_t>(payload >> (8 * i));
	out[start + 4] = static_cast<std::uint8_t>(encoder.type);
	return true;
}

}

bool encode_frame(const Message& message, Bytes& out) {
	return framed(out, [&message](Encoder& encoder) { std::visit(encoder, message); });
}

bool encode_frame(const Manifest& manifest, Bytes& out) {
	return framed(out, [&manifest](Encoder& encoder) { encoder(manifest); });
}

bool fits_in_a_frame(const Manifest& manifest) {
	if (manifest.entries.size() > kMaxManifestEntries) return false;
	std::size_t payload = kManifestHeadBytes;
	for (const ManifestEntry& entry : manifest.entries) {
		if (entry.name.size() > kMaxNameBytes) return false;
		payload += kManifestEntryBytes + entry.name.size();
	}
	return payload <= kMaxFramePayload;
}

std::optional<Message> decode_message(std::uint8_t type, ByteView payload) {
	if (payload.size() > kMaxFramePayload) return std::nullopt;
	ByteReader reader(payload);
	std::optional<Message> message;
	switch (static_cast<MessageType>(type)) {
	case MessageType::challenge: message = decode_challenge(reader); break;
	case MessageType::hello: message = decode_hello(reader); break;
	case MessageType::welcome: message = decode_welcome(reader); break;
	case MessageType::refused: message = decode_refused(reader); break;
	case MessageType::manifest: message = decode_manifest(reader); break;
	case MessageType::get: message = decode_id_message<Get>(reader); break;
	case MessageType::playlist_part: message = decode_playlist_part(reader); break;
	case MessageType::gone: message = decode_id_message<Gone>(reader); break;
	case MessageType::ping: message = decode_token_message<Ping>(reader); break;
	case MessageType::pong: message = decode_token_message<Pong>(reader); break;
	case MessageType::bye: message = Bye{}; break;
	default: return std::nullopt;
	}
	if (!message || !reader.at_end()) return std::nullopt;
	return message;
}

void FrameReader::feed(ByteView data) {
	if (m_invalid) return;
	if (m_start > 0 && (m_start == m_buffer.size() || m_start >= kCompactThreshold)) {
		m_buffer.erase(m_buffer.begin(), m_buffer.begin() + static_cast<std::ptrdiff_t>(m_start));
		m_start = 0;
	}
	m_buffer.insert(m_buffer.end(), data.begin(), data.end());
}

FrameReader::Status FrameReader::next(std::uint8_t& type, Bytes& payload) {
	if (m_invalid) return Status::invalid;
	const std::size_t available = m_buffer.size() - m_start;
	if (available < kFrameHeaderBytes) return Status::need_more;
	std::size_t size = 0;
	for (int i = 0; i < 4; ++i) size |= static_cast<std::size_t>(m_buffer[m_start + static_cast<std::size_t>(i)]) << (8 * i);
	if (size > kMaxFramePayload) {
		m_invalid = true;
		m_buffer.clear();
		m_start = 0;
		return Status::invalid;
	}
	if (available < kFrameHeaderBytes + size) return Status::need_more;
	type = m_buffer[m_start + 4];
	const auto first = m_buffer.begin() + static_cast<std::ptrdiff_t>(m_start + kFrameHeaderBytes);
	payload.assign(first, first + static_cast<std::ptrdiff_t>(size));
	m_start += kFrameHeaderBytes + size;
	return Status::frame;
}

Bytes encode_discovery(const DiscoveryQuery& query) {
	ByteWriter writer;
	writer.raw(kDiscoveryMagic);
	writer.u8(kDiscoveryQueryKind);
	writer.u8(query.major);
	writer.raw(query.nonce);
	return writer.take();
}

Bytes encode_discovery(const DiscoveryAnnounce& announce) {
	ByteWriter writer;
	writer.raw(kDiscoveryMagic);
	writer.u8(kDiscoveryAnnounceKind);
	writer.u8(announce.major);
	writer.raw(announce.nonce);
	writer.raw(announce.main_id.view());
	writer.u16(announce.tcp_port);
	writer.u8(announce.flags);
	const std::string_view name = std::string_view(announce.name).substr(0, kMaxNameBytes);
	writer.u16(static_cast<std::uint16_t>(name.size()));
	writer.text(name);
	return writer.take();
}

namespace {

bool read_discovery_head(ByteReader& reader, std::uint8_t kind, std::uint8_t& major, DiscoveryNonce& nonce) {
	std::uint8_t magic[4] = {};
	std::uint8_t found_kind = 0;
	if (!reader.fill(magic) || std::memcmp(magic, kDiscoveryMagic, sizeof(magic)) != 0) return false;
	if (!reader.u8(found_kind) || found_kind != kind) return false;
	return reader.u8(major) && reader.fill(nonce);
}

}

std::optional<DiscoveryQuery> decode_discovery_query(ByteView datagram) {
	ByteReader reader(datagram);
	DiscoveryQuery query;
	if (!read_discovery_head(reader, kDiscoveryQueryKind, query.major, query.nonce) || !reader.at_end()) return std::nullopt;
	return query;
}

std::optional<DiscoveryAnnounce> decode_discovery_announce(ByteView datagram) {
	ByteReader reader(datagram);
	DiscoveryAnnounce announce;
	if (!read_discovery_head(reader, kDiscoveryAnnounceKind, announce.major, announce.nonce)) return std::nullopt;
	if (!reader.fill(announce.main_id.bytes) || !reader.u16(announce.tcp_port) || !reader.u8(announce.flags) || !get_name(reader, announce.name) || !reader.at_end()) return std::nullopt;
	if (announce.main_id.is_zero() || announce.tcp_port == 0) return std::nullopt;
	return announce;
}

}
