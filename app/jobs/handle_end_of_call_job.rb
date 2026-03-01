class HandleEndOfCallJob < ApplicationJob
  queue_as :default

  def perform(webhook_receipt_id)
    receipt = WebhookReceipt.find(webhook_receipt_id)
    return if receipt.processed_at.present?

    payload = hash_or_empty(receipt.payload)
    message = extract_message(payload)
    call = hash_or_empty(message["call"])

    call_id = call["id"].presence || message["callId"].presence || payload["callId"].presence || receipt.external_id
    raise ArgumentError, "missing call_id for webhook_receipt_id=#{receipt.id}" if call_id.blank?

    messages = extract_openai_messages(message, payload)
    started_at = parse_iso8601(message["startedAt"]) ||
                 parse_iso8601(call["startedAt"]) ||
                 parse_iso8601(call["createdAt"])
    ended_at = parse_iso8601(message["endedAt"]) ||
               parse_iso8601(call["endedAt"]) ||
               parse_epoch_ms(message["timestamp"]) ||
               parse_iso8601(call["updatedAt"])
    structured_output = extract_structured_output(message, call)
    status = extract_status(message, call)

    interaction = upsert_interaction(call_id, message, call, messages, started_at, ended_at, structured_output, status)

    receipt.update!(processed_at: Time.current)

    if interaction.structured_output.present?
      AdvanceTaskFromInteractionJob.perform_later(interaction.id)
    else
      FetchStructuredOutputJob.set(wait: 10.seconds).perform_later(interaction.id)
    end
  rescue ActiveRecord::RecordNotUnique
    raise
  end

  private

  def upsert_interaction(call_id, message, call, messages, started_at, ended_at, structured_output, status)
    interaction = Interaction.find_or_initialize_by(channel: "voice", external_id: call_id)
    interaction.assign_attributes(
      mode: first_present(
        message["mode"],
        call["mode"],
        call.dig("metadata", "mode")
      ),
      direction: first_present(
        message["direction"],
        call["direction"],
        call.dig("metadata", "direction")
      ),
      status: status,
      started_at: started_at,
      ended_at: ended_at,
      openai_messages: messages,
      transcript_text: build_transcript_text(messages),
      raw: build_raw_snapshot(message, call, messages),
      structured_output: structured_output || {}
    )
    interaction.save!
    interaction
  end

  def extract_message(payload)
    message = payload["message"]
    return message if message.is_a?(Hash)

    payload
  end

  def extract_openai_messages(message, payload)
    messages = message.dig("artifact", "messagesOpenAIFormatted")
    messages = payload.dig("artifact", "messagesOpenAIFormatted") unless messages.is_a?(Array)
    return [] unless messages.is_a?(Array)

    messages.filter_map do |entry|
      entry.is_a?(Hash) ? entry : nil
    end
  end

  def extract_structured_output(message, call)
    # Vapi has shipped structured output in multiple locations across payload
    # variants/SDK versions; probe top-level message first, then call snapshots.
    structured = message.dig("analysis", "structuredData") ||
                 message.dig("analysis", "structuredDataMulti") ||
                 message.dig("call", "analysis", "structuredData") ||
                 message.dig("call", "analysis", "structuredDataMulti") ||
                 call.dig("analysis", "structuredData") ||
                 call.dig("analysis", "structuredDataMulti")
    structured.is_a?(Hash) ? structured : nil
  end

  def extract_status(message, call)
    message_status = message["status"].presence
    return message_status if message_status.present?

    message_type = message["type"].to_s
    ended_reason = first_present(message["endedReason"], message["ended_reason"])
    return "ended" if message_type == "end-of-call-report" || ended_reason.present?

    call["status"]
  end

  def build_transcript_text(messages)
    lines = messages.filter_map do |message|
      role = message["role"].presence || "unknown"
      content = extract_content_text(message["content"])
      next if content.blank?

      "#{role}: #{content}"
    end

    lines.join("\n")
  end

  def extract_content_text(content)
    return content if content.is_a?(String)

    return "" unless content.is_a?(Array)

    content.filter_map do |part|
      next unless part.is_a?(Hash)

      part["text"].presence || part["content"].presence
    end.join(" ").strip
  end

  def build_raw_snapshot(message, call, messages)
    {
      message: {
        type: message["type"],
        status: message["status"],
        ended_reason: first_present(message["endedReason"], message["ended_reason"]),
        timestamp: message["timestamp"],
        customer_number: message.dig("customer", "number"),
        phone_number: message.dig("phoneNumber", "number")
      },
      call: {
        id: call["id"],
        created_at: call["createdAt"],
        updated_at: call["updatedAt"],
        timestamp: call["timestamp"],
        mode: call["mode"],
        direction: call["direction"],
        status: call["status"],
        customer_number: call.dig("customer", "number"),
        phone_number: call.dig("phoneNumber", "number"),
        metadata: hash_or_empty(call["metadata"])
      },
      artifact: {
        openai_message_count: messages.length
      }
    }
  end

  def parse_iso8601(value)
    return nil if value.blank?

    Time.iso8601(value)
  rescue ArgumentError
    nil
  end

  def parse_epoch_ms(value)
    return nil if value.blank?

    milliseconds = Integer(value)
    Time.zone.at(milliseconds / 1000.0).utc
  rescue ArgumentError, TypeError
    nil
  end

  def first_present(*values)
    values.find(&:present?)
  end

  def hash_or_empty(value)
    value.is_a?(Hash) ? value : {}
  end
end
