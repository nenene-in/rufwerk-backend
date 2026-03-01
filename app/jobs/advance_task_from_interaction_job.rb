class AdvanceTaskFromInteractionJob < ApplicationJob
  queue_as :default

  RETRY_RULES = {
    "voicemail" => { max_attempts: 3, interval: 15.minutes },
    "busy" => { max_attempts: 5, interval: 5.minutes },
    "no_answer" => { max_attempts: 3, interval: 30.minutes },
    "callback_scheduled" => { max_attempts: 3, interval: 30.minutes }
  }.freeze

  def perform(interaction_id)
    interaction = Interaction.find(interaction_id)
    task = resolve_task(interaction)
    outcome = TaskPolicies::OutcomeClassifier.classify(interaction: interaction, task: task)
    previous_last_activity_at = task.last_activity_at

    task.with_lock do
      hydrate_task_metadata(task, interaction, outcome)

      case task.state
      when "INTAKE"
        advance_from_intake(task, outcome)
      when "NEGOTIATING"
        advance_from_negotiating(task, interaction, outcome)
      when "AWAITING_USER"
        advance_from_awaiting_user(task, interaction, previous_last_activity_at)
      else
        task.update!(last_activity_at: interaction.ended_at || Time.current)
      end
    end
  end

  private

  def resolve_task(interaction)
    return interaction.task if interaction.task.present?

    raw = interaction.raw.is_a?(Hash) ? interaction.raw : {}
    raw_task_id = raw["task_id"] || raw.dig("call", "metadata", "task_id") || raw.dig(:call, :metadata, :task_id)
    task = raw_task_id.present? ? Task.find_by(id: raw_task_id) : nil
    task ||= Task.create!(state: "INTAKE", context: {}, pending_fields: [], last_activity_at: interaction.ended_at || Time.current)

    interaction.update!(task_id: task.id)
    task
  end

  def hydrate_task_metadata(task, interaction, outcome)
    context = task.context.is_a?(Hash) ? task.context.deep_dup : {}
    context["last_interaction_external_id"] = interaction.external_id
    context["last_interaction_at"] = (interaction.ended_at || Time.current).utc.iso8601
    context["last_transcript_excerpt"] = interaction.transcript_text.to_s.truncate(500)

    task.task_type ||= outcome[:task_type]
    task.context = context
    task.last_activity_at = interaction.ended_at || Time.current
  end

  def advance_from_intake(task, outcome)
    if outcome[:kind] == :task_impossible
      transition_failed(task, "task_impossible")
      return
    end

    missing_fields = TaskPolicies::Completeness.missing_fields(task)
    if missing_fields.empty?
      transition_negotiating(task)
    else
      transition_awaiting_user(
        task,
        reason: "missing_intake_info",
        pending_fields: missing_fields,
        question: "I still need: #{missing_fields.join(', ')}."
      )
    end
  end

  def advance_from_negotiating(task, interaction, outcome)
    case outcome[:kind]
    when :success
      transition_done(task, "success")
    when :decision_required
      transition_awaiting_user(task, reason: "decision_required", question: "Please choose one of the offered options.")
    when :institution_needs_info
      transition_awaiting_user(task, reason: "institution_needs_info", question: "The institution needs additional details from you.")
    when :consent_refused
      transition_awaiting_user(task, reason: "consent_check", question: "The institution refused AI handling. Do you want me to try again?")
    when :institution_closed
      transition_failed(task, "institution_closed")
    when :task_impossible
      transition_failed(task, "task_impossible")
    when :voicemail
      schedule_retry_or_pause(task, "voicemail")
    when :busy
      schedule_retry_or_pause(task, "busy")
    when :no_answer
      schedule_retry_or_pause(task, "no_answer")
    when :callback_scheduled
      schedule_retry_or_pause(task, "callback_scheduled")
    else
      if interaction.direction.to_s == "inbound"
        missing_fields = TaskPolicies::Completeness.missing_fields(task)
        if missing_fields.empty?
          transition_negotiating(task)
        else
          transition_awaiting_user(
            task,
            reason: "missing_intake_info",
            pending_fields: missing_fields,
            question: "I still need: #{missing_fields.join(', ')}."
          )
        end
      else
        transition_awaiting_user(task, reason: "decision_required", question: "I need your guidance before I can continue.")
      end
    end
  end

  def advance_from_awaiting_user(task, interaction, previous_last_activity_at)
    if previous_last_activity_at.present? && previous_last_activity_at < 48.hours.ago
      transition_failed(task, "user_abandoned")
      return
    end

    return unless interaction.direction.to_s == "inbound"

    missing_fields = TaskPolicies::Completeness.missing_fields(task)
    if missing_fields.empty?
      transition_negotiating(task)
    else
      transition_awaiting_user(
        task,
        reason: "missing_intake_info",
        pending_fields: missing_fields,
        question: "I still need: #{missing_fields.join(', ')}."
      )
    end
  end

  def schedule_retry_or_pause(task, policy_name)
    config = RETRY_RULES.fetch(policy_name)
    next_attempt = Time.current + config[:interval]
    attempts = task.retry_count + 1

    if attempts <= config[:max_attempts]
      task.update!(
        state: "NEGOTIATING",
        reason: nil,
        subtype: nil,
        retry_policy: policy_name,
        retry_count: attempts,
        next_attempt_at: next_attempt,
        pending_user_question: nil,
        pending_fields: []
      )
      ScheduleNegotiationAttemptJob.set(wait_until: next_attempt).perform_later(task.id)
    else
      transition_awaiting_user(
        task,
        reason: "decision_required",
        question: "I could not reach the institution after multiple attempts. Would you like me to keep trying?"
      )
    end
  end

  def transition_negotiating(task)
    task.update!(
      state: "NEGOTIATING",
      reason: nil,
      subtype: nil,
      pending_user_question: nil,
      pending_fields: [],
      retry_policy: nil,
      next_attempt_at: nil
    )
    StartNegotiationCallJob.perform_later(task.id)
  end

  def transition_awaiting_user(task, reason:, question:, pending_fields: [])
    task.update!(
      state: "AWAITING_USER",
      reason: reason,
      subtype: nil,
      pending_user_question: question,
      pending_fields: pending_fields,
      next_attempt_at: nil,
      retry_policy: nil
    )
  end

  def transition_done(task, subtype)
    task.update!(
      state: "DONE",
      reason: nil,
      subtype: subtype,
      pending_user_question: nil,
      pending_fields: [],
      next_attempt_at: nil,
      retry_policy: nil
    )
  end

  def transition_failed(task, subtype)
    task.update!(
      state: "FAILED",
      reason: nil,
      subtype: subtype,
      pending_user_question: nil,
      pending_fields: [],
      next_attempt_at: nil,
      retry_policy: nil
    )
  end
end
