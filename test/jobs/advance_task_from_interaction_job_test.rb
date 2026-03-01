require "test_helper"

class AdvanceTaskFromInteractionJobTest < ActiveJob::TestCase
  setup do
    clear_enqueued_jobs
  end

  test "transitions intake task to negotiating when required booking fields are present" do
    task = Task.create!(state: "INTAKE", context: {}, pending_fields: [])
    interaction = Interaction.create!(
      task: task,
      channel: "voice",
      external_id: "call_advance_001",
      direction: "inbound",
      ended_at: Time.current,
      transcript_text: "caller provided booking details",
      structured_output: {
        "task_type" => "booking",
        "institution_selection_method" => "known",
        "first_name" => "Peter",
        "last_name" => "England",
        "institution_name" => "Mr. Wash",
        "institution_contact" => "+49301234567",
        "task_summary" => "Book a wash",
        "desired_outcome" => "Confirmed appointment",
        "booking_service_type" => "full wash",
        "booking_item" => "BMW i3",
        "preferred_slots" => ["Tuesday 18:00", "Wednesday 18:00"]
      }
    )

    assert_enqueued_with(job: StartNegotiationCallJob, args: [task.id]) do
      AdvanceTaskFromInteractionJob.perform_now(interaction.id)
    end

    task.reload
    assert_equal "NEGOTIATING", task.state
    assert_equal "booking", task.task_type
    assert_equal "Peter", task.context["first_name"]
  end

  test "moves intake task to awaiting_user when institution recommendation is needed" do
    task = Task.create!(state: "INTAKE", context: {}, pending_fields: [])
    interaction = Interaction.create!(
      task: task,
      channel: "voice",
      external_id: "call_advance_002",
      direction: "inbound",
      ended_at: Time.current,
      transcript_text: "caller needs recommendation",
      structured_output: {
        "task_type" => "booking",
        "institution_selection_method" => "recommendation_needed",
        "first_name" => "Anna",
        "last_name" => "Meyer",
        "task_summary" => "Need a service provider",
        "desired_outcome" => "Find and contact provider"
      }
    )

    assert_enqueued_with(job: StartUserCallbackJob, args: [task.id, { purpose: "user_input_required" }]) do
      AdvanceTaskFromInteractionJob.perform_now(interaction.id)
    end

    task.reload
    assert_equal "AWAITING_USER", task.state
    assert_equal "missing_intake_info", task.reason
    assert_equal %w[institution_name institution_contact], task.pending_fields
  end

  test "marks negotiating task done on success outcome" do
    task = Task.create!(state: "NEGOTIATING", task_type: "booking", context: {}, pending_fields: [])
    interaction = Interaction.create!(
      task: task,
      channel: "voice",
      external_id: "call_advance_003",
      direction: "outbound",
      mode: "negotiator",
      ended_at: Time.current,
      transcript_text: "successful negotiation",
      structured_output: {
        "outcome" => "success",
        "outcome_summary" => "Booking completed"
      }
    )

    assert_enqueued_with(job: StartUserCallbackJob, args: [task.id, { purpose: "final_update_success" }]) do
      AdvanceTaskFromInteractionJob.perform_now(interaction.id)
    end

    task.reload
    assert_equal "DONE", task.state
    assert_equal "success", task.subtype
  end

  test "schedules retry on busy outcome while under retry limit" do
    task = Task.create!(state: "NEGOTIATING", task_type: "booking", context: {}, pending_fields: [], retry_count: 0)
    interaction = Interaction.create!(
      task: task,
      channel: "voice",
      external_id: "call_advance_004",
      direction: "outbound",
      mode: "negotiator",
      ended_at: Time.current,
      transcript_text: "line busy",
      structured_output: {
        "outcome" => "busy",
        "outcome_summary" => "Could not connect"
      }
    )

    assert_enqueued_with(job: ScheduleNegotiationAttemptJob, args: [task.id]) do
      AdvanceTaskFromInteractionJob.perform_now(interaction.id)
    end

    task.reload
    assert_equal "NEGOTIATING", task.state
    assert_equal "busy", task.retry_policy
    assert_equal 1, task.retry_count
    assert task.next_attempt_at.present?
  end

  test "moves negotiating task to awaiting_user for consent refusal and enqueues callback" do
    task = Task.create!(state: "NEGOTIATING", task_type: "contract", context: {}, pending_fields: [])
    interaction = Interaction.create!(
      task: task,
      channel: "voice",
      external_id: "call_advance_005",
      direction: "outbound",
      mode: "negotiator",
      ended_at: Time.current,
      transcript_text: "consent refused",
      structured_output: {
        "outcome" => "consent_refused",
        "outcome_summary" => "Institution refused AI",
        "consent_to_ai_given" => false,
        "institution_sentiment" => "resistant",
        "escalation_required" => false,
        "escalation_level" => "none"
      }
    )

    assert_enqueued_with(job: StartUserCallbackJob, args: [task.id, { purpose: "user_input_required" }]) do
      AdvanceTaskFromInteractionJob.perform_now(interaction.id)
    end

    task.reload
    assert_equal "AWAITING_USER", task.state
    assert_equal "consent_check", task.reason
  end

  test "hydrates caller_number from interaction raw customer number" do
    task = Task.create!(state: "INTAKE", context: {}, pending_fields: [])
    interaction = Interaction.create!(
      task: task,
      channel: "voice",
      external_id: "call_advance_006",
      direction: "inbound",
      ended_at: Time.current,
      transcript_text: "caller provided booking details",
      raw: {
        "message" => { "customer_number" => "+14155551234" },
        "call" => { "customer_number" => "+14155559999" }
      },
      structured_output: {
        "task_type" => "booking",
        "institution_selection_method" => "known",
        "first_name" => "Peter",
        "last_name" => "England",
        "institution_name" => "Mr. Wash",
        "institution_contact" => "+49301234567",
        "task_summary" => "Book a wash",
        "desired_outcome" => "Confirmed appointment",
        "booking_service_type" => "full wash",
        "booking_item" => "BMW i3",
        "preferred_slots" => ["Tuesday 18:00", "Wednesday 18:00"]
      }
    )

    AdvanceTaskFromInteractionJob.perform_now(interaction.id)

    assert_equal "+14155551234", task.reload.context["caller_number"]
  end

  test "does not hydrate caller_number from raw phone_number alone" do
    task = Task.create!(state: "INTAKE", context: {}, pending_fields: [])
    interaction = Interaction.create!(
      task: task,
      channel: "voice",
      external_id: "call_advance_007",
      direction: "inbound",
      ended_at: Time.current,
      transcript_text: "caller provided booking details",
      raw: {
        "message" => { "phone_number" => "+14155550000" },
        "call" => {}
      },
      structured_output: {
        "task_type" => "booking",
        "institution_selection_method" => "known",
        "first_name" => "Peter",
        "last_name" => "England",
        "institution_name" => "Mr. Wash",
        "institution_contact" => "+49301234567",
        "task_summary" => "Book a wash",
        "desired_outcome" => "Confirmed appointment",
        "booking_service_type" => "full wash",
        "booking_item" => "BMW i3",
        "preferred_slots" => ["Tuesday 18:00", "Wednesday 18:00"]
      }
    )

    AdvanceTaskFromInteractionJob.perform_now(interaction.id)

    assert_nil task.reload.context["caller_number"]
  end
end
