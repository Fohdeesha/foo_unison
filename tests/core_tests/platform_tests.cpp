#include "test.h"

#include "core/platform.h"
#include "host/platform_win.h"
#include "support.h"

#include <algorithm>

using namespace unison;

namespace {

Digest digest_of(std::string_view text) {
	const auto hasher = windows_platform().sha256();
	hasher->update(as_bytes(text));
	return hasher->finish();
}

Bytes prefix16(const Digest& digest) {
	return Bytes(digest.begin(), digest.begin() + 16);
}

}

TEST(platform_sha256_known_answers) {
	CHECK_EQ(to_hex(digest_of("")), std::string("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"));
	CHECK_EQ(to_hex(digest_of("abc")), std::string("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"));
	CHECK_EQ(to_hex(digest_of("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq")), std::string("248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"));
}

TEST(platform_sha256_in_pieces_equals_in_one) {
	support::Random random(7);
	const Bytes data = random.bytes(100000);
	const auto whole = windows_platform().sha256();
	whole->update(data);
	const Digest expected = whole->finish();
	const auto pieces = windows_platform().sha256();
	std::size_t offset = 0;
	while (offset < data.size()) {
		const std::size_t count = (std::min)(data.size() - offset, static_cast<std::size_t>(random.below(5000)));
		pieces->update(ByteView(data.data() + offset, count));
		offset += count;
	}
	CHECK(pieces->finish() == expected);
}

TEST(platform_hmac_known_answers) {
	Platform& platform = windows_platform();
	const Bytes key1(20, 0x0b);
	CHECK_EQ(to_hex(platform.hmac_sha256(key1, as_bytes("Hi There"))), std::string("b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7"));
	CHECK_EQ(to_hex(platform.hmac_sha256(as_bytes("Jefe"), as_bytes("what do ya want for nothing?"))), std::string("5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"));
	const Bytes key3(131, 0xaa);
	CHECK_EQ(to_hex(platform.hmac_sha256(key3, as_bytes("Test Using Larger Than Block-Size Key - Hash Key First"))), std::string("60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54"));
	CHECK_EQ(to_hex(platform.hmac_sha256(ByteView(), ByteView())), std::string("b613679a0814d9ec772f95d778c35fc5ff1697c493715653c6c712144292c5ad"));
}

TEST(platform_random_fills_and_differs) {
	Platform& platform = windows_platform();
	Bytes a(64, 0);
	Bytes b(64, 0);
	platform.random(a);
	platform.random(b);
	CHECK(a != b);
	CHECK(a != Bytes(64, 0));
	const Id first = random_id(platform);
	const Id second = random_id(platform);
	CHECK(first != second);
	CHECK(!first.is_zero());
	platform.random(std::span<std::uint8_t>());
}

TEST(platform_fold_case) {
	Platform& platform = windows_platform();
	CHECK_EQ(platform.fold_case("SeLeCtIoN 12 (x)"), std::string("selection 12 (x)"));
	CHECK_EQ(platform.fold_case("\xC3\x9C\xC3\x91\xC3\x8F"), std::string("\xC3\xBC\xC3\xB1\xC3\xAF"));
	CHECK_EQ(platform.fold_case("\xE6\xB5\x8B\xE8\xAF\x95"), std::string("\xE6\xB5\x8B\xE8\xAF\x95"));
	CHECK_EQ(platform.fold_case(""), std::string());
	CHECK_EQ(platform.fold_case("Library Viewer Selection"), platform.fold_case("LIBRARY viewer SELECTION"));
}

TEST(content_hash_is_sixteen_bytes_of_sha256_over_length_path_subsong) {
	Platform& platform = windows_platform();
	const std::vector<Entry> none;
	const ContentHash empty = content_hash(platform, none);
	CHECK(Bytes(empty.bytes.begin(), empty.bytes.end()) == prefix16(digest_of("")));

	const std::vector<Entry> two = {{"file://a", 0}, {"file://b.cue", 7}};
	ByteWriter writer;
	for (const Entry& entry : two) {
		writer.varint(entry.path.size());
		writer.text(entry.path);
		writer.u32(entry.subsong);
	}
	const auto hasher = platform.sha256();
	hasher->update(writer.bytes());
	const ContentHash hash = content_hash(platform, two);
	CHECK(Bytes(hash.bytes.begin(), hash.bytes.end()) == prefix16(hasher->finish()));
}

