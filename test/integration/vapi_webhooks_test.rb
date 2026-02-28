require "test_helper"

class VapiWebhooksTest < ActionDispatch::IntegrationTest
  test "accepts webhook when secret is not configured" do
    post "/webhooks/vapi",
      params: { message: { type: "status-update", call: { id: "call_123" } } }.to_json,
      headers: { "CONTENT_TYPE" => "application/json" }

    assert_response :ok
    assert_equal true, JSON.parse(response.body)["received"]
  end

  test "rejects webhook with invalid secret" do
    with_env("VAPI_WEBHOOK_SECRET" => "test-secret") do
      post "/webhooks/vapi",
        params: { message: { type: "status-update" } }.to_json,
        headers: {
          "CONTENT_TYPE" => "application/json",
          "X-Vapi-Secret" => "wrong-secret"
        }

      assert_response :unauthorized
    end
  end

  test "accepts webhook with bearer token secret" do
    with_env("VAPI_WEBHOOK_SECRET" => "test-secret") do
      post "/webhooks/vapi",
        params: { message: { type: "end-of-call-report" } }.to_json,
        headers: {
          "CONTENT_TYPE" => "application/json",
          "Authorization" => "Bearer test-secret"
        }

      assert_response :ok
      assert_equal true, JSON.parse(response.body)["received"]
    end
  end

  private

  def with_env(overrides)
    previous = overrides.to_h { |key, _value| [key, ENV[key]] }
    overrides.each { |key, value| ENV[key] = value }
    yield
  ensure
    overrides.each_key do |key|
      old_value = previous[key]
      old_value.nil? ? ENV.delete(key) : ENV[key] = old_value
    end
  end
end
