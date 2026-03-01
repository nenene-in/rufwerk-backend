require "test_helper"

class ProcessVapiWebhookJobTest < ActiveJob::TestCase
  setup do
    clear_enqueued_jobs
  end

  test "enqueues handle_end_of_call for end-of-call-report" do
    receipt = WebhookReceipt.create!(
      provider: "vapi",
      event_type: "end-of-call-report",
      external_id: "call_end_001",
      idempotency_key: "vapi:test:process:end:1",
      payload: fixture_json("end_of_call_report_with_structured_data.json")
    )

    assert_enqueued_with(job: HandleEndOfCallJob, args: [receipt.id]) do
      ProcessVapiWebhookJob.perform_now(receipt.id)
    end
  end

  test "marks non end-of-call events as processed" do
    receipt = WebhookReceipt.create!(
      provider: "vapi",
      event_type: "status-update",
      external_id: "call_status_001",
      idempotency_key: "vapi:test:process:status:1",
      payload: fixture_json("status_update_ended.json")
    )

    ProcessVapiWebhookJob.perform_now(receipt.id)

    assert receipt.reload.processed_at.present?
    assert_no_enqueued_jobs
  end

  test "returns early when receipt already processed" do
    receipt = WebhookReceipt.create!(
      provider: "vapi",
      event_type: "end-of-call-report",
      external_id: "call_end_001",
      idempotency_key: "vapi:test:process:already:1",
      payload: fixture_json("end_of_call_report_with_structured_data.json"),
      processed_at: Time.current
    )

    ProcessVapiWebhookJob.perform_now(receipt.id)

    assert_no_enqueued_jobs
  end

  private

  def fixture_json(name)
    JSON.parse(File.read(Rails.root.join("test", "fixtures", "files", "vapi", name)))
  end
end