TEST(content_hash_tells_playlists_apart) {
	Platform& platform = windows_platform();
	const std::vector<Entry> base = {{"file://ab", 0}, {"file://c", 0}};
	const ContentHash reference = content_hash(platform, base);
	CHECK(content_hash(platform, base) == reference);
	CHECK(content_hash(platform, std::vector<Entry>{{"file://c", 0}, {"file://ab", 0}}) != reference);
	CHECK(content_hash(platform, std::vector<Entry>{{"file://ab", 1}, {"file://c", 0}}) != reference);
	CHECK(content_hash(platform, std::vector<Entry>{{"file://a", 0}, {"bfile://c", 0}}) != reference);
	CHECK(content_hash(platform, std::vector<Entry>{{"file://ab", 0}}) != reference);
	CHECK(content_hash(platform, std::vector<Entry>{{"file://ab", 0}, {"file://c", 0}, {"file://c", 0}}) != reference);
	CHECK(content_hash(platform, std::vector<Entry>{{"FILE://ab", 0}, {"file://c", 0}}) != reference);
}

TEST(content_hash_of_a_large_playlist_matches_a_second_pass) {
	Platform& platform = windows_platform();
	const auto entries = support::sample_entries(20000, 3);
	const ContentHash first = content_hash(platform, entries);
	auto changed = entries;
	changed[19999].subsong ^= 1;
	CHECK(content_hash(platform, entries) == first);
	CHECK(content_hash(platform, changed) != first);
}

TEST(key_proofs_depend_on_every_input_and_on_the_direction) {
	Platform& platform = windows_platform();
	Nonce main_nonce{};
	Nonce follower_nonce{};
	main_nonce.fill(1);
	follower_nonce.fill(2);
	const Id follower = support::id_of(3);
	const Id main = support::id_of(4);
	const Proof f = follower_proof(platform, "key", main_nonce, follower_nonce, follower, main);
	const Proof m = main_proof(platform, "key", main_nonce, follower_nonce, follower, main);
	CHECK(f != m);
	CHECK(f == follower_proof(platform, "key", main_nonce, follower_nonce, follower, main));
	CHECK(f != follower_proof(platform, "kez", main_nonce, follower_nonce, follower, main));
	CHECK(f != follower_proof(platform, "", main_nonce, follower_nonce, follower, main));
	CHECK(f != follower_proof(platform, "key", follower_nonce, main_nonce, follower, main));
	CHECK(f != follower_proof(platform, "key", main_nonce, follower_nonce, main, follower));
	Nonce other = follower_nonce;
	other[15] ^= 1;
	CHECK(f != follower_proof(platform, "key", main_nonce, other, follower, main));
	CHECK(m != main_proof(platform, "key", main_nonce, other, follower, main));
	CHECK(m != main_proof(platform, "other", main_nonce, follower_nonce, follower, main));
}

TEST(constant_time_compare) {
	const Bytes a = {1, 2, 3};
	const Bytes b = {1, 2, 3};
	const Bytes c = {1, 2, 4};
	const Bytes d = {1, 2};
	CHECK(equal_in_constant_time(a, b));
	CHECK(!equal_in_constant_time(a, c));
	CHECK(!equal_in_constant_time(a, d));
	CHECK(equal_in_constant_time(ByteView(), ByteView()));
}

TEST(hex_text_round_trip) {
	const Id id = support::id_of(0xAB);
	CHECK_EQ(to_hex(id.view()), std::string("abababababababababababababababab"));
	Id back;
	CHECK(from_hex("000102030405060708090A0b0c0d0e0f", back.bytes));
	CHECK_EQ(back.bytes[10], 10);
	CHECK(!from_hex("00", back.bytes));
	CHECK(!from_hex("zz0102030405060708090a0b0c0d0e0f", back.bytes));
}
