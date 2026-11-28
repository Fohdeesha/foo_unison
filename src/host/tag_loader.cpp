#include "host/pch.h"

#include "host/log.h"
#include "host/tag_loader.h"

namespace unison::tag_loader {

namespace {

constexpr std::size_t kBatch = 500;
constexpr std::size_t kLongestQueue = 500000;

struct State {
	bool started = false;
	bool batch_running = false;
	unsigned generation = 0;
	metadb_handle_list queue;
	std::shared_ptr<abort_callback_impl> abort;
};

State& state() {
	static State instance;
	return instance;
}

void next_batch();

void batch_done(unsigned generation) {
	State& s = state();
	if (generation != s.generation) return;
	s.batch_running = false;
	next_batch();
}

void next_batch() {
	State& s = state();
	while (s.started && !s.batch_running && s.queue.get_count() > 0) {
		const std::size_t count = (std::min)(kBatch, static_cast<std::size_t>(s.queue.get_count()));
		metadb_handle_list batch;
		for (std::size_t i = 0; i < count; ++i) batch.add_item(s.queue[i]);
		s.queue.remove_from_idx(0, count);
		if (batch.get_count() == 0) continue;
		const unsigned generation = s.generation;
		auto done = fb2k::makeCompletionNotify([generation](unsigned) { batch_done(generation); });
		const t_uint32 flags = metadb_io_v2::op_flag_no_errors | metadb_io_v2::op_flag_background | metadb_io_v2::op_flag_delay_ui;
		auto task = metadb_io_v4::get()->spawn_load_info(batch, metadb_io::load_info_default, flags, done);
		if (task.is_empty()) continue;
		s.batch_running = true;
		task->on_init(core_api::get_main_window());
		const std::shared_ptr<abort_callback_impl> abort = s.abort;
		try {
			fb2k::splitTask([task, abort] {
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
		} catch (...) {
			s.batch_running = false;
			s.queue.remove_all();
			log::line("tags of new tracks are not read in the background: the reading could not be started");
			return;
		}
		log::detail("reading tags of " + std::to_string(batch.get_count()) + " new tracks, " + std::to_string(s.queue.get_count()) + " more waiting");
	}
}

}

void start() {
	State& s = state();
	if (s.started) return;
	s.started = true;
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

namespace {

bool readable_here(const char* path) {
	return pfc::strcmp_partial(path, "file://") == 0 || pfc::strcmp_partial(path, "unpack://") == 0;
}

}

void add(metadb_handle_list_cref handles) {
	State& s = state();
	if (!s.started) return;
	if (s.queue.get_count() + handles.get_count() > kLongestQueue) return;
	for (std::size_t i = 0; i < handles.get_count(); ++i) {
		if (readable_here(handles[i]->get_path())) s.queue.add_item(handles[i]);
	}
	next_batch();
}

std::size_t waiting() {
	return state().queue.get_count();
}

}
