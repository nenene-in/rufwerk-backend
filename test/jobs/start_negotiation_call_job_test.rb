require "test_helper"

class StartNegotiationCallJobTest < ActiveJob::TestCase
  test "creates vapi call and stores call metadata on task" do
    task = Task.create!(
      state: "NEGOTIATING",
      task_type: "booking",
      context: {
        "first_name" => "Peter",
        "last_name" => "England",
        "task_summary" => "Book a wash",
        "desired_outcome" => "Confirmed evening slot",
        "booking_service_type" => "full wash",
        "booking_item" => "BMW i3",
        "preferred_slots" => ["Tuesday 18:00", "Wednesday 18:00"]
      },
      pending_fields: []
    )

    captured_payload = nil
    fake_client = Object.new
    fake_client.define_singleton_method(:create_call) do |payload|
      captured_payload = payload
      { "id" => "vapi_call_123" }
    end

    with_env("VAPI_NEGOTIATOR_ASSISTANT_ID" => "asst_123") do
      with_stubbed_vapi_client(fake_client) do
        StartNegotiationCallJob.perform_now(task.id)
      end
    end

    assert_equal "asst_123", captured_payload["assistantId"]
    assert_equal "webCall", captured_payload["type"]
    assert_equal task.id, captured_payload.dig("metadata", "task_id")
    task.reload
    assert_equal "vapi_call_123", task.context.dig("last_outbound_call", "provider_call_id")
    assert_equal "vapi", task.context.dig("last_outbound_call", "provider")
    assert task.context.dig("last_outbound_call", "started_at").present?
  end

  private

  def with_stubbed_vapi_client(fake_client)
    original_new = Vapi::Client.method(:new)
    Vapi::Client.singleton_class.send(:define_method, :new) { |_ = nil| fake_client }
    yield
  ensure
    Vapi::Client.singleton_class.send(:define_method, :new) { |*args, **kwargs, &block| original_new.call(*args, **kwargs, &block) }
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
