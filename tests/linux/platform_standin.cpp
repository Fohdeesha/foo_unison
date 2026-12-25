#include "host/platform_win.h"

#include <sys/random.h>

#include <cctype>
#include <cstring>

namespace unison {

namespace {

const std::uint32_t kRound[64] = {
	0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
	0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
	0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
	0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
};

std::uint32_t turn(std::uint32_t value, int by) {
	return (value >> by) | (value << (32 - by));
}

class Sha256 : public Hasher {
public:
	void update(ByteView data) override {
		for (const std::uint8_t byte : data) {
			m_block[m_used++] = byte;
			++m_total;
			if (m_used == 64) take_block();
		}
	}

	Digest finish() override {
		const std::uint64_t bits = m_total * 8;
		const std::uint8_t one = 0x80;
		const std::uint8_t zero = 0;
		update(ByteView(&one, 1));
		while (m_used != 56) update(ByteView(&zero, 1));
		std::uint8_t length[8];
		for (int i = 0; i < 8; ++i) length[i] = static_cast<std::uint8_t>(bits >> (56 - 8 * i));
		update(ByteView(length, 8));
		Digest digest;
		for (int i = 0; i < 32; ++i) digest[static_cast<std::size_t>(i)] = static_cast<std::uint8_t>(m_state[i / 4] >> (24 - 8 * (i % 4)));
		return digest;
	}

private:
	void take_block() {
		std::uint32_t w[64];
		for (int i = 0; i < 16; ++i) w[i] = (std::uint32_t{m_block[i * 4]} << 24) | (std::uint32_t{m_block[i * 4 + 1]} << 16) | (std::uint32_t{m_block[i * 4 + 2]} << 8) | m_block[i * 4 + 3];
		for (int i = 16; i < 64; ++i) w[i] = w[i - 16] + (turn(w[i - 15], 7) ^ turn(w[i - 15], 18) ^ (w[i - 15] >> 3)) + w[i - 7] + (turn(w[i - 2], 17) ^ turn(w[i - 2], 19) ^ (w[i - 2] >> 10));
		std::uint32_t s[8];
		std::memcpy(s, m_state, sizeof(s));
		for (int i = 0; i < 64; ++i) {
			const std::uint32_t a = s[7] + (turn(s[4], 6) ^ turn(s[4], 11) ^ turn(s[4], 25)) + ((s[4] & s[5]) ^ (~s[4] & s[6])) + kRound[i] + w[i];
			const std::uint32_t b = (turn(s[0], 2) ^ turn(s[0], 13) ^ turn(s[0], 22)) + ((s[0] & s[1]) ^ (s[0] & s[2]) ^ (s[1] & s[2]));
			for (int k = 7; k > 0; --k) s[k] = s[k - 1];
			s[4] += a;
			s[0] = a + b;
		}
		for (int i = 0; i < 8; ++i) m_state[i] += s[i];
		m_used = 0;
	}

	std::uint32_t m_state[8] = {0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19};
	std::uint8_t m_block[64] = {};
	int m_used = 0;
	std::uint64_t m_total = 0;
};

class Standin : public Platform {
public:
	std::unique_ptr<Hasher> sha256() override { return std::make_unique<Sha256>(); }

	Digest hmac_sha256(ByteView key, ByteView data) override {
		std::uint8_t block[64] = {};
		if (key.size() > 64) {
			Sha256 whole;
			whole.update(key);
			const Digest shorter = whole.finish();
			std::memcpy(block, shorter.data(), shorter.size());
		} else if (!key.empty()) {
			std::memcpy(block, key.data(), key.size());
		}
		std::uint8_t inner[64];
		std::uint8_t outer[64];
		for (int i = 0; i < 64; ++i) {
			inner[i] = block[i] ^ 0x36;
			outer[i] = block[i] ^ 0x5c;
		}
		Sha256 first;
		first.update(ByteView(inner, 64));
		first.update(data);
		const Digest middle = first.finish();
		Sha256 second;
		second.update(ByteView(outer, 64));
		second.update(ByteView(middle.data(), middle.size()));
		return second.finish();
	}

	void random(std::span<std::uint8_t> out) override {
		std::size_t done = 0;
		while (done < out.size()) {
			const ssize_t got = getrandom(out.data() + done, out.size() - done, 0);
			if (got > 0) done += static_cast<std::size_t>(got);
		}
	}

	std::string fold_case(std::string_view text) override {
		std::string folded(text);
		std::uint8_t before = 0;
		for (char& c : folded) {
			const std::uint8_t byte = static_cast<std::uint8_t>(c);
			const bool plain = c >= 'A' && c <= 'Z';
			const bool latin = before == 0xc3 && byte >= 0x80 && byte <= 0x9e && byte != 0x97;
			if (plain || latin) c = static_cast<char>(byte + 0x20);
			before = byte;
		}
		return folded;
	}
};

}

Platform& windows_platform() {
	static Standin instance;
	return instance;
}

}
