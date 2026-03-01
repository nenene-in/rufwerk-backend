require "test_helper"

class HandleEndOfCallJobTest < ActiveJob::TestCase
  setup do
    clear_enqueued_jobs
  end

  test "persists interaction and enqueues advance when structured output is present" do
    receipt = create_receipt("end_of_call_report_with_structured_data.json", "vapi:test:handle:structured:1")

    assert_enqueued_with(job: AdvanceTaskFromInteractionJob) do
      assert_difference("Interaction.count", 1) do
        HandleEndOfCallJob.perform_now(receipt.id)
      end
    end

    interaction = Interaction.find_by!(channel: "voice", external_id: "call_end_001")
    assert_equal "ended", interaction.status
    assert_equal "booking", interaction.structured_output["task_type"]
    assert_equal 3, interaction.openai_messages.size
    assert_match("assistant: Hi, how can I help?", interaction.transcript_text)
    assert receipt.reload.processed_at.present?
  end

  test "enqueues fetch job when structured output is not present" do
    receipt = create_receipt("end_of_call_report_without_structured_data.json", "vapi:test:handle:fetch:1")

    assert_enqueued_with(job: FetchStructuredOutputJob) do
      assert_difference("Interaction.count", 1) do
        HandleEndOfCallJob.perform_now(receipt.id)
      end
    end

    interaction = Interaction.find_by!(channel: "voice", external_id: "call_end_001")
    assert_equal({}, interaction.structured_output)
    assert_equal "ended", interaction.status
  end

  test "normalizes end-of-call status to ended when message status missing" do
    payload = fixture_json("end_of_call_report_with_structured_data.json")
    payload["message"].delete("status")
    payload["message"]["call"]["status"] = "queued"

    receipt = WebhookReceipt.create!(
      provider: "vapi",
      event_type: "end-of-call-report",
      external_id: "call_end_001",
      idempotency_key: "vapi:test:handle:status:1",
      payload: payload
    )

    HandleEndOfCallJob.perform_now(receipt.id)

    interaction = Interaction.find_by!(channel: "voice", external_id: "call_end_001")
    assert_equal "ended", interaction.status
  end

  test "stores customer number from webhook payload in interaction raw snapshot" do
    payload = fixture_json("end_of_call_report_with_structured_data.json")
    payload["message"]["customer"] = { "number" => "+14155551234" }
    payload["message"]["phoneNumber"] = { "number" => "+14155550000" }
    payload["message"]["call"]["customer"] = { "number" => "+14155557777" }

    receipt = WebhookReceipt.create!(
      provider: "vapi",
      event_type: "end-of-call-report",
      external_id: "call_end_001",
      idempotency_key: "vapi:test:handle:customer-number:1",
      payload: payload
    )

    HandleEndOfCallJob.perform_now(receipt.id)

    interaction = Interaction.find_by!(channel: "voice", external_id: "call_end_001")
    assert_equal "+14155551234", interaction.raw.dig("message", "customer_number")
    assert_equal "+14155550000", interaction.raw.dig("message", "phone_number")
    assert_equal "+14155557777", interaction.raw.dig("call", "customer_number")
  end

  test "prefers explicit startedAt and endedAt timestamps from end-of-call payload" do
    payload = fixture_json("end_of_call_report_with_structured_data.json")
    payload["message"]["startedAt"] = "2026-03-01T10:00:00Z"
    payload["message"]["endedAt"] = "2026-03-01T10:05:00Z"
    payload["message"]["timestamp"] = 0
    payload["message"]["call"]["createdAt"] = "2026-03-01T09:00:00Z"
    payload["message"]["call"]["updatedAt"] = "2026-03-01T09:01:00Z"

    receipt = WebhookReceipt.create!(
      provider: "vapi",
      event_type: "end-of-call-report",
      external_id: "call_end_001",
      idempotency_key: "vapi:test:handle:timestamps:1",
      payload: payload
    )

    HandleEndOfCallJob.perform_now(receipt.id)

    interaction = Interaction.find_by!(channel: "voice", external_id: "call_end_001")
    assert_equal Time.iso8601("2026-03-01T10:00:00Z"), interaction.started_at
    assert_equal Time.iso8601("2026-03-01T10:05:00Z"), interaction.ended_at
  end

  test "returns early when receipt already processed" do
    receipt = create_receipt("end_of_call_report_with_structured_data.json", "vapi:test:handle:already:1")
    receipt.update!(processed_at: Time.current)

    assert_no_difference("Interaction.count") do
      HandleEndOfCallJob.perform_now(receipt.id)
    end
  end

  private

  def create_receipt(file_name, idem_key)
    WebhookReceipt.create!(
      provider: "vapi",
      event_type: "end-of-call-report",
      external_id: "call_end_001",
      idempotency_key: idem_key,
      payload: fixture_json(file_name)
    )
  end

  def fixture_json(name)
    JSON.parse(File.read(Rails.root.join("test", "fixtures", "files", "vapi", name)))
  end
end
