class Webhooks::VapiController < ActionController::API
  before_action :verify_vapi_request!

  def create
    payload = parse_payload
    event_type = payload.dig("message", "type") || payload["type"] || "unknown"

    # Keep receipts/debugging focused on the payload we actually process today.
    # TODO(hackathon): persist selected non-terminal events once we add
    # mid-call orchestration and richer observability.
    if event_type != "end-of-call-report"
      Rails.logger.info("[vapi_webhook] request_id=#{request.request_id} ignored_event_type=#{event_type}")
      render json: { received: true, ignored: true }, status: :ok
      return
    end

    external_id = payload.dig("message", "call", "id") || payload.dig("call", "id") || payload["callId"]
    idempotency_key = compute_idempotency_key(payload, event_type, external_id)

    Rails.logger.info(
      "[vapi_webhook] request_id=#{request.request_id} event_type=#{event_type} external_id=#{external_id} idem=#{idempotency_key}"
    )

    begin
      webhook_receipt = WebhookReceipt.create!(
        provider: "vapi",
        event_type: event_type,
        external_id: external_id,
        idempotency_key: idempotency_key,
        payload: payload
      )

      ProcessVapiWebhookJob.perform_later(webhook_receipt.id)
    rescue ActiveRecord::RecordNotUnique
      # Duplicate delivery: ignore, but return 200 so Vapi stops retrying.
      render json: { received: true }, status: :ok
      return
    end

    render json: { received: true }, status: :ok
  rescue JSON::ParserError
    render json: { error: "invalid_json" }, status: :bad_request
  end

  private

  def parse_payload
    raw_body = request.raw_post.to_s
    return {} if raw_body.blank?

    JSON.parse(raw_body)
  end

  def compute_idempotency_key(payload, event_type, external_id)
    header_key = request.headers["X-Vapi-Idempotency-Key"] || request.headers["x-vapi-idempotency-key"]
    return "vapi:#{header_key}" if header_key.present?

    timestamp = payload.dig("message", "timestamp").presence || request.request_id
    ext = external_id.presence || "none"
    "vapi:#{event_type}:#{ext}:#{timestamp}"
  end

  def verify_vapi_request!
    expected_secret = Vapi::Settings.webhook_secret.to_s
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
