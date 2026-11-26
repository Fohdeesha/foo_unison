#pragma once

#include "core/bytes.h"
#include "core/model.h"

#include <array>
#include <memory>
#include <span>
#include <string>
#include <string_view>

namespace unison {

using Digest = std::array<std::uint8_t, 32>;

class Hasher {
public:
	virtual ~Hasher() = default;
	virtual void update(ByteView data) = 0;
	virtual Digest finish() = 0;
};

class Platform {
public:
	virtual ~Platform() = default;
	virtual std::unique_ptr<Hasher> sha256() = 0;
	virtual Digest hmac_sha256(ByteView key, ByteView data) = 0;
	virtual void random(std::span<std::uint8_t> out) = 0;
	virtual std::string fold_case(std::string_view text) = 0;
};

ContentHash content_hash(Platform& platform, std::span<const Entry> entries);
Id random_id(Platform& platform);
bool equal_in_constant_time(ByteView a, ByteView b);

Proof follower_proof(Platform& platform, std::string_view key, const Nonce& main_nonce, const Nonce& follower_nonce, const Id& follower_id, const Id& main_id);
Proof main_proof(Platform& platform, std::string_view key, const Nonce& main_nonce, const Nonce& follower_nonce, const Id& follower_id, const Id& main_id);

}
