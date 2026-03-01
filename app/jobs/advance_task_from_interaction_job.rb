class AdvanceTaskFromInteractionJob < ApplicationJob
  queue_as :default

  RETRY_RULES = {
    "voicemail"          => { max_attempts: 3, interval: 15.minutes },
    "busy"               => { max_attempts: 5, interval: 5.minutes },
    "no_answer"          => { max_attempts: 3, interval: 30.minutes },
    "callback_scheduled" => { max_attempts: 3, interval: 30.minutes }
  }.freeze

  # Fields from the intake structured output that are written into task.context.
  INTAKE_FIELDS = %w[
    first_name last_name city institution_selection_method
    institution_name institution_contact institution_search_criteria
    task_summary desired_outcome booking_service_type booking_item
    preferred_slots is_existing_customer confirmation_preference
    property_address issue_description issue_duration prior_contact_attempts
    desired_resolution additional_context
  ].freeze

  def perform(interaction_id)
    interaction = Interaction.find(interaction_id)
    task = resolve_task(interaction)
    structured = interaction.structured_output.is_a?(Hash) ? interaction.structured_output : {}
    previous_last_activity_at = task.last_activity_at

    task.with_lock do
      hydrate_task_metadata(task, interaction, structured)

      case task.state
      when "INTAKE"
        advance_from_intake(task, structured)
      when "NEGOTIATING"
        advance_from_negotiating(task, interaction, structured)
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

  def hydrate_task_metadata(task, interaction, structured)
    context = task.context.is_a?(Hash) ? task.context.deep_dup : {}
    raw = interaction.raw.is_a?(Hash) ? interaction.raw : {}
    context["last_interaction_external_id"] = interaction.external_id
    context["last_interaction_at"] = (interaction.ended_at || Time.current).utc.iso8601
    context["last_transcript_excerpt"] = interaction.transcript_text.to_s.truncate(500)

    if intake_interaction?(interaction)
      INTAKE_FIELDS.each do |field|
        value = structured[field]
        context[field] = value if value.present?
      end

      # Prefer the caller's customer number from Vapi payload for user callbacks.
      caller_number = first_present(
        raw.dig("message", "customer_number"),
        raw.dig("call", "customer_number"),
        raw.dig("message", "phone_number"),
        raw.dig("call", "phone_number")
      )
      context["caller_number"] = caller_number if caller_number.present?
    end

    if negotiation_interaction?(interaction) && structured["outcome"].present?
      context["last_negotiation_outcome"] = structured.slice(
        "outcome", "outcome_summary", "agreed_details", "consent_to_ai_given",
        "institution_sentiment", "escalation_required", "escalation_level",
        "institution_asked_for_missing_info", "missing_info_description",
        "next_steps_for_customer", "callback_scheduled_at"
      )
    end

    task.task_type ||= structured["task_type"]
    task.context = context
    task.last_activity_at = interaction.ended_at || Time.current
  end

  def advance_from_intake(task, structured)
    context = task.context.is_a?(Hash) ? task.context : {}

    # TODO(hackathon): replace this guard with a real recommendation step that
    # uses institution_search_criteria and then hydrates institution details.
    # Until then, recommendation_needed is treated as "user must provide
    # concrete institution details before negotiation can start".
    if context["institution_selection_method"] == "recommendation_needed"
      transition_awaiting_user(
        task,
        reason: "missing_intake_info",
        pending_fields: %w[institution_name institution_contact],
        question: "Institution search is not yet available. Please provide the institution name and contact number."
      )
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

  def advance_from_negotiating(task, interaction, structured)
    case negotiation_outcome(structured)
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
      transition_awaiting_user(task, reason: "decision_required", question: "I need your guidance before I can continue.")
    end
  end

  def advance_from_awaiting_user(task, interaction, previous_last_activity_at)
    if previous_last_activity_at.present? && previous_last_activity_at < 48.hours.ago
      transition_failed(task, "user_abandoned")
      return
    end

    return unless intake_interaction?(interaction)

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

  # Maps the structured output `outcome` string to a symbol used by the state machine.
  def negotiation_outcome(structured)
    case structured["outcome"]
    when "success"            then :success
    when "partial"            then :decision_required
    when "voicemail"          then :voicemail
    when "busy"               then :busy
    when "no_answer"          then :no_answer
    when "callback_scheduled" then :callback_scheduled
    when "consent_refused"    then :consent_refused
    when "institution_closed" then :institution_closed
    when "failed"             then :task_impossible
    else                           :uncertain
    end
  end

  def intake_interaction?(interaction)
    interaction.direction.to_s == "inbound"
  end

  def negotiation_interaction?(interaction)
    interaction.mode.to_s == "negotiator" || interaction.direction.to_s == "outbound"
  end

  def first_present(*values)
    values.find(&:present?)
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
    StartUserCallbackJob.perform_later(task.id, purpose: "user_input_required")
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
    StartUserCallbackJob.perform_later(task.id, purpose: "final_update_success")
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
    return if subtype == "user_abandoned"

    StartUserCallbackJob.perform_later(task.id, purpose: "final_update_failure")
  end
end
