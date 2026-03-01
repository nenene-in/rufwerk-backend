require "test_helper"

class FetchStructuredOutputJobTest < ActiveJob::TestCase
  setup do
    clear_enqueued_jobs
  end

  test "enqueues advance immediately when structured output already exists" do
    interaction = Interaction.create!(
      channel: "voice",
      external_id: "call_fetch_001",
      structured_output: { "outcome" => "success" }
    )

    assert_enqueued_with(job: AdvanceTaskFromInteractionJob, args: [interaction.id]) do
      FetchStructuredOutputJob.perform_now(interaction.id)
    end
  end

  test "updates interaction from Vapi call response and enqueues advance" do
    interaction = Interaction.create!(channel: "voice", external_id: "call_fetch_002", structured_output: {})
    calls = []
    fake_client = Object.new
    fake_client.define_singleton_method(:get_call) do |external_id|
      calls << external_id
      { "analysis" => { "structuredData" => { "outcome" => "success" } } }
    end

    with_stubbed_vapi_client(fake_client) do
      assert_enqueued_with(job: AdvanceTaskFromInteractionJob, args: [interaction.id]) do
        FetchStructuredOutputJob.perform_now(interaction.id)
      end
    end

    assert_equal [interaction.external_id], calls
    assert_equal "success", interaction.reload.structured_output["outcome"]
  end

  test "retries when no structured output yet and attempts remain" do
    interaction = Interaction.create!(channel: "voice", external_id: "call_fetch_003", structured_output: {})
    calls = []
    fake_client = Object.new
    fake_client.define_singleton_method(:get_call) do |external_id|
      calls << external_id
      { "analysis" => {} }
    end

    with_stubbed_vapi_client(fake_client) do
      assert_enqueued_with(job: FetchStructuredOutputJob) do
        FetchStructuredOutputJob.perform_now(interaction.id, attempt: 1)
      end
    end

    assert_equal [interaction.external_id], calls
    retry_job = enqueued_jobs.find { |job| job["job_class"] == "FetchStructuredOutputJob" }
    assert_equal interaction.id, retry_job["arguments"][0]
    assert_equal 2, retry_job["arguments"][1]["attempt"]
  end

  test "enqueues advance after max attempts with no structured output" do
    interaction = Interaction.create!(channel: "voice", external_id: "call_fetch_004", structured_output: {})
    calls = []
    fake_client = Object.new
    fake_client.define_singleton_method(:get_call) do |external_id|
      calls << external_id
      { "analysis" => {} }
    end

    with_stubbed_vapi_client(fake_client) do
      assert_enqueued_with(job: AdvanceTaskFromInteractionJob, args: [interaction.id]) do
        FetchStructuredOutputJob.perform_now(interaction.id, attempt: FetchStructuredOutputJob::MAX_POLL_ATTEMPTS)
      end
    end

    assert_equal [interaction.external_id], calls
  end

  private

  def with_stubbed_vapi_client(fake_client)
    original_new = Vapi::Client.method(:new)
    Vapi::Client.singleton_class.send(:define_method, :new) { |_ = nil| fake_client }
    yield
  ensure
    Vapi::Client.singleton_class.send(:define_method, :new) { |*args, **kwargs, &block| original_new.call(*args, **kwargs, &block) }
  end
end
