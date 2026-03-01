require "test_helper"

class HappyFlowTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    clear_enqueued_jobs
    clear_performed_jobs
  end

  test "intake then successful negotiation reaches DONE" do
    recorded_payloads = []
    fake_client = build_fake_vapi_client(
      create_call_id: "vapi_call_happy_001",
      callback_call_id: "vapi_cb_success_001",
      recorded_payloads: recorded_payloads
    )

    with_env(
      "VAPI_NEGOTIATOR_ASSISTANT_ID" => "asst_happy_001",
      "VAPI_CALLBACK_ASSISTANT_ID" => "asst_callback_001"
    ) do
      with_stubbed_vapi_client(fake_client) do
        intake_payload = fixture_json("end_of_call_report_with_structured_data.json")
        intake_payload["message"]["call"]["direction"] = "inbound"
        intake_payload["message"]["analysis"]["structuredData"]["booking_service_type"] = "full wash"
        intake_payload["message"]["analysis"]["structuredData"]["booking_item"] = "BMW i3"
        intake_payload["message"]["analysis"]["structuredData"]["institution_contact"] = "+49301234567"
        intake_payload["message"]["analysis"]["structuredData"]["preferred_slots"] = [
          "Tuesday 18:00",
          "Wednesday 18:00"
        ]

        assert_difference("WebhookReceipt.count", 1) do
          assert_difference("Interaction.count", 1) do
            perform_enqueued_jobs do
              post_json(intake_payload)
            end
          end
        end

        task = Task.order(:created_at).last
        assert_equal "NEGOTIATING", task.state
        assert_equal "booking", task.task_type
        assert_equal "vapi_call_happy_001", task.context.dig("last_outbound_call", "provider_call_id")

        outbound_payload = fixture_json("end_of_call_report_with_structured_data.json")
        outbound_payload["message"]["call"]["id"] = "vapi_call_happy_001"
        outbound_payload["message"]["call"]["status"] = "ended"
        outbound_payload["message"]["call"]["metadata"] = {
          "task_id" => task.id,
          "mode" => "negotiator",
          "direction" => "outbound"
        }
        outbound_payload["message"]["analysis"]["structuredData"] = {
          "outcome" => "success",
          "outcome_summary" => "Booking confirmed",
          "agreed_details" => "Tuesday 18:00, full wash",
          "consent_to_ai_given" => true,
          "institution_sentiment" => "cooperative",
          "escalation_required" => false,
          "escalation_level" => "none"
        }

        assert_difference("WebhookReceipt.count", 1) do
          assert_difference("Interaction.count", 1) do
            perform_enqueued_jobs do
              post_json(outbound_payload)
            end
          end
        end

        task.reload
        assert_equal "DONE", task.state
        assert_equal "success", task.subtype
        assert_equal "success", task.context.dig("last_negotiation_outcome", "outcome")
        assert_equal "vapi_cb_success_001", task.context.dig("last_user_callback", "provider_call_id")
        assert_equal "final_update_success", task.context.dig("last_user_callback", "purpose")

        callback_payload = recorded_payloads.find { |payload| payload.dig("metadata", "mode") == "callback" }
        assert callback_payload.present?
        assert_equal "asst_callback_001", callback_payload["assistantId"]
        assert_equal "final_update_success", callback_payload.dig("metadata", "callback_purpose")
        assert_equal task.id, callback_payload.dig("metadata", "task_id")
      end
    end
  end

  test "intake without structured output fetches from Vapi and still reaches negotiating" do
    fake_client = build_fake_vapi_client(
      create_call_id: "vapi_call_happy_002",
      get_call_response: {
        "analysis" => {
          "structuredData" => complete_booking_structured_data
        }
      }
    )

    with_env("VAPI_NEGOTIATOR_ASSISTANT_ID" => "asst_happy_002") do
      with_stubbed_vapi_client(fake_client) do
        payload = fixture_json("end_of_call_report_without_structured_data.json")
        payload["message"]["call"]["direction"] = "inbound"

        assert_difference("WebhookReceipt.count", 1) do
          assert_difference("Interaction.count", 1) do
            perform_webhook_pipeline(payload)
          end
        end
      end
    end

    interaction = Interaction.find_by!(channel: "voice", external_id: "call_end_001")
    task = Task.find(interaction.task_id)

    assert_equal "NEGOTIATING", task.state
    assert_equal "booking", task.task_type
    assert_equal "vapi_call_happy_002", task.context.dig("last_outbound_call", "provider_call_id")
    assert_equal "booking", interaction.reload.structured_output["task_type"]
  end

  test "negotiation busy outcome schedules retry and keeps task negotiating" do
    task = Task.create!(
      state: "NEGOTIATING",
      task_type: "booking",
      context: { "institution_name" => "Mr. Wash" },
      pending_fields: []
    )

    payload = negotiation_payload_for(
      task: task,
      call_id: "call_busy_001",
      structured_data: {
        "outcome" => "busy",
        "outcome_summary" => "Line was busy",
        "consent_to_ai_given" => true,
        "institution_sentiment" => "neutral",
        "escalation_required" => false,
        "escalation_level" => "none"
      }
    )

    assert_difference("WebhookReceipt.count", 1) do
      assert_difference("Interaction.count", 1) do
        perform_enqueued_jobs(only: [ProcessVapiWebhookJob, HandleEndOfCallJob, AdvanceTaskFromInteractionJob]) do
          post_json(payload)
        end
      end
    end

    task.reload
    assert_equal "NEGOTIATING", task.state
    assert_equal "busy", task.retry_policy
    assert_equal 1, task.retry_count
    assert task.next_attempt_at.present?
    assert task.context.dig("last_negotiation_outcome", "outcome") == "busy"
  end

  test "negotiation consent refusal moves task to awaiting_user" do
    task = Task.create!(
      state: "NEGOTIATING",
      task_type: "contract",
      context: { "institution_name" => "Hausverwaltung GmbH" },
      pending_fields: []
    )

    payload = negotiation_payload_for(
      task: task,
      call_id: "call_consent_001",
      structured_data: {
        "outcome" => "consent_refused",
        "outcome_summary" => "Institution refused AI conversation",
        "consent_to_ai_given" => false,
        "institution_sentiment" => "resistant",
        "escalation_required" => false,
        "escalation_level" => "none"
      }
    )

    assert_difference("WebhookReceipt.count", 1) do
      assert_difference("Interaction.count", 1) do
        perform_enqueued_jobs(only: [ProcessVapiWebhookJob, HandleEndOfCallJob, AdvanceTaskFromInteractionJob]) do
          post_json(payload)
        end
      end
    end

    task.reload
    assert_equal "AWAITING_USER", task.state
    assert_equal "consent_check", task.reason
    assert task.pending_user_question.present?
  end

  test "negotiation consent refusal triggers callback call and stores callback metadata" do
    task = Task.create!(
      state: "NEGOTIATING",
      task_type: "contract",
      context: {
        "first_name" => "Peter",
        "last_name" => "England"
      },
      pending_fields: []
    )

    payload = negotiation_payload_for(
      task: task,
      call_id: "call_consent_cb_001",
      structured_data: {
        "outcome" => "consent_refused",
        "outcome_summary" => "Institution refused AI conversation",
        "consent_to_ai_given" => false,
        "institution_sentiment" => "resistant",
        "escalation_required" => false,
        "escalation_level" => "none"
      }
    )

    recorded_payloads = []
    fake_client = Object.new
    fake_client.define_singleton_method(:create_call) do |call_payload|
      recorded_payloads << call_payload
      { "id" => "vapi_cb_001" }
    end
    fake_client.define_singleton_method(:get_call) do |_external_id|
      { "analysis" => {} }
    end

    with_env(
      "VAPI_CALLBACK_ASSISTANT_ID" => "asst_callback_001",
      "VAPI_ASSISTANT_ID" => nil
    ) do
      with_stubbed_vapi_client(fake_client) do
        assert_difference("WebhookReceipt.count", 1) do
          assert_difference("Interaction.count", 1) do
            perform_enqueued_jobs(only: [ProcessVapiWebhookJob, HandleEndOfCallJob, AdvanceTaskFromInteractionJob, StartUserCallbackJob]) do
              post_json(payload)
            end
          end
        end
      end
    end

    task.reload
    assert_equal "AWAITING_USER", task.state
    callback = task.context.dig("last_user_callback")
    assert_equal "vapi_cb_001", callback["provider_call_id"]
    assert_equal "user_input_required", callback["purpose"]
    assert_equal "AWAITING_USER", callback["state"]

    callback_payload = recorded_payloads.last
    assert_equal "asst_callback_001", callback_payload["assistantId"]
    assert_equal "callback", callback_payload.dig("metadata", "mode")
    assert_equal "outbound", callback_payload.dig("metadata", "direction")
    assert_equal "user_input_required", callback_payload.dig("metadata", "callback_purpose")
    assert_equal task.id, callback_payload.dig("metadata", "task_id")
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

  def build_fake_vapi_client(create_call_id: "vapi_call_happy_001", callback_call_id: "vapi_cb_001", get_call_response: nil, recorded_payloads: nil)
    client = Object.new
    client.define_singleton_method(:create_call) do |payload|
      recorded_payloads << payload if recorded_payloads
      call_id = payload.dig("metadata", "mode") == "callback" ? callback_call_id : create_call_id
      { "id" => call_id }
    end
    client.define_singleton_method(:get_call) do |_external_id|
      get_call_response || { "analysis" => {} }
    end
    client
  end

  def complete_booking_structured_data
    {
      "first_name" => "Peter",
      "last_name" => "England",
      "task_type" => "booking",
      "institution_selection_method" => "known",
      "institution_name" => "Mr. Wash",
      "institution_contact" => "+49301234567",
      "task_summary" => "Book a full wash for BMW i3",
      "desired_outcome" => "Confirmed weekday evening slot in next two weeks",
      "booking_service_type" => "full wash",
      "booking_item" => "BMW i3",
      "preferred_slots" => ["Tuesday 18:00", "Wednesday 18:00"]
    }
  end

  def negotiation_payload_for(task:, call_id:, structured_data:)
    payload = fixture_json("end_of_call_report_with_structured_data.json")
    payload["message"]["call"]["id"] = call_id
    payload["message"]["call"]["status"] = "ended"
    payload["message"]["call"]["metadata"] = {
      "task_id" => task.id,
      "mode" => "negotiator",
      "direction" => "outbound"
    }
    payload["message"]["analysis"]["structuredData"] = structured_data
    payload
  end

  def perform_webhook_pipeline(payload)
    perform_enqueued_jobs(only: [ProcessVapiWebhookJob, HandleEndOfCallJob, FetchStructuredOutputJob, AdvanceTaskFromInteractionJob, StartNegotiationCallJob]) do
      post_json(payload)
    end
  end

  def with_stubbed_vapi_client(fake_client)
    original_new = Vapi::Client.method(:new)
    Vapi::Client.singleton_class.send(:define_method, :new) { |*args, **kwargs| fake_client }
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
