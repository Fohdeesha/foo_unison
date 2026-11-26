#include "test.h"

#include "core/autosave_policy.h"

using namespace unison;

namespace {

constexpr std::uint64_t kMinute = 60000;
constexpr std::uint64_t kStart = 1000000;

AutosavePolicy started(bool enabled = true, std::uint32_t delay = 5, std::uint32_t fallback = 60) {
	AutosavePolicy policy;
	policy.configure({enabled, delay, fallback}, kStart);
	return policy;
}

}

TEST(autosave_nothing_is_due_before_it_is_configured) {
	AutosavePolicy policy;
	policy.note_change(kStart);
	CHECK(!policy.save_due(kStart + 1000 * kMinute));
	CHECK(!policy.wait_ms(kStart).has_value());
}

TEST(autosave_off_never_saves_and_needs_no_timer) {
	AutosavePolicy policy = started(false);
	policy.note_change(kStart + 1);
	CHECK(!policy.save_due(kStart + 1000 * kMinute));
	CHECK(!policy.wait_ms(kStart + 1000 * kMinute).has_value());
}

TEST(autosave_saves_the_set_minutes_after_the_first_change) {
	AutosavePolicy policy = started(true, 5, 0);
	CHECK(!policy.wait_ms(kStart).has_value());
	policy.note_change(kStart + 10);
	CHECK(!policy.save_due(kStart + 10 + 5 * kMinute - 1));
	CHECK(policy.save_due(kStart + 10 + 5 * kMinute));
	CHECK_EQ(*policy.wait_ms(kStart + 10), 5 * kMinute);
	CHECK_EQ(*policy.wait_ms(kStart + 10 + 5 * kMinute - 7), std::uint64_t{7});
	CHECK_EQ(*policy.wait_ms(kStart + 10 + 9 * kMinute), std::uint64_t{0});
}

TEST(autosave_later_changes_do_not_push_the_save_back) {
	AutosavePolicy policy = started(true, 5, 0);
	policy.note_change(kStart);
	policy.note_change(kStart + 4 * kMinute);
	policy.note_change(kStart + 5 * kMinute - 1);
	CHECK(policy.save_due(kStart + 5 * kMinute));
}

TEST(autosave_a_save_ends_the_period_and_the_next_change_starts_a_new_one) {
	AutosavePolicy policy = started(true, 5, 0);
	policy.note_change(kStart);
	policy.note_save(true, kStart + 5 * kMinute);
	CHECK(!policy.has_unsaved_change());
	CHECK(!policy.wait_ms(kStart + 5 * kMinute).has_value());
	CHECK(!policy.save_due(kStart + 100 * kMinute));
	policy.note_change(kStart + 7 * kMinute);
	CHECK(!policy.save_due(kStart + 12 * kMinute - 1));
	CHECK(policy.save_due(kStart + 12 * kMinute));
}

TEST(autosave_fallback_saves_without_any_change) {
	AutosavePolicy policy = started(true, 5, 60);
	CHECK_EQ(*policy.wait_ms(kStart), 60 * kMinute);
	CHECK(!policy.save_due(kStart + 60 * kMinute - 1));
	CHECK(policy.save_due(kStart + 60 * kMinute));
	policy.note_save(true, kStart + 60 * kMinute);
	CHECK(!policy.save_due(kStart + 120 * kMinute - 1));
	CHECK(policy.save_due(kStart + 120 * kMinute));
}

TEST(autosave_fallback_counts_from_the_last_save_of_either_kind) {
	AutosavePolicy policy = started(true, 5, 60);
	policy.note_change(kStart + 50 * kMinute);
	CHECK(policy.save_due(kStart + 55 * kMinute));
	policy.note_save(true, kStart + 55 * kMinute);
	CHECK(!policy.save_due(kStart + 60 * kMinute));
	CHECK(!policy.save_due(kStart + 115 * kMinute - 1));
	CHECK(policy.save_due(kStart + 115 * kMinute));
}

TEST(autosave_the_earlier_of_change_and_fallback_wins) {
	AutosavePolicy policy = started(true, 30, 10);
	policy.note_change(kStart + kMinute);
	CHECK_EQ(*policy.wait_ms(kStart + kMinute), 9 * kMinute);
	CHECK(policy.save_due(kStart + 10 * kMinute));
}

TEST(autosave_fallback_zero_is_off) {
	AutosavePolicy policy = started(true, 5, 0);
	CHECK(!policy.save_due(kStart + 10000 * kMinute));
	CHECK(!policy.wait_ms(kStart).has_value());
}

