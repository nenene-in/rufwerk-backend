class StartNegotiationCallJob < ApplicationJob
  queue_as :default

  def perform(task_id)
    task = Task.find(task_id)
    return unless task.negotiating?

    assistant_id = Vapi::Settings.negotiator_assistant_id
    raise ArgumentError, "missing VAPI_NEGOTIATOR_ASSISTANT_ID" if assistant_id.blank?

    payload = {
      "assistantId" => assistant_id,
      "assistantOverrides" => { "variableValues" => build_variable_values(task) },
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

  # Assembles the variable values injected into the Negotiator agent's system prompt.
  # The Negotiator prompt uses: customerName, taskType, taskSummary, keyDetails,
  # desiredOutcome, additionalContext, relevantLaw.
  def build_variable_values(task)
    ctx = task.context.is_a?(Hash) ? task.context : {}
    customer_name = [ctx["first_name"], ctx["last_name"]].compact.join(" ").presence || "the customer"

    {
      "customerName"      => customer_name,
      "taskType"          => task.task_type.to_s,
      "taskSummary"       => ctx["task_summary"].to_s,
      "keyDetails"        => build_key_details(task.task_type, ctx),
      "desiredOutcome"    => ctx["desired_outcome"].to_s,
      "additionalContext" => ctx["additional_context"].to_s,
      "relevantLaw"       => relevant_law_for(task.task_type)
    }
  end

  # Assembles a prose summary of task-specific details for the Negotiator to reference.
  def build_key_details(task_type, ctx)
    case task_type.to_s
    when "booking"
      # TODO(hackathon): when recommendation flow exists, include
      # institution_search_criteria-driven recommendation context here.
      parts = []
      parts << "Service: #{ctx['booking_service_type']}" if ctx["booking_service_type"].present?
      parts << "Item: #{ctx['booking_item']}" if ctx["booking_item"].present?
      slots = Array(ctx["preferred_slots"]).select(&:present?)
      parts << "Preferred times: #{slots.join(', ')}" if slots.any?
      parts << "Existing customer." if ctx["is_existing_customer"] == true
      parts << "Confirmation by: #{ctx['confirmation_preference']}." if ctx["confirmation_preference"].present?
      parts.join(" ")
    when "contract"
      parts = []
      parts << "Property: #{ctx['property_address']}" if ctx["property_address"].present?
      parts << "Issue: #{ctx['issue_description']}" if ctx["issue_description"].present?
      parts << "Duration: #{ctx['issue_duration']}." if ctx["issue_duration"].present?
      parts << "Prior contact attempts: yes." if ctx["prior_contact_attempts"] == true
      parts << "Desired resolution: #{ctx['desired_resolution']}." if ctx["desired_resolution"].present?
      parts.join(" ")
    else
      ctx["task_summary"].to_s
    end
  end

  # Returns relevant German law references by task type, injected only when needed.
  def relevant_law_for(task_type)
    case task_type.to_s
    when "contract"
      "§535 BGB (Instandhaltungspflicht des Vermieters), §536 BGB (Mietminderung bei erheblichen Mängeln)"
    else
      ""
    end
  end

  def add_pstn_fields_if_available(payload, task)
    phone_number_id = Vapi::Settings.phone_number_id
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
    task.update!(context: context, last_activity_at: Time.current)
  end
end
