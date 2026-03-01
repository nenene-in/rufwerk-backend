require "fileutils"
require "json"
require "time"

module Vapi
  class TypeFixtureGenerator
    def initialize(
      types_root: File.join(Dir.pwd, "docs", "vapi-types"),
      output_dir: File.join(Dir.pwd, "test", "fixtures", "files", "vapi"),
      now: Time.utc(2026, 3, 1, 18, 0, 0)
    )
      @types_root = types_root
      @output_dir = output_dir
      @now = now
    end

    def generate
      literals = load_literals
      end_reason = select_ended_reason(literals.fetch(:ended_reasons))

      payloads = {
        "end_of_call_report_with_structured_data.json" => end_of_call_report_fixture(literals, end_reason, include_structured_data: true),
        "end_of_call_report_without_structured_data.json" => end_of_call_report_fixture(literals, end_reason, include_structured_data: false),
        "status_update_ended.json" => status_update_fixture(literals, end_reason)
      }

      FileUtils.mkdir_p(output_dir)
      payloads.each do |name, payload|
        File.write(File.join(output_dir, name), JSON.pretty_generate(payload) + "\n")
      end

      write_readme(payloads.keys)
      payloads.keys
    end

    private

    attr_reader :types_root, :output_dir, :now

    def load_literals
      {
        end_of_call_type: read_literals("ServerMessageEndOfCallReportType.d.ts").first || "end-of-call-report",
        status_update_type: read_literals("ServerMessageStatusUpdateType.d.ts").first || "status-update",
        status_values: read_literals("ServerMessageStatusUpdateStatus.d.ts"),
        ended_reasons: read_literals("ServerMessageEndOfCallReportEndedReason.d.ts")
      }
    end

    def read_literals(file_name)
      full_path = File.join(types_root, file_name)
      text = File.read(full_path)
      text.scan(/:\s*"([^"]+)";/).flatten.uniq
    end

    def select_ended_reason(reasons)
      preferred = [
        "customer-ended-call",
        "assistant-ended-call",
        "call.in-progress.twilio-completed-call"
      ]
      preferred.find { |value| reasons.include?(value) } || reasons.first || "customer-ended-call"
    end

    def end_of_call_report_fixture(literals, ended_reason, include_structured_data:)
      call_id = "call_end_001"
      started_at = now - 120
      ended_at = now

      message = {
        "type" => literals.fetch(:end_of_call_type),
        "endedReason" => ended_reason,
        "timestamp" => (ended_at.to_f * 1000).to_i,
        "startedAt" => started_at.iso8601,
        "endedAt" => ended_at.iso8601,
        "artifact" => {
          "messagesOpenAIFormatted" => [
            { "role" => "system", "content" => "You are an assistant." },
            { "role" => "assistant", "content" => "Hi, how can I help?" },
            { "role" => "user", "content" => "Book a car wash for tomorrow evening." }
          ],
          "transcript" => "Assistant: Hi, how can I help?\nUser: Book a car wash for tomorrow evening."
        },
        "call" => {
          "id" => call_id,
          "orgId" => "org_test_001",
          "createdAt" => (started_at - 10).iso8601,
          "updatedAt" => ended_at.iso8601,
          "startedAt" => started_at.iso8601,
          "endedAt" => ended_at.iso8601,
          "status" => "ended",
          "type" => "webCall"
        },
        "analysis" => {
          "summary" => "Caller requested a booking and provided constraints."
        }
      }

      if include_structured_data
        message["analysis"]["structuredData"] = {
          "first_name" => "Peter",
          "last_name" => "England",
          "task_type" => "booking",
          "institution_selection_method" => "known",
          "institution_name" => "Mr. Wash",
          "task_summary" => "Book a full wash for BMW i3",
          "desired_outcome" => "Confirmed weekday evening slot in next two weeks"
        }
      end

      { "message" => message }
    end

    def status_update_fixture(literals, ended_reason)
      status_ended = literals.fetch(:status_values).include?("ended") ? "ended" : literals.fetch(:status_values).first
      now_ms = (now.to_f * 1000).to_i

      {
        "message" => {
          "type" => literals.fetch(:status_update_type),
          "status" => status_ended,
          "endedReason" => ended_reason,
          "timestamp" => now_ms,
          "call" => {
            "id" => "call_status_001",
            "orgId" => "org_test_001",
            "createdAt" => (now - 30).iso8601,
            "updatedAt" => now.iso8601,
            "status" => status_ended
          }
        }
      }
    end

    def write_readme(file_names)
      readme = <<~TEXT
        These fixtures are generated from Vapi type declarations under `docs/vapi-types`.

        Source type files used:
        - `ServerMessageEndOfCallReport.d.ts`
        - `ServerMessageEndOfCallReportType.d.ts`
        - `ServerMessageEndOfCallReportEndedReason.d.ts`
        - `ServerMessageStatusUpdate.d.ts`
        - `ServerMessageStatusUpdateType.d.ts`
        - `ServerMessageStatusUpdateStatus.d.ts`
        - `Analysis.d.ts`
        - `Artifact.d.ts`
        - `Call.d.ts`

        Generated files:
        #{file_names.map { |name| "- `#{name}`" }.join("\n")}
      TEXT

      File.write(File.join(output_dir, "README.md"), readme)
    end
  end
end
