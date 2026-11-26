#include "host/platform_win.h"

#include <winsock2.h>
#include <windows.h>
#include <bcrypt.h>

#include <stdexcept>
#include <string>
#include <vector>

namespace unison {

namespace {

bool succeeded(NTSTATUS status) {
	return status >= 0;
}

void require(NTSTATUS status, const char* what) {
	if (!succeeded(status)) throw std::runtime_error(std::string(what) + " failed with status " + std::to_string(static_cast<unsigned long>(status)));
}

class Algorithm {
public:
	explicit Algorithm(ULONG flags) {
		require(BCryptOpenAlgorithmProvider(&m_handle, BCRYPT_SHA256_ALGORITHM, nullptr, flags), "BCryptOpenAlgorithmProvider");
	}
	~Algorithm() {
		if (m_handle) BCryptCloseAlgorithmProvider(m_handle, 0);
	}
	Algorithm(const Algorithm&) = delete;
	Algorithm& operator=(const Algorithm&) = delete;
	BCRYPT_ALG_HANDLE handle() const { return m_handle; }

private:
	BCRYPT_ALG_HANDLE m_handle = nullptr;
};

class WindowsHasher : public Hasher {
public:
	WindowsHasher(BCRYPT_ALG_HANDLE algorithm, const std::uint8_t* key, std::size_t key_size) {
		require(BCryptCreateHash(algorithm, &m_handle, nullptr, 0, const_cast<PUCHAR>(key), static_cast<ULONG>(key_size), 0), "BCryptCreateHash");
	}
	~WindowsHasher() override {
		if (m_handle) BCryptDestroyHash(m_handle);
	}
	WindowsHasher(const WindowsHasher&) = delete;
	WindowsHasher& operator=(const WindowsHasher&) = delete;

	void update(ByteView data) override {
		std::size_t offset = 0;
		while (offset < data.size()) {
			const std::size_t count = data.size() - offset > 0x40000000 ? 0x40000000 : data.size() - offset;
			require(BCryptHashData(m_handle, const_cast<PUCHAR>(data.data() + offset), static_cast<ULONG>(count), 0), "BCryptHashData");
			offset += count;
		}
	}

	Digest finish() override {
		Digest digest{};
		require(BCryptFinishHash(m_handle, digest.data(), static_cast<ULONG>(digest.size()), 0), "BCryptFinishHash");
		return digest;
	}

private:
	BCRYPT_HASH_HANDLE m_handle = nullptr;
};

class WindowsPlatform : public Platform {
public:
	std::unique_ptr<Hasher> sha256() override {
		static const Algorithm algorithm(0);
		return std::make_unique<WindowsHasher>(algorithm.handle(), nullptr, 0);
	}

	Digest hmac_sha256(ByteView key, ByteView data) override {
		static const Algorithm algorithm(BCRYPT_ALG_HANDLE_HMAC_FLAG);
		static const std::uint8_t empty_key[1] = {0};
		WindowsHasher hasher(algorithm.handle(), key.empty() ? empty_key : key.data(), key.size());
		hasher.update(data);
		return hasher.finish();
	}

	void random(std::span<std::uint8_t> out) override {
		if (out.empty()) return;
		require(BCryptGenRandom(nullptr, out.data(), static_cast<ULONG>(out.size()), BCRYPT_USE_SYSTEM_PREFERRED_RNG), "BCryptGenRandom");
	}

	std::string fold_case(std::string_view text) override {
		if (text.empty()) return {};
		const int wide_size = MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), nullptr, 0);
		if (wide_size <= 0) return std::string(text);
		std::wstring wide(static_cast<std::size_t>(wide_size), L'\0');
		MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), wide.data(), wide_size);
		const int folded_size = LCMapStringEx(LOCALE_NAME_INVARIANT, LCMAP_LOWERCASE, wide.data(), wide_size, nullptr, 0, nullptr, nullptr, 0);
		if (folded_size <= 0) return std::string(text);
		std::wstring folded(static_cast<std::size_t>(folded_size), L'\0');
		LCMapStringEx(LOCALE_NAME_INVARIANT, LCMAP_LOWERCASE, wide.data(), wide_size, folded.data(), folded_size, nullptr, nullptr, 0);
		const int narrow_size = WideCharToMultiByte(CP_UTF8, 0, folded.data(), folded_size, nullptr, 0, nullptr, nullptr);
		if (narrow_size <= 0) return std::string(text);
		std::string result(static_cast<std::size_t>(narrow_size), '\0');
		WideCharToMultiByte(CP_UTF8, 0, folded.data(), folded_size, result.data(), narrow_size, nullptr, nullptr);
		return result;
	}
};

}

Platform& windows_platform() {
	static WindowsPlatform platform;
	return platform;
}

}
