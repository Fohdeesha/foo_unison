#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>

#include "core/messages.h"
#include "core/session.h"
#include "host/platform_win.h"

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <memory>
#include <optional>
#include <string>
#include <vector>

using namespace unison;

namespace {

std::uint64_t now_ms() {
	return GetTickCount64();
}

std::string escape(const std::string& text) {
	std::string result;
	for (char c : text) {
		switch (c) {
		case '\\': result += "\\\\"; break;
		case '\t': result += "\\t"; break;
		case '\n': result += "\\n"; break;
		case '\r': result += "\\r"; break;
		default: result += c;
		}
	}
	return result;
}

bool resolve(const char* host, const char* port, sockaddr_in& address) {
	address = {};
	address.sin_family = AF_INET;
	address.sin_port = htons(static_cast<u_short>(std::atoi(port)));
	return inet_pton(AF_INET, host, &address.sin_addr) == 1;
}

SOCKET open_tcp(const sockaddr_in& address) {
	const SOCKET s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
	if (s == INVALID_SOCKET) return s;
	if (connect(s, reinterpret_cast<const sockaddr*>(&address), sizeof(address)) != 0) {
		closesocket(s);
		return INVALID_SOCKET;
	}
	return s;
}

bool send_all(SOCKET s, ByteView data) {
	std::size_t offset = 0;
	while (offset < data.size()) {
		const int sent = send(s, reinterpret_cast<const char*>(data.data() + offset), static_cast<int>((std::min)(data.size() - offset, std::size_t{65536})), 0);
		if (sent <= 0) return false;
		offset += static_cast<std::size_t>(sent);
	}
	return true;
}

int wait_readable(SOCKET s, int timeout_ms) {
	fd_set set;
	FD_ZERO(&set);
	FD_SET(s, &set);
	timeval timeout;
	timeout.tv_sec = timeout_ms / 1000;
	timeout.tv_usec = (timeout_ms % 1000) * 1000;
	return select(0, &set, nullptr, nullptr, &timeout);
}

struct Wire {
	SOCKET socket = INVALID_SOCKET;
	FollowerSession session;
	std::vector<FollowerEvent> events;
	std::uint64_t bytes_in = 0;
	std::uint64_t bytes_out = 0;
	bool closed_by_peer = false;

	Wire(SOCKET s, const std::string& key, std::optional<Id> expected)
		: socket(s), session(windows_platform(), Identity{random_id(windows_platform()), "Unison test client", key}, expected, now_ms()) {}

	~Wire() {
		if (socket != INVALID_SOCKET) closesocket(socket);
	}

	bool flush() {
		const ByteView out = session.output();
		if (out.empty()) return true;
		const Bytes copy(out.begin(), out.end());
		session.consumed(copy.size());
		bytes_out += copy.size();
		return send_all(socket, copy);
	}

	bool pump(int timeout_ms) {
		session.tick(now_ms());
		if (!flush()) return false;
		const int ready = wait_readable(socket, timeout_ms);
		if (ready < 0) return false;
		if (ready > 0) {
			char buffer[65536];
			const int received = recv(socket, buffer, sizeof(buffer), 0);
			if (received <= 0) {
				closed_by_peer = true;
				return false;
			}
			bytes_in += static_cast<std::uint64_t>(received);
			session.receive(ByteView(reinterpret_cast<const std::uint8_t*>(buffer), static_cast<std::size_t>(received)), now_ms());
		}
		for (auto& event : session.take_events()) events.push_back(std::move(event));
		return flush() && !session.closed();
	}

