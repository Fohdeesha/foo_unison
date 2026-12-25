#include "host/pch.h"

#include "host/log.h"
#include "host/runtime.h"
#include "host/settings.h"
#include "host/tag_loader.h"

namespace unison::tag_loader {

namespace {

constexpr std::size_t kBatch = 500;
constexpr std::size_t kLongestQueue = 500000;

struct State {
	bool started = false;
	bool batch_running = false;
	bool some_unread = false;
	unsigned generation = 0;
	metadb_handle_list queue;
	std::shared_ptr<abort_callback_impl> abort;
};

State& state() {
	static State instance;
	return instance;
}

bool readable_here(const char* path) {
	return pfc::strcmp_partial(path, "file://") == 0 || pfc::strcmp_partial(path, "unpack://") == 0;
}

bool any_read(const metadb_handle_list& batch) {
	for (std::size_t i = 0; i < batch.get_count(); ++i) {
		if (batch[i]->is_info_loaded()) return true;
	}
	return false;
}

void next_batch();

void batch_done(unsigned generation, bool read) {
	State& s = state();
	if (generation != s.generation) return;
	s.batch_running = false;
	s.some_unread = s.some_unread || !read;
	next_batch();
}

void run_batch(const metadb_handle_list& batch) {
	State& s = state();
	const t_uint32 flags = metadb_io_v2::op_flag_no_errors | metadb_io_v2::op_flag_background | metadb_io_v2::op_flag_delay_ui;
	auto done = fb2k::makeCompletionNotify([batch, generation = s.generation](unsigned) { batch_done(generation, any_read(batch)); });
	auto task = metadb_io_v4::get()->spawn_load_info(batch, metadb_io::load_info_default, flags, done);
	if (task.is_empty()) return;
	s.batch_running = true;
	task->on_init(core_api::get_main_window());
	runtime::in_background([task, abort = s.abort] {
		bool aborted = false;
		try {
			threaded_process_status status;
			task->run(status, *abort);
		} catch (...) {
			aborted = true;
		}
		fb2k::inMainThread([task, aborted] {
			try {
				task->on_done(core_api::get_main_window(), aborted);
			} catch (...) {
			}
		});
	});
}

void next_batch() {
	State& s = state();
	while (s.started && !s.batch_running && s.queue.get_count() > 0) {
		const std::size_t count = (std::min)(kBatch, static_cast<std::size_t>(s.queue.get_count()));
		metadb_handle_list batch;
		for (std::size_t i = 0; i < count; ++i) batch.add_item(s.queue[i]);
		s.queue.remove_from_idx(0, count);
		log::detail("reading tags of " + std::to_string(count) + " new tracks, " + std::to_string(s.queue.get_count()) + " more waiting");
		try {
			run_batch(batch);
		} catch (...) {
			s.batch_running = false;
			s.queue.remove_all();
			log::line("tags of new tracks are not read in the background: the reading could not be started");
			return;
		}
	}
	if (s.started && !s.batch_running && !s.some_unread) settings::set_tags_waiting(false);
}

}

void start() {
	State& s = state();
	if (s.started) return;
	s.started = true;
	s.some_unread = false;
	s.abort = std::make_shared<abort_callback_impl>();
}

void stop() {
	State& s = state();
	if (!s.started) return;
	s.started = false;
	++s.generation;
	s.batch_running = false;
	s.queue.remove_all();
	if (s.abort) s.abort->abort();
	s.abort.reset();
}

void add(metadb_handle_list_cref handles) {
	State& s = state();
	if (!s.started) return;
	std::size_t left_out = 0;
	for (std::size_t i = 0; i < handles.get_count(); ++i) {
		if (!readable_here(handles[i]->get_path())) continue;
		if (s.queue.get_count() < kLongestQueue) s.queue.add_item(handles[i]);
		else ++left_out;
	}
	if (left_out > 0) log::line("the tags of " + std::to_string(left_out) + " new tracks are not read in the background, because " + std::to_string(kLongestQueue) + " are waiting already; they are read when played");
	if (s.queue.get_count() > 0) settings::set_tags_waiting(true);
	next_batch();
}

}
