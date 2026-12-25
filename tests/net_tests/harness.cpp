#include "harness.h"

#include "host/platform_win.h"
#include "test.h"

#include <process.h>

#include <algorithm>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>

using namespace unison;
using namespace unison::net;

namespace harness {

namespace {

std::atomic<std::uint64_t> g_deadline{0};
std::atomic<const char*> g_name{""};
std::atomic<int> g_violations{0};

unsigned __stdcall watchdog(void*) {
	for (;;) {
		Sleep(100);
		const std::uint64_t deadline = g_deadline.load();
		if (deadline == 0 || GetTickCount64() <= deadline) continue;
		std::printf("FAIL %s did not finish in time: it is stuck, the test program is being ended\n", g_name.load());
		std::fflush(stdout);
		TerminateProcess(GetCurrentProcess(), 3);
	}
}

void start_watchdog() {
	static const std::uintptr_t thread = _beginthreadex(nullptr, 0, &watchdog, nullptr, 0, nullptr);
	(void)thread;
}

std::uint32_t slower() {
	static const std::uint32_t times = [] {
		char* given = nullptr;
		std::size_t length = 0;
		std::uint32_t read = 1;
		if (_dupenv_s(&given, &length, "UNISON_SLOWER") == 0 && given) read = std::strtoul(given, nullptr, 10);
		std::free(given);
		return std::clamp(read, std::uint32_t{1}, std::uint32_t{100});
	}();
	return times;
}

void use_sockets() {
	static const int started = [] {
		WSADATA data;
		return WSAStartup(MAKEWORD(2, 2), &data);
	}();
	(void)started;
}

bool allowed(const std::shared_ptr<bool>& retired, const MainQueue& queue) {
	if (*retired) {
		violation();
		return false;
	}
	if (!queue.on_main()) {
		violation();
		return false;
	}
	return true;
}

}

std::uint64_t now() {
	return GetTickCount64();
}

std::uint32_t stretched(std::uint32_t limit) {
	return limit * slower();
}

void note(const char* format, ...) {
	va_list arguments;
	va_start(arguments, format);
	std::printf("    note: ");
	std::vprintf(format, arguments);
	std::printf("\n");
	va_end(arguments);
	std::fflush(stdout);
}

DWORD handle_count() {
	DWORD count = 0;
	GetProcessHandleCount(GetCurrentProcess(), &count);
	return count;
}

void violation() {
	++g_violations;
}

int violations() {
	return g_violations.load();
}

Limit::Limit(const char* name, unsigned seconds) {
	g_violations = 0;
	g_name = name;
	g_deadline = GetTickCount64() + std::uint64_t{stretched(seconds)} * 1000;
	start_watchdog();
}

Limit::~Limit() {
	g_deadline = 0;
	const int seen = g_violations.load();
	if (seen != 0) ::test::fail(g_name.load(), 0, std::to_string(seen) + " callback(s) ran on the wrong thread or after their object was destroyed");
}

struct MainQueue::State {
	Lock lock;
	std::vector<Task> tasks;
	HANDLE event = CreateEventW(nullptr, FALSE, FALSE, nullptr);

