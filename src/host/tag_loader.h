#pragma once

namespace unison::tag_loader {

void start();
void stop();
void add(metadb_handle_list_cref handles);
std::size_t waiting();

}