TEST(autosave_a_failed_save_is_retried_after_thirty_seconds) {
	AutosavePolicy policy = started(true, 5, 60);
	policy.note_change(kStart);
	const std::uint64_t failed = kStart + 5 * kMinute;
	policy.note_save(false, failed);
	CHECK(policy.has_unsaved_change());
	CHECK(!policy.save_due(failed));
	CHECK(!policy.save_due(failed + kAutosaveRetryMs - 1));
	CHECK(policy.save_due(failed + kAutosaveRetryMs));
	CHECK_EQ(*policy.wait_ms(failed), kAutosaveRetryMs);
	policy.note_save(false, failed + kAutosaveRetryMs);
	CHECK(!policy.save_due(failed + 2 * kAutosaveRetryMs - 1));
	CHECK(policy.save_due(failed + 2 * kAutosaveRetryMs));
	policy.note_save(true, failed + 2 * kAutosaveRetryMs);
	CHECK(!policy.has_unsaved_change());
	CHECK(!policy.save_due(failed + 2 * kAutosaveRetryMs + 59 * kMinute));
}

TEST(autosave_a_failed_fallback_save_is_retried_too) {
	AutosavePolicy policy = started(true, 5, 60);
	policy.note_save(false, kStart + 60 * kMinute);
	CHECK(!policy.save_due(kStart + 60 * kMinute + 1));
	CHECK(policy.save_due(kStart + 60 * kMinute + kAutosaveRetryMs));
}

TEST(autosave_turning_it_off_cancels_a_pending_retry_and_on_again_resumes) {
	AutosavePolicy policy = started(true, 5, 60);
	policy.note_change(kStart);
	policy.note_save(false, kStart + 5 * kMinute);
	policy.configure({false, 5, 60}, kStart + 6 * kMinute);
	CHECK(!policy.save_due(kStart + 100 * kMinute));
	CHECK(!policy.wait_ms(kStart + 100 * kMinute).has_value());
	policy.configure({true, 5, 60}, kStart + 7 * kMinute);
	CHECK(policy.save_due(kStart + 7 * kMinute));
}

TEST(autosave_a_change_made_while_off_is_saved_once_it_is_on) {
	AutosavePolicy policy = started(false, 5, 0);
	policy.note_change(kStart + kMinute);
	policy.configure({true, 5, 0}, kStart + 30 * kMinute);
	CHECK(policy.save_due(kStart + 30 * kMinute));
}

TEST(autosave_a_new_delay_applies_to_the_running_period) {
	AutosavePolicy policy = started(true, 30, 0);
	policy.note_change(kStart);
	policy.configure({true, 2, 0}, kStart + kMinute);
	CHECK(!policy.save_due(kStart + 2 * kMinute - 1));
	CHECK(policy.save_due(kStart + 2 * kMinute));
	policy.configure({true, 10, 0}, kStart + 3 * kMinute);
	CHECK(!policy.save_due(kStart + 10 * kMinute - 1));
	CHECK(policy.save_due(kStart + 10 * kMinute));
}

TEST(autosave_reconfiguring_does_not_restart_the_fallback_clock) {
	AutosavePolicy policy = started(true, 5, 60);
	policy.configure({true, 6, 60}, kStart + 59 * kMinute);
	CHECK(policy.save_due(kStart + 60 * kMinute));
}

TEST(autosave_settings_are_brought_into_range) {
	CHECK_EQ(sanitized({true, 0, 0}).delay_minutes, kAutosaveMinDelayMinutes);
	CHECK_EQ(sanitized({true, 999999, 999999}).delay_minutes, kAutosaveMaxMinutes);
	CHECK_EQ(sanitized({true, 999999, 999999}).fallback_minutes, kAutosaveMaxMinutes);
	CHECK_EQ(sanitized({true, 5, 0}).fallback_minutes, std::uint32_t{0});
	AutosavePolicy policy = started(true, 0, 0);
	policy.note_change(kStart);
	CHECK(!policy.save_due(kStart + kMinute - 1));
	CHECK(policy.save_due(kStart + kMinute));
	const AutosaveSettings defaults;
	CHECK(defaults.enabled);
	CHECK_EQ(defaults.delay_minutes, std::uint32_t{5});
	CHECK_EQ(defaults.fallback_minutes, std::uint32_t{60});
}

TEST(autosave_a_clock_that_reads_earlier_than_the_change_does_not_wrap) {
	AutosavePolicy policy = started(true, 5, 0);
	policy.note_change(kStart + kMinute);
	CHECK(!policy.save_due(kStart));
	CHECK_EQ(*policy.wait_ms(kStart), 6 * kMinute);
}
