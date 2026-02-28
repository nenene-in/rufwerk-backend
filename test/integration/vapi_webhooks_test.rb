require "test_helper"

class VapiWebhooksTest < ActionDispatch::IntegrationTest
  test "accepts webhook when secret is not configured and records receipt" do
    payload = {
      id: "evt_123",
      message: {
        id: "msg_123",
        type: "status-update",
        call: { id: "call_123" }
      }
    }

    assert_difference("WebhookReceipt.count", 1) do
      post_json(payload)
    end

    assert_response :ok
    assert_equal true, response_json["received"]

    receipt = WebhookReceipt.order(:created_at).last
    assert_equal "vapi", receipt.provider
    assert_equal "status-update", receipt.event_type
    assert_equal "call_123", receipt.external_id
    assert_equal({}, receipt.payload)
  end

  test "stores payload's message for end-of-call-report events" do
    payload = {
      id: "evt_456",
      message: {
        id: "msg_456",
        type: "end-of-call-report",
        call: { id: "call_456" },
        summary: "done"
      }
    }

    assert_difference("WebhookReceipt.count", 1) do
      post_json(payload)
    end

    assert_response :ok

    receipt = WebhookReceipt.order(:created_at).last
    assert_equal payload[:message].deep_stringify_keys, receipt.payload
  end

  test "rejects webhook with invalid secret" do
    with_env("VAPI_WEBHOOK_SECRET" => "test-secret") do
      assert_no_difference("WebhookReceipt.count") do
        post_json(
          { id: "evt_789", message: { type: "status-update" } },
          "X-Vapi-Secret" => "wrong-secret"
        )
      end

      assert_response :unauthorized
    end
  end

  test "accepts webhook with bearer token secret" do
    with_env("VAPI_WEBHOOK_SECRET" => "test-secret") do
      assert_difference("WebhookReceipt.count", 1) do
        post_json(
          { id: "evt_901", message: { type: "end-of-call-report", call: { id: "call_901" } } },
          "Authorization" => "Bearer test-secret"
        )
      end

      assert_response :ok
      assert_equal true, response_json["received"]
    end
  end

  test "dedupes duplicate deliveries and returns deduped response" do
    payload = {
      id: "evt_dedupe_1",
      message: {
        id: "msg_dedupe_1",
        type: "status-update",
        call: { id: "call_dedupe_1" }
      }
    }

    assert_difference("WebhookReceipt.count", 1) do
      post_json(payload)
    end
    assert_response :ok
    assert_equal true, response_json["received"]
    assert_nil response_json["deduped"]

    assert_no_difference("WebhookReceipt.count") do
      post_json(payload)
    end
    assert_response :ok
    assert_equal true, response_json["received"]
    assert_equal true, response_json["deduped"]
  end

  test "returns bad request for invalid json" do
    post "/webhooks/vapi",
      params: "{bad-json",
      headers: { "CONTENT_TYPE" => "application/json" }

    assert_response :bad_request
    assert_equal "invalid_json", response_json["error"]
  end

  private

  def post_json(payload, extra_headers = {})
    post "/webhooks/vapi",
      params: payload.to_json,
      headers: { "CONTENT_TYPE" => "application/json" }.merge(extra_headers)
  end

  def response_json
    JSON.parse(response.body)
  end

  def with_env(overrides)
    previous = overrides.to_h { |key, _value| [ key, ENV[key] ] }
    overrides.each { |key, value| ENV[key] = value }
    yield
  ensure
    overrides.each_key do |key|
      old_value = previous[key]
      old_value.nil? ? ENV.delete(key) : ENV[key] = old_value
    end
  end
end
