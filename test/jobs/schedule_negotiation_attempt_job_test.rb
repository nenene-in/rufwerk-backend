require "test_helper"

class ScheduleNegotiationAttemptJobTest < ActiveJob::TestCase
  setup do
    clear_enqueued_jobs
  end

  test "enqueues start call when task is negotiating and due" do
    task = Task.create!(
      state: "NEGOTIATING",
      context: {},
      pending_fields: [],
      next_attempt_at: 1.minute.ago
    )

    assert_enqueued_with(job: StartNegotiationCallJob, args: [task.id]) do
      ScheduleNegotiationAttemptJob.perform_now(task.id)
    end

    assert_nil task.reload.next_attempt_at
  end

  test "does nothing when next attempt is in the future" do
    task = Task.create!(
      state: "NEGOTIATING",
      context: {},
      pending_fields: [],
      next_attempt_at: 10.minutes.from_now
    )

    ScheduleNegotiationAttemptJob.perform_now(task.id)

    assert_no_enqueued_jobs
    assert task.reload.next_attempt_at.present?
  end
end
