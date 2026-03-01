require "test_helper"

class StartUserCallbackJobTest < ActiveJob::TestCase
  test "creates callback call and stores metadata" do
    task = Task.create!(
      state: "AWAITING_USER",
      task_type: "booking",
      reason: "decision_required",
      pending_user_question: "Which option do you want?",
      context: {
        "first_name" => "Peter",
        "last_name" => "England"
      },
      pending_fields: []
    )

    captured_payload = nil
    fake_client = Object.new
    fake_client.define_singleton_method(:create_call) do |payload|
      captured_payload = payload
      { "id" => "vapi_cb_001" }
    end

    with_env("VAPI_CALLBACK_ASSISTANT_ID" => "asst_callback_001") do
      with_stubbed_vapi_client(fake_client) do
        StartUserCallbackJob.perform_now(task.id, purpose: "user_input_required")
      end
    end

    assert_equal "asst_callback_001", captured_payload["assistantId"]
    assert_equal "callback", captured_payload.dig("metadata", "mode")
    assert_equal task.id, captured_payload.dig("metadata", "task_id")
    assert_equal "user_input_required", captured_payload.dig("metadata", "callback_purpose")

    callback = task.reload.context.dig("last_user_callback")
    assert_equal "vapi_cb_001", callback["provider_call_id"]
    assert_equal "user_input_required", callback["purpose"]
  end

  test "is idempotent for same fingerprint" do
    task = Task.create!(
      state: "DONE",
      subtype: "success",
      context: {
        "last_user_callback" => { "fingerprint" => "final_update_success|DONE||success|" }
      },
      pending_fields: []
    )

    fake_client = Object.new
    fake_client.define_singleton_method(:create_call) do |_payload|
      raise "should not call Vapi for duplicate callback"
    end

    with_env("VAPI_CALLBACK_ASSISTANT_ID" => "asst_callback_001") do
      with_stubbed_vapi_client(fake_client) do
        StartUserCallbackJob.perform_now(task.id, purpose: "final_update_success")
      end
    end

    assert_equal "final_update_success|DONE||success|", task.reload.context.dig("last_user_callback", "fingerprint")
  end

  test "skips when callback assistant id is missing" do
    task = Task.create!(state: "FAILED", subtype: "task_impossible", context: {}, pending_fields: [])

    with_env("VAPI_CALLBACK_ASSISTANT_ID" => nil, "VAPI_ASSISTANT_ID" => nil) do
      StartUserCallbackJob.perform_now(task.id, purpose: "final_update_failure")
    end

    assert_nil task.reload.context["last_user_callback"]
  end

  private

  def with_stubbed_vapi_client(fake_client)
    original_new = Vapi::Client.method(:new)
    Vapi::Client.singleton_class.send(:define_method, :new) { |*args, **kwargs| fake_client }
    yield
  ensure
    Vapi::Client.singleton_class.send(:define_method, :new) { |*args, **kwargs, &block| original_new.call(*args, **kwargs, &block) }
  end

  def with_env(overrides)
    previous = overrides.to_h { |key, _value| [ key, ENV[key] ] }
    overrides.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    yield
  ensure
    overrides.each_key do |key|
      old_value = previous[key]
      old_value.nil? ? ENV.delete(key) : ENV[key] = old_value
    end
  end
end