	template <typename T>
	bool wait_for(int timeout_ms, T& out) {
		const std::uint64_t deadline = now_ms() + static_cast<std::uint64_t>(timeout_ms);
		for (;;) {
			for (std::size_t i = 0; i < events.size(); ++i) {
				if (T* found = std::get_if<T>(&events[i])) {
					out = std::move(*found);
					events.erase(events.begin() + static_cast<std::ptrdiff_t>(i));
					return true;
				}
			}
			if (now_ms() >= deadline) return false;
			if (!pump(200)) {
				for (std::size_t i = 0; i < events.size(); ++i) {
					if (T* found = std::get_if<T>(&events[i])) {
						out = std::move(*found);
						events.erase(events.begin() + static_cast<std::ptrdiff_t>(i));
						return true;
					}
				}
				return false;
			}
		}
	}

	template <typename A, typename B>
	int take_either(A& a, B& b) {
		for (std::size_t i = 0; i < events.size(); ++i) {
			if (A* found = std::get_if<A>(&events[i])) {
				a = std::move(*found);
				events.erase(events.begin() + static_cast<std::ptrdiff_t>(i));
				return 1;
			}
			if (B* found = std::get_if<B>(&events[i])) {
				b = std::move(*found);
				events.erase(events.begin() + static_cast<std::ptrdiff_t>(i));
				return 2;
			}
		}
		return 0;
	}

	template <typename A, typename B>
	int wait_for_either(int timeout_ms, A& a, B& b) {
		const std::uint64_t deadline = now_ms() + static_cast<std::uint64_t>(timeout_ms);
		for (;;) {
			const int taken = take_either(a, b);
			if (taken != 0) return taken;
			if (now_ms() >= deadline) return 0;
			if (!pump(200)) return take_either(a, b);
		}
	}

