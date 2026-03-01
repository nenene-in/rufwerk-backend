class ScheduleNegotiationAttemptJob < ApplicationJob
  queue_as :default

  def perform(task_id)
    task = Task.find(task_id)
    return unless task.negotiating?
    return if task.next_attempt_at.blank?
    return if task.next_attempt_at > Time.current

    task.update!(next_attempt_at: nil)
    StartNegotiationCallJob.perform_later(task.id)
  end
end
