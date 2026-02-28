class Webhooks::VapiController < ActionController::API
  before_action :verify_vapi_request!

  def create
    payload = parse_payload

    event_type = payload.dig("message", "type") || payload["type"] || "unknown"

    message = payload["message"].is_a?(Hash) ? payload["message"] : payload

    call_id = message.dig("call", "id") || message["callId"]

    # If Vapi ever provides a stable event id, prefer it.
    event_id = message["id"] || payload["id"]

    idempotency_key = if event_id.present?
      "vapi:#{event_id}"
    else
      # Fallback: stable for exact retries of the same delivery
      digest = Digest::SHA256.hexdigest(raw)
      "vapi:#{call_id}:#{event_type}:#{digest}"
    end

    Rails.logger.info(
      "[vapi_webhook] request_id=#{request.request_id} event_type=#{event_type} call_id=#{call_id} idem=#{idempotency_key}"
    )

    begin
      WebhookReceipt.create!(
        provider: "vapi",
        event_type: event_type,
        external_id: call_id,
        idempotency_key: idempotency_key,
        payload: (message.presence if store_payload?(event_type)) || {}
      )
    rescue ActiveRecord::RecordNotUnique
      # Duplicate delivery: ignore, but return 200 so Vapi stops retrying.
      render json: { received: true, deduped: true }, status: :ok
      return
    end

    render json: { received: true }, status: :ok
  rescue JSON::ParserError
    render json: { error: "invalid_json" }, status: :bad_request
  end

  private

  def parse_payload
    raw_body = request.raw_post
    return {} if raw_body.blank?

    JSON.parse(raw_body)
  end

  # Keep it simple for hackathon: store only useful events to avoid DB bloat.
  # You can change this to an allowlist once you confirm the exact event types you care about.
  def store_payload?(event_type)
    event_type.to_s == "end-of-call-report"
  end

  def verify_vapi_request!
    expected_secret = ENV["VAPI_WEBHOOK_SECRET"].to_s
    return if expected_secret.blank?

    provided_secrets = [
      bearer_token_from_authorization,
      request.headers["X-Vapi-Secret"],
      request.headers["x-vapi-secret"]
    ].compact

    return if provided_secrets.any? { |secret| secure_compare(secret, expected_secret) }

    head :unauthorized
  end

  def bearer_token_from_authorization
    scheme, token = request.authorization.to_s.split(" ", 2)
    return nil unless scheme&.casecmp("bearer")&.zero?

    token
  end

  def secure_compare(provided, expected)
    provided = provided.to_s
    expected = expected.to_s
    return false unless provided.bytesize == expected.bytesize

    ActiveSupport::SecurityUtils.secure_compare(provided, expected)
  end
end