	std::string close_text() const {
		for (const auto& event : events) {
			if (const auto* closed = std::get_if<SessionClosed>(&event)) return std::string(describe(closed->reason)) + (closed->detail.empty() ? "" : " (" + closed->detail + ")");
		}
		return closed_by_peer ? "the connection was closed by the other side" : "no answer in time";
	}
};

int discover(int argc, char** argv) {
	if (argc < 4) return 2;
	const int port = std::atoi(argv[2]);
	const int wait = std::atoi(argv[3]);
	const SOCKET s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
	const BOOL on = TRUE;
	setsockopt(s, SOL_SOCKET, SO_BROADCAST, reinterpret_cast<const char*>(&on), sizeof(on));
	DiscoveryQuery query;
	windows_platform().random(query.nonce);
	const Bytes datagram = encode_discovery(query);
	for (int i = 4; i < argc || i == 4; ++i) {
		sockaddr_in to = {};
		to.sin_family = AF_INET;
		to.sin_port = htons(static_cast<u_short>(port));
		inet_pton(AF_INET, i < argc ? argv[i] : "255.255.255.255", &to.sin_addr);
		const int sent = sendto(s, reinterpret_cast<const char*>(datagram.data()), static_cast<int>(datagram.size()), 0, reinterpret_cast<const sockaddr*>(&to), sizeof(to));
		std::printf("Q\t%s\t%d\n", i < argc ? argv[i] : "255.255.255.255", sent);
	}
	const std::uint64_t deadline = now_ms() + static_cast<std::uint64_t>(wait);
	int answers = 0;
	while (now_ms() < deadline) {
		if (wait_readable(s, 100) <= 0) continue;
		std::uint8_t buffer[2048];
		sockaddr_in from = {};
		int size = sizeof(from);
		const int received = recvfrom(s, reinterpret_cast<char*>(buffer), sizeof(buffer), 0, reinterpret_cast<sockaddr*>(&from), &size);
		if (received <= 0) continue;
		const auto announce = decode_discovery_announce(ByteView(buffer, static_cast<std::size_t>(received)));
		char ip[64] = {};
		inet_ntop(AF_INET, &from.sin_addr, ip, sizeof(ip));
		if (!announce) {
			std::printf("X\t%s\t%d bytes that are not an announcement\n", ip, received);
			continue;
		}
		const bool echoed = announce->nonce == query.nonce;
		std::printf("A\t%s\t%u\t%s\t%u\t%s\t%s\n", ip, announce->tcp_port, to_hex(announce->main_id.view()).c_str(), announce->flags, echoed ? "nonce-ok" : "nonce-wrong", escape(announce->name).c_str());
		++answers;
	}
	closesocket(s);
	std::printf("answers\t%d\n", answers);
	return 0;
}

int fetch(int argc, char** argv) {
	if (argc < 5) return 2;
	sockaddr_in address;
	if (!resolve(argv[2], argv[3], address)) return 2;
	const std::string key = argc > 5 ? argv[5] : "";
	const std::uint64_t started = now_ms();
	Wire wire(open_tcp(address), key, std::nullopt);
	if (wire.socket == INVALID_SOCKET) {
		std::printf("result\tno connection\n");
		return 3;
	}
	Established established;
	if (!wire.wait_for(12000, established)) {
		std::printf("result\trefused\t%s\n", wire.close_text().c_str());
		return 4;
	}
	std::printf("main\t%s\t%s\tkey-required=%d\n", to_hex(established.main_id.view()).c_str(), escape(established.main_name).c_str(), established.key_required ? 1 : 0);
	ManifestReceived manifest;
	if (!wire.wait_for(30000, manifest)) {
		std::printf("result\tno playlist list\t%s\n", wire.close_text().c_str());
		return 5;
	}
	const std::uint64_t listed = now_ms();
	std::ofstream out(argv[4], std::ios::binary | std::ios::trunc);
	out << "M\t" << manifest.manifest.generation << "\t" << manifest.manifest.entries.size() << "\n";
	std::size_t index = 0;
	std::size_t total = 0;
	std::uint64_t slowest = 0;
	for (const ManifestEntry& entry : manifest.manifest.entries) {
		const std::uint64_t asked = now_ms();
		if (!wire.session.request(entry.id, now_ms())) {
			std::printf("result\tcould not ask\n");
			return 6;
		}
		PlaylistReceived received;
		PlaylistGone gone;
		const int answer = wire.wait_for_either(60000, received, gone);
		if (answer == 2) {
			out << "G\t" << index++ << "\t" << escape(entry.name) << "\n";
			continue;
		}
		if (answer != 1) {
			std::printf("result\tplaylist did not arrive\t%s\n", wire.close_text().c_str());
			return 7;
		}
		slowest = (std::max)(slowest, now_ms() - asked);
		out << "P\t" << index++ << "\t" << escape(entry.name) << "\t" << received.entries.size() << "\t" << to_hex(entry.id.view()) << "\t" << to_hex(received.hash.view()) << "\t" << (received.hash == entry.hash ? "as-listed" : "newer") << "\n";
		for (const Entry& item : received.entries) out << "E\t" << item.subsong << "\t" << escape(item.path) << "\n";
		total += received.entries.size();
	}
	wire.session.say_bye();
	wire.flush();
	std::printf("result\tok\tplaylists=%zu\tentries=%zu\tbytes_in=%llu\tgreeting_and_list_ms=%llu\tall_ms=%llu\tslowest_playlist_ms=%llu\n", manifest.manifest.entries.size(), total, wire.bytes_in, listed - started, now_ms() - started, slowest);
	return 0;
}

int watch(int argc, char** argv) {
	if (argc < 5) return 2;
	sockaddr_in address;
	if (!resolve(argv[2], argv[3], address)) return 2;
	const int seconds = std::atoi(argv[4]);
	const std::string key = argc > 5 ? argv[5] : "";
	Wire wire(open_tcp(address), key, std::nullopt);
	if (wire.socket == INVALID_SOCKET) {
		std::printf("result\tno connection\n");
		return 3;
	}
	const std::uint64_t started = now_ms();
	std::uint64_t in_after_start = 0;
	std::uint64_t out_after_start = 0;
	bool settled = false;
	int manifests = 0;
	while (now_ms() - started < static_cast<std::uint64_t>(seconds) * 1000) {
		if (!wire.pump(250)) break;
		for (auto& event : wire.events) {
			if (const auto* manifest = std::get_if<ManifestReceived>(&event)) {
				++manifests;
				std::printf("manifest\t%llu\t%llu\t%zu\n", now_ms() - started, manifest->manifest.generation, manifest->manifest.entries.size());
				std::fflush(stdout);
			}
		}
		wire.events.clear();
		if (!settled && now_ms() - started > 3000) {
			settled = true;
			in_after_start = wire.bytes_in;
			out_after_start = wire.bytes_out;
		}
	}
	std::printf("result\t%s\tmanifests=%d\tidle_bytes_in=%llu\tidle_bytes_out=%llu\tseconds=%llu\n", wire.session.closed() || wire.closed_by_peer ? wire.close_text().c_str() : "still connected", manifests, wire.bytes_in - in_after_start, wire.bytes_out - out_after_start, (now_ms() - started) / 1000);
	return 0;
}

int abuse(int argc, char** argv) {
	if (argc < 5) return 2;
	sockaddr_in address;
	if (!resolve(argv[2], argv[3], address)) return 2;
	const std::string kind = argv[4];
	const SOCKET s = open_tcp(address);
	if (s == INVALID_SOCKET) {
		std::printf("result\tno connection\n");
		return 3;
	}
	const std::uint64_t started = now_ms();
	Bytes payload;
	if (kind == "garbage") {
		payload.resize(65536);
		windows_platform().random(payload);
	} else if (kind == "oversized") {
		payload = {0xFF, 0xFF, 0xFF, 0x7F, 2};
	} else if (kind == "unknown-type") {
		payload = {0, 0, 0, 0, 200};
	} else if (kind == "early-get") {
		encode_frame(Get{random_id(windows_platform())}, payload);
	} else if (kind == "wrong-version") {
		Hello hello;
		hello.major = 9;
		hello.follower_id = random_id(windows_platform());
		encode_frame(hello, payload);
	} else if (kind == "half-hello") {
		Hello hello;
		hello.follower_id = random_id(windows_platform());
		encode_frame(hello, payload);
		payload.resize(payload.size() / 2);
	} else if (kind == "flood") {
		Hello hello;
		hello.follower_id = random_id(windows_platform());
		encode_frame(hello, payload);
		Bytes pings;
		for (int i = 0; i < 5000; ++i) encode_frame(Ping{static_cast<std::uint64_t>(i)}, pings);
		send_all(s, payload);
		bool refused = false;
		std::uint64_t sent = 0;
		for (int round = 0; round < 400 && !refused; ++round) {
			refused = !send_all(s, pings);
			sent += pings.size();
		}
		std::printf("result\tflood\tsent=%llu\tserver_stopped_taking=%d\tafter_ms=%llu\n", sent, refused ? 1 : 0, now_ms() - started);
		closesocket(s);
		return 0;
	} else if (kind != "silent") {
		closesocket(s);
		return 2;
	}
	if (!payload.empty()) send_all(s, payload);
	std::uint64_t got = 0;
	bool closed = false;
	Bytes reply;
	while (now_ms() - started < 40000 && !closed) {
		if (wait_readable(s, 250) <= 0) continue;
		char buffer[4096];
		const int received = recv(s, buffer, sizeof(buffer), 0);
		if (received <= 0) {
			closed = true;
		} else {
			got += static_cast<std::uint64_t>(received);
			reply.insert(reply.end(), buffer, buffer + received);
		}
	}
	std::string answers;
	FrameReader reader;
	reader.feed(reply);
	std::uint8_t type = 0;
	Bytes frame;
	while (reader.next(type, frame) == FrameReader::Status::frame) {
		answers += (answers.empty() ? "" : ",") + std::to_string(type);
		if (type == static_cast<std::uint8_t>(MessageType::refused) && frame.size() == 1) answers += ":" + std::to_string(frame[0]);
	}
	std::printf("result\t%s\tclosed_by_server=%d\tafter_ms=%llu\tbytes_back=%llu\tframes_back=%s\n", kind.c_str(), closed ? 1 : 0, now_ms() - started, got, answers.c_str());
	closesocket(s);
	return 0;
}

int stall(int argc, char** argv) {
	if (argc < 5) return 2;
	sockaddr_in address;
	if (!resolve(argv[2], argv[3], address)) return 2;
	const int seconds = std::atoi(argv[4]);
	const std::string key = argc > 5 ? argv[5] : "";
	Wire wire(open_tcp(address), key, std::nullopt);
	if (wire.socket == INVALID_SOCKET) {
		std::printf("result\tno connection\n");
		return 3;
	}
	ManifestReceived manifest;
	if (!wire.wait_for(15000, manifest)) {
		std::printf("result\tno playlist list\t%s\n", wire.close_text().c_str());
		return 5;
	}
	const ManifestEntry* biggest = nullptr;
	for (const ManifestEntry& entry : manifest.manifest.entries) {
		if (!biggest || entry.entry_count > biggest->entry_count) biggest = &entry;
	}
	if (!biggest || !wire.session.request(biggest->id, now_ms()) || !wire.flush()) {
		std::printf("result\tcould not ask\n");
		return 6;
	}
	std::printf("asked\t%s\t%u\n", escape(biggest->name).c_str(), biggest->entry_count);
	std::fflush(stdout);
	Sleep(static_cast<DWORD>(seconds) * 1000);
	std::printf("result\theld\tseconds=%d\n", seconds);
	return 0;
}

int crowd(int argc, char** argv) {
	if (argc < 5) return 2;
	sockaddr_in address;
	if (!resolve(argv[2], argv[3], address)) return 2;
	const int count = std::atoi(argv[4]);
	const std::string key = argc > 5 ? argv[5] : "";
	std::vector<std::unique_ptr<Wire>> wires;
	int accepted = 0;
	for (int i = 0; i < count; ++i) {
		auto wire = std::make_unique<Wire>(open_tcp(address), key, std::nullopt);
		if (wire->socket == INVALID_SOCKET) {
			std::printf("connection\t%d\tno connection\n", i + 1);
			continue;
		}
		Established established;
		if (wire->wait_for(12000, established)) {
			++accepted;
			std::printf("connection\t%d\taccepted\n", i + 1);
		} else {
			std::printf("connection\t%d\t%s\n", i + 1, wire->close_text().c_str());
		}
		wires.push_back(std::move(wire));
		for (auto& other : wires) {
			if (!other->session.closed()) other->pump(0);
		}
	}
	for (int round = 0; round < 10; ++round) {
		for (auto& wire : wires) {
			if (!wire->session.closed()) wire->pump(20);
		}
	}
	int alive = 0;
	for (auto& wire : wires) {
		if (wire->session.established() && !wire->closed_by_peer) ++alive;
	}
	std::printf("result\taccepted=%d\tstill_connected=%d\tof=%d\n", accepted, alive, count);
	return 0;
}

}

int main(int argc, char** argv) {
	WSADATA data;
	if (WSAStartup(MAKEWORD(2, 2), &data) != 0) return 9;
	int result = 2;
	try {
		const std::string mode = argc > 1 ? argv[1] : "";
		if (mode == "discover") result = discover(argc, argv);
		else if (mode == "fetch") result = fetch(argc, argv);
		else if (mode == "watch") result = watch(argc, argv);
		else if (mode == "abuse") result = abuse(argc, argv);
		else if (mode == "crowd") result = crowd(argc, argv);
		else if (mode == "stall") result = stall(argc, argv);
		else std::printf("modes: discover <udp port> <wait ms> [address...] | fetch <ip> <port> <file> [key] | watch <ip> <port> <seconds> [key] | abuse <ip> <port> <kind> | crowd <ip> <port> <count> [key] | stall <ip> <port> <seconds> [key]\n");
	} catch (const std::exception& error) {
		std::printf("result\tfailed\t%s\n", error.what());
		result = 8;
	}
	WSACleanup();
	return result;
}
