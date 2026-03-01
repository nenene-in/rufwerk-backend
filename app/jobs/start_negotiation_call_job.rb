class StartNegotiationCallJob < ApplicationJob
  queue_as :default

  def perform(task_id)
    task = Task.find(task_id)
    return unless task.negotiating?

    assistant_id = ENV["VAPI_NEGOTIATOR_ASSISTANT_ID"].presence || ENV["VAPI_ASSISTANT_ID"].presence
    raise ArgumentError, "missing VAPI_NEGOTIATOR_ASSISTANT_ID" if assistant_id.blank?

    payload = {
      "assistantId" => assistant_id,
      "type" => "webCall",
      "metadata" => {
        "task_id" => task.id,
        "mode" => "negotiator",
        "direction" => "outbound"
      }
    }
    add_pstn_fields_if_available(payload, task)

    response = Vapi::Client.new.create_call(payload)
    update_task_with_call_response(task, response)

    Rails.logger.info("[start_negotiation_call] task_id=#{task.id} response_call_id=#{response['id']}")
  end

  private

  def add_pstn_fields_if_available(payload, task)
    phone_number_id = ENV["VAPI_PHONE_NUMBER_ID"].presence
    institution_contact = task.context.to_h["institution_contact"] || task.context.to_h["institutionContact"]
    return if phone_number_id.blank? || institution_contact.blank?

    payload.delete("type")
    payload["phoneNumberId"] = phone_number_id
    payload["customer"] = { "number" => institution_contact.to_s }
  end

  def update_task_with_call_response(task, response)
    context = task.context.is_a?(Hash) ? task.context.deep_dup : {}
    context["last_outbound_call"] = {
      "provider" => "vapi",
      "provider_call_id" => response["id"],
      "started_at" => Time.current.utc.iso8601
    }

    task.update!(
      context: context,
      last_activity_at: Time.current
    )
  end
end
