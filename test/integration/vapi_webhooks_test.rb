require "test_helper"

class VapiWebhooksTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    clear_enqueued_jobs
  end

  test "ignores non end-of-call events to reduce noise" do
    payload = fixture_json("status_update_ended.json")

    assert_no_difference("WebhookReceipt.count") do
      post_json(payload)
    end

    assert_response :ok
    assert_equal true, response_json["received"]
    assert_equal true, response_json["ignored"]
    assert_no_enqueued_jobs
  end

  test "stores end-of-call-report payload and enqueues processing job" do
    payload = fixture_json("end_of_call_report_with_structured_data.json")

    assert_enqueued_with(job: ProcessVapiWebhookJob) do
      assert_difference("WebhookReceipt.count", 1) do
        post_json(payload)
      end
    end

    assert_response :ok
    assert_equal true, response_json["received"]

    receipt = WebhookReceipt.order(:created_at).last
    assert_equal "vapi", receipt.provider
    assert_equal "end-of-call-report", receipt.event_type
    assert_equal payload.deep_stringify_keys, receipt.payload
    assert_equal "call_end_001", receipt.external_id
  end

  test "rejects webhook with invalid secret" do
    with_env("VAPI_WEBHOOK_SECRET" => "test-secret") do
      assert_no_difference("WebhookReceipt.count") do
        post_json(
          fixture_json("end_of_call_report_with_structured_data.json"),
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
          fixture_json("end_of_call_report_with_structured_data.json"),
          "Authorization" => "Bearer test-secret"
        )
      end

      assert_response :ok
      assert_equal true, response_json["received"]
    end
  end

  test "dedupes duplicate deliveries and returns deduped response" do
    payload = fixture_json("end_of_call_report_with_structured_data.json")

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
  end

  test "returns bad request for invalid json" do
    post "/webhooks/vapi",
      params: "{bad-json",
      headers: { "CONTENT_TYPE" => "application/json" }

    assert_response :bad_request
    assert_equal "invalid_json", response_json["error"]
  end

  private

  def fixture_json(name)
    JSON.parse(File.read(Rails.root.join("test", "fixtures", "files", "vapi", name)))
  end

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
