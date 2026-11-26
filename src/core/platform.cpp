#include "core/platform.h"

namespace unison {

ContentHash content_hash(Platform& platform, std::span<const Entry> entries) {
	const auto hasher = platform.sha256();
	Bytes scratch;
	scratch.reserve(4096);
	for (const Entry& entry : entries) {
		ByteWriter writer(scratch);
		writer.varint(entry.path.size());
		writer.text(entry.path);
		writer.u32(entry.subsong);
		if (scratch.size() >= 3072) {
			hasher->update(scratch);
			scratch.clear();
		}
	}
	if (!scratch.empty()) hasher->update(scratch);
	const Digest digest = hasher->finish();
	ContentHash result;
	for (std::size_t i = 0; i < result.bytes.size(); ++i) result.bytes[i] = digest[i];
	return result;
}

Id random_id(Platform& platform) {
	Id id;
	do {
		platform.random(id.bytes);
	} while (id.is_zero());
	return id;
}

bool equal_in_constant_time(ByteView a, ByteView b) {
	if (a.size() != b.size()) return false;
	std::uint8_t difference = 0;
	for (std::size_t i = 0; i < a.size(); ++i) difference |= static_cast<std::uint8_t>(a[i] ^ b[i]);
	return difference == 0;
}

namespace {

Proof proof(Platform& platform, std::string_view key, char label, const Nonce& first, const Nonce& second, const Id& third, const Id& fourth) {
	ByteWriter writer;
	writer.u8(static_cast<std::uint8_t>(label));
	writer.raw(first);
	writer.raw(second);
	writer.raw(third.view());
	writer.raw(fourth.view());
	return platform.hmac_sha256(as_bytes(key), writer.bytes());
}

}

Proof follower_proof(Platform& platform, std::string_view key, const Nonce& main_nonce, const Nonce& follower_nonce, const Id& follower_id, const Id& main_id) {
	return proof(platform, key, 'F', main_nonce, follower_nonce, follower_id, main_id);
}

Proof main_proof(Platform& platform, std::string_view key, const Nonce& main_nonce, const Nonce& follower_nonce, const Id& follower_id, const Id& main_id) {
	return proof(platform, key, 'M', follower_nonce, main_nonce, main_id, follower_id);
}

}
