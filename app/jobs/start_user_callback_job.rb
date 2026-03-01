class StartUserCallbackJob < ApplicationJob
  queue_as :default

  CALLBACK_STATES = %w[AWAITING_USER DONE FAILED].freeze

  def perform(task_id, purpose: nil)
    task = Task.find(task_id)
    return unless CALLBACK_STATES.include?(task.state)

    assistant_id = Vapi::Settings.callback_assistant_id
    if assistant_id.blank?
      Rails.logger.warn("[start_user_callback] skipped task_id=#{task.id} reason=missing_callback_assistant_id")
      return
    end

    task.with_lock do
      task.reload
      fingerprint = callback_fingerprint(task, purpose)
      last_fingerprint = task.context.to_h.dig("last_user_callback", "fingerprint")
      if last_fingerprint == fingerprint
        Rails.logger.info("[start_user_callback] skipped task_id=#{task.id} reason=duplicate fingerprint=#{fingerprint}")
        return
      end

      payload = {
        "assistantId" => assistant_id,
        "assistantOverrides" => { "variableValues" => build_variable_values(task, purpose) },
        "type" => "webCall",
        "metadata" => {
          "task_id" => task.id,
          "mode" => "callback",
          "direction" => "outbound",
          "callback_purpose" => callback_purpose(task, purpose)
        }
      }
      add_pstn_fields_if_available(payload, task)

      response = Vapi::Client.new.create_call(payload)
      persist_callback_metadata(task, response, purpose, fingerprint)
      Rails.logger.info("[start_user_callback] task_id=#{task.id} response_call_id=#{response['id']} purpose=#{callback_purpose(task, purpose)}")
    end
  end

  private

  def callback_purpose(task, explicit_purpose)
    explicit_purpose.presence || case task.state
                                when "AWAITING_USER" then "user_input_required"
                                when "DONE" then "final_update_success"
                                when "FAILED" then "final_update_failure"
                                else "callback"
                                end
  end

  def callback_fingerprint(task, explicit_purpose)
    # Idempotency key for callback attempts within the same task state.
    # If any user-visible intent changes (purpose/question/reason/subtype), this
    # changes and allows one fresh callback attempt.
    [
      callback_purpose(task, explicit_purpose),
      task.state,
      task.reason,
      task.subtype,
      task.pending_user_question.to_s.strip
    ].join("|")
  end

  def build_variable_values(task, explicit_purpose)
    context = task.context.to_h
    {
      "customerName" => [context["first_name"], context["last_name"]].compact.join(" ").presence || "customer",
      "taskState" => task.state,
      "taskType" => task.task_type.to_s,
      "callbackPurpose" => callback_purpose(task, explicit_purpose),
      "pendingUserQuestion" => task.pending_user_question.to_s,
      "taskReason" => task.reason.to_s,
      "taskSubtype" => task.subtype.to_s,
      "outcomeSummary" => context.dig("last_negotiation_outcome", "outcome_summary").to_s
    }
  end

  def add_pstn_fields_if_available(payload, task)
    phone_number_id = Vapi::Settings.phone_number_id
    user_number = extract_user_number(task.context.to_h)
    return if phone_number_id.blank? || user_number.blank?

    payload.delete("type")
    payload["phoneNumberId"] = phone_number_id
    payload["customer"] = { "number" => user_number.to_s }
  end

  def extract_user_number(context)
    context["user_contact"] ||
      context["user_phone"] ||
      context["customer_phone"] ||
      context["phone_number"] ||
      context["caller_number"]
  end

  def persist_callback_metadata(task, response, explicit_purpose, fingerprint)
    context = task.context.to_h.deep_dup
    context["last_user_callback"] = {
      "provider" => "vapi",
      "provider_call_id" => response["id"],
      "purpose" => callback_purpose(task, explicit_purpose),
      "state" => task.state,
      "reason" => task.reason,
      "subtype" => task.subtype,
      "fingerprint" => fingerprint,
      "started_at" => Time.current.utc.iso8601
    }
    task.update!(context: context, last_activity_at: Time.current)
  end
end
