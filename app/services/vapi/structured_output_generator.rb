require "fileutils"
require "json"

module Vapi
  class StructuredOutputGenerator
    STRUCTURED_OUTPUT_HEADING = /^###\s+Structured Output Configuration\s+\(([^)]+)\)/.freeze

    def initialize(
      source_path: Rails.root.join("config", "vapi", "config-as-text.md"),
      output_dir: Rails.root.join("config", "vapi", "structured_outputs"),
      stdout: $stdout
    )
      @source_path = source_path.to_s
      @output_dir = output_dir.to_s
      @stdout = stdout
    end

    def generate(dry_run: false)
      lines = File.readlines(source_path, chomp: true)
      blocks = extract_structured_output_blocks(lines)
      raise "no structured output JSON blocks found in #{source_path}" if blocks.empty?

      generated = []
      blocks.each do |block|
        name = normalize_name(block[:label])
        file_path = File.join(output_dir, "#{name}.json")
        payload = JSON.pretty_generate(block[:payload]) + "\n"

        unless dry_run
          FileUtils.mkdir_p(output_dir)
          File.write(file_path, payload)
        end

        generated << file_path
      end

      stdout.puts("[vapi:configs:generate_structured_outputs] generated=#{generated.size}")
      generated.each { |path| stdout.puts("  - #{path}") }
      generated
    end

    private

    attr_reader :source_path, :output_dir, :stdout

    def extract_structured_output_blocks(lines)
      current_label = nil
      in_json_block = false
      buffer = []
      blocks = []

      lines.each do |line|
        heading_match = line.match(STRUCTURED_OUTPUT_HEADING)
        current_label = heading_match[1] if heading_match

        if line.strip == "```json"
          in_json_block = true
          buffer = []
          next
        end

        if in_json_block && line.strip == "```"
          in_json_block = false
          blocks << parse_block(current_label, buffer.join("\n"))
          buffer = []
          next
        end

        buffer << line if in_json_block
      end

      blocks.compact
    end

    def parse_block(label, json_text)
      return nil if label.blank?
      return nil if json_text.blank?

      payload = JSON.parse(json_text)
      return nil unless payload.is_a?(Hash) && payload["analysisPlan"].is_a?(Hash)

      { label:, payload: normalize_hash(payload) }
    rescue JSON::ParserError
      nil
    end

    def normalize_hash(value)
      case value
      when Hash
        value.keys.sort.each_with_object({}) do |key, normalized|
          normalized[key] = normalize_hash(value[key])
        end
      when Array
        value.map { |item| normalize_hash(item) }
      else
        value
      end
    end

    def normalize_name(label)
      lower = label.to_s.downcase
      return "intake" if lower.include?("intake")
      return "negotiation" if lower.include?("negotiation")

      lower.gsub(/[^a-z0-9]+/, "_").gsub(/\A_+|_+\z/, "")
    end
  end
end