	~State() {
		if (event) CloseHandle(event);
	}
};

MainQueue::MainQueue() : m_state(std::make_shared<State>()), m_thread(GetCurrentThreadId()) {}

Poster MainQueue::poster() const {
	return [state = m_state](Task task) {
		{
			Hold hold(state->lock);
			state->tasks.push_back(std::move(task));
		}
		SetEvent(state->event);
	};
}

std::size_t MainQueue::pump() {
	std::vector<Task> tasks;
	{
		Hold hold(m_state->lock);
		tasks.swap(m_state->tasks);
	}
	for (Task& task : tasks) {
		if (task) task();
		task = nullptr;
	}
	return tasks.size();
}

bool MainQueue::pump_to(std::uint64_t deadline, const std::function<bool()>& done) {
	for (;;) {
		pump();
		if (done()) return true;
		const std::uint64_t time = now();
		if (time >= deadline) return false;
		WaitForSingleObject(m_state->event, static_cast<DWORD>((std::min)(deadline - time, std::uint64_t{20})));
	}
}

bool MainQueue::pump_until(const std::function<bool()>& done, std::uint64_t timeout_ms) {
	return pump_to(now() + timeout_ms * slower(), done);
}

void MainQueue::pump_for(std::uint64_t ms) {
	pump_to(now() + ms, [] { return false; });
}

bool MainQueue::wait_for_waiting(std::size_t count, std::uint64_t timeout_ms) const {
	const std::uint64_t deadline = now() + timeout_ms * slower();
	for (;;) {
		{
			Hold hold(m_state->lock);
			if (m_state->tasks.size() >= count) return true;
		}
		if (now() >= deadline) return false;
		Sleep(1);
	}
}

Bench::Bench() : reactor(queue.poster()) {
	std::string error;
	started = reactor.start(error);
}

Station::Station(MainQueue& queue_, Reactor& reactor_, ServerConfig config_) : queue(queue_), reactor(reactor_), config(std::move(config_)) {}

Station::~Station() {
	close();
}

bool Station::open(std::uint64_t timeout_ms) {
	close();
	joined.clear();
	left.clear();
	listening_events = 0;
	listening = false;
	error.clear();
	retired = std::make_shared<bool>(false);
	const auto gone = retired;
	ServerEvents events;
	events.listening = [this, gone](bool ok, std::string text, std::uint16_t tcp, std::uint16_t udp) {
		if (!allowed(gone, queue)) return;
		++listening_events;
		listening = ok;
		error = std::move(text);
		tcp_port = tcp;
		udp_port = udp;
		if (ok) {
			config.tcp_port = tcp;
			config.udp_port = udp;
		}
	};
	events.follower_joined = [this, gone](std::uint32_t peer, std::string name, std::string address) {
		if (!allowed(gone, queue)) return;
		joined.push_back({peer, std::move(name), std::move(address)});
		if (on_joined) on_joined();
	};
	events.playlist_wanted = [this, gone](std::uint32_t peer, Id id) {
		if (!allowed(gone, queue)) return;
		++requests;
		if (!answer_requests || !server) return;
		const auto found = playlists.find(id);
		if (found == playlists.end()) server->provide(peer, id, nullptr);
		else server->provide(peer, id, std::make_shared<const PlaylistContent>(PlaylistContent{content_hash(windows_platform(), found->second.entries), found->second.entries}));
	};
	events.peer_left = [this, gone](PeerLeft who) {
		if (!allowed(gone, queue)) return;
		left.push_back(std::move(who));
	};
	server = std::make_unique<Server>(reactor, windows_platform(), config, std::move(events));
	server->open();
	const bool answered = queue.pump_until([this] { return listening_events > 0; }, timeout_ms);
	if (answered && listening && current) server->offer_manifest(current);
	return answered && listening;
}

void Station::close() {
	if (retired) *retired = true;
	server.reset();
}

Id Station::add(const std::string& name, std::vector<Entry> entries) {
	const Id id = random_id(windows_platform());
	playlists[id] = Playlist{name, std::move(entries)};
	return id;
}

void Station::change(const Id& id, std::vector<Entry> entries) {
	playlists[id].entries = std::move(entries);
}

void Station::publish() {
	Manifest manifest;
	manifest.generation = ++generation;
	for (const auto& item : playlists) {
		ManifestEntry entry;
		entry.id = item.first;
		entry.hash = content_hash(windows_platform(), item.second.entries);
		entry.entry_count = static_cast<std::uint32_t>(item.second.entries.size());
		entry.name = item.second.name;
		ever_published.insert(entry.hash);
		published_as[entry.id].insert(entry.hash);
		manifest.entries.push_back(std::move(entry));
	}
	current = std::make_shared<const Manifest>(std::move(manifest));
	if (server) server->offer_manifest(current);
}

std::size_t Station::followers_left() const {
	return static_cast<std::size_t>(std::count_if(left.begin(), left.end(), [](const PeerLeft& who) { return who.was_follower; }));
}

std::size_t Station::followers_now() const {
	return joined.size() - followers_left();
}

Follower::Follower(MainQueue& queue_, Reactor& reactor_, ClientConfig config) : queue(queue_), reactor(reactor_), retired(std::make_shared<bool>(false)) {
	const auto dead = retired;
	ClientEvents events;
	events.established = [this, dead](Id id, std::string name) {
		if (!allowed(dead, queue)) return;
		++established;
		main_id = id;
		main_name = std::move(name);
		order += 'E';
		if (on_established) on_established();
	};
	events.manifest = [this, dead](Manifest manifest) {
		if (!allowed(dead, queue)) return;
		manifests.push_back(std::move(manifest));
		order += 'M';
	};
	events.playlist = [this, dead](Id id, ContentHash hash, std::vector<Entry> entries) {
		if (!allowed(dead, queue)) return;
		order += 'P';
		++received;
		Got got{id, hash, std::move(entries)};
		if (on_playlist) on_playlist(got);
		if (keep) playlists.push_back(std::move(got));
	};
	events.gone = [this, dead](Id id) {
		if (!allowed(dead, queue)) return;
		gone.push_back(id);
		order += 'G';
	};
	events.ended = [this, dead](ClientEnded how) {
		if (!allowed(dead, queue)) return;
		ended.push_back(std::move(how));
		order += 'X';
	};
	client = std::make_unique<Client>(reactor, windows_platform(), std::move(config), std::move(events));
}

Follower::~Follower() {
	destroy();
}

void Follower::connect(std::uint16_t port, std::optional<Id> expected) {
	order += 'c';
	client->connect(loopback(port), expected);
}

void Follower::connect_to(const char* text, std::uint16_t port) {
	sockaddr_in where = {};
	where.sin_family = AF_INET;
	where.sin_port = htons(port);
	inet_pton(AF_INET, text, &where.sin_addr);
	order += 'c';
	client->connect(where, std::nullopt);
}

void Follower::disconnect() {
	order += 'd';
	client->disconnect();
}

bool Follower::order_is_sane() const {
	enum class State { idle, connecting, up };
	State state = State::idle;
	for (char step : order) {
		switch (step) {
		case 'c': state = State::connecting; break;
		case 'd': state = State::idle; break;
		case 'E':
			if (state != State::connecting) return false;
			state = State::up;
			break;
		case 'M':
		case 'P':
		case 'G':
			if (state != State::up) return false;
			break;
		case 'X':
			if (state == State::idle) return false;
			state = State::idle;
			break;
		default: return false;
		}
	}
	return true;
}

void Follower::destroy() {
	*retired = true;
	client.reset();
}

const Got* Follower::find(const Id& id) const {
	for (auto got = playlists.rbegin(); got != playlists.rend(); ++got) {
		if (got->id == id) return &*got;
	}
	return nullptr;
}

void warm_up() {
	Bench bench;
	Station station(bench.queue, bench.reactor, server_config());
	station.add("Warm", {{"file://warm", 0}});
	station.publish();
	CHECK(station.open());
	Follower follower(bench.queue, bench.reactor, client_config("Warm"));
	follower.connect(station.tcp_port);
	CHECK(bench.queue.pump_until([&] { return !follower.manifests.empty(); }, 5000));
	Finder finder(bench.reactor, windows_platform());
	finder.query(station.udp_port, [](std::vector<FoundMain>, std::string) {}, 200, {"127.0.0.1"});
	bench.queue.pump_for(400);
	CHECK(bench.reactor.stop(stretched(3000)));
}

sockaddr_in loopback(std::uint16_t port) {
	sockaddr_in address = {};
	address.sin_family = AF_INET;
	address.sin_port = htons(port);
	address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
	return address;
}

void start_sockets() {
	use_sockets();
}

std::uint16_t closed_tcp_port() {
	use_sockets();
	const SOCKET probe = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
	sockaddr_in address = loopback(0);
	bind(probe, reinterpret_cast<const sockaddr*>(&address), sizeof(address));
	int size = sizeof(address);
	getsockname(probe, reinterpret_cast<sockaddr*>(&address), &size);
	closesocket(probe);
	return ntohs(address.sin_port);
}

SOCKET raw_connect(std::uint16_t port) {
	return raw_connect_from(port, nullptr);
}

SOCKET raw_connect_from(std::uint16_t port, const char* source) {
	use_sockets();
	const SOCKET made = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
	if (made == INVALID_SOCKET) return made;
	if (source) {
		sockaddr_in local = {};
		local.sin_family = AF_INET;
		if (inet_pton(AF_INET, source, &local.sin_addr) != 1 || bind(made, reinterpret_cast<const sockaddr*>(&local), sizeof(local)) != 0) {
			closesocket(made);
			return INVALID_SOCKET;
		}
	}
	const sockaddr_in address = loopback(port);
	if (connect(made, reinterpret_cast<const sockaddr*>(&address), sizeof(address)) != 0) {
		closesocket(made);
		return INVALID_SOCKET;
	}
	const BOOL on = TRUE;
	setsockopt(made, IPPROTO_TCP, TCP_NODELAY, reinterpret_cast<const char*>(&on), sizeof(on));
	return made;
}

void raw_abort(SOCKET socket) {
	linger hard = {};
	hard.l_onoff = 1;
	hard.l_linger = 0;
	setsockopt(socket, SOL_SOCKET, SO_LINGER, reinterpret_cast<const char*>(&hard), sizeof(hard));
	closesocket(socket);
}

bool raw_send(SOCKET socket, ByteView data) {
	std::size_t offset = 0;
	while (offset < data.size()) {
		const int sent = send(socket, reinterpret_cast<const char*>(data.data() + offset), static_cast<int>((std::min)(data.size() - offset, std::size_t{65536})), 0);
		if (sent <= 0) return false;
		offset += static_cast<std::size_t>(sent);
	}
	return true;
}

int raw_read(SOCKET socket, Bytes& into, int timeout_ms) {
	fd_set set;
	FD_ZERO(&set);
	FD_SET(socket, &set);
	timeval timeout;
	timeout.tv_sec = timeout_ms / 1000;
	timeout.tv_usec = (timeout_ms % 1000) * 1000;
	const int ready = select(0, &set, nullptr, nullptr, &timeout);
	if (ready == 0) return -1;
	if (ready < 0) return -2;
	char buffer[65536];
	const int received = recv(socket, buffer, sizeof(buffer), 0);
	if (received < 0) return -2;
	into.insert(into.end(), buffer, buffer + received);
	return received;
}

bool raw_closed_within(SOCKET socket, int timeout_ms, Bytes& received) {
	const std::uint64_t deadline = now() + stretched(static_cast<std::uint32_t>(timeout_ms));
	while (now() < deadline) {
		const int result = raw_read(socket, received, 50);
		if (result == 0 || result == -2) return true;
	}
	return false;
}

RawFollower::RawFollower(std::uint16_t port, const std::string& key, const char* source, std::optional<Id> id)
	: socket(raw_connect_from(port, source)), session(windows_platform(), Identity{id ? *id : random_id(windows_platform()), "Raw follower", key}, std::nullopt, now()) {}

RawFollower::~RawFollower() {
	if (socket != INVALID_SOCKET) closesocket(socket);
}

bool RawFollower::flush() {
	const ByteView out = session.output();
	if (out.empty()) return true;
	const Bytes copy(out.begin(), out.end());
	session.consumed(copy.size());
	return raw_send(socket, copy);
}

bool RawFollower::pump(int timeout_ms) {
	if (socket == INVALID_SOCKET) return false;
	session.tick(now());
	if (!flush()) return false;
	Bytes data;
	const int result = raw_read(socket, data, timeout_ms);
	if (result == 0 || result == -2) {
		closed_by_peer = true;
		return false;
	}
	if (result > 0) session.receive(data, now());
	for (auto& event : session.take_events()) events.push_back(std::move(event));
	return flush() && !session.closed();
}

bool RawFollower::establish(int timeout_ms) {
	const std::uint64_t deadline = now() + stretched(static_cast<std::uint32_t>(timeout_ms));
	while (now() < deadline) {
		if (session.established()) return true;
		if (!pump(50)) return session.established();
	}
	return session.established();
}

void RawFollower::drain(int ms) {
	const std::uint64_t deadline = now() + static_cast<std::uint64_t>(ms);
	while (now() < deadline && pump(50)) {
	}
}

ClientConfig client_config(const std::string& name, const std::string& key) {
	ClientConfig config;
	config.identity = Identity{random_id(windows_platform()), name, key};
	return config;
}

ServerConfig server_config(const std::string& key) {
	ServerConfig config;
	config.tcp_port = 0;
	config.udp_port = 0;
	config.identity = Identity{random_id(windows_platform()), "Main under test", key};
	config.connections_per_address = 64;
	config.pause_after_wrong_key = false;
	return config;
}

}
