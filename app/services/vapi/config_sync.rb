require "digest"
require "fileutils"
require "json"
require "set"

module Vapi
  class ConfigSync
    RESOURCE_TYPES = {
      "assistants" => ["/assistant"],
      "squads" => ["/squad"],
      "structured_outputs" => ["/analysis-plan", "/analysis-schema", "/structured-output"]
    }.freeze

    MANIFEST_FILE = ".manifest.json".freeze
    VERSION = 1

    def initialize(client: Vapi::Client.new, root_dir: Rails.root.join("config", "vapi"), stdout: $stdout)
      @client = client
      @root_dir = root_dir.to_s
      @stdout = stdout
    end

    def pull(types: RESOURCE_TYPES.keys, prune: false, dry_run: false)
      manifest = load_manifest
      selected = normalize_types(types)
      conflicts = []
      updated = []
      created = []
      unchanged = []

      selected.each do |type|
        endpoint = resolve_endpoint_for_type(type, mode: :pull)
        remote_items = list_items(endpoint)
        seen_ids = Set.new

        remote_items.each do |item|
          id = item["id"].to_s
          next if id.blank?

          seen_ids << id
          remote_full = get_item(endpoint, id)
          remote_normalized = normalize_hash(remote_full)
          remote_sha = digest_for(remote_normalized)
          relative_file = relative_path_for(type, id)
          absolute_file = File.join(root_dir, relative_file)

          existing_entry = manifest.dig("resources", type, id) || {}
          base_sha = existing_entry["base_sha256"]
          local_hash = file_digest(absolute_file)
          local_changed = base_sha.present? && local_hash.present? && local_hash != base_sha
          remote_changed = base_sha.present? && remote_sha != base_sha

          if local_changed && remote_changed
            conflicts << conflict_row(type, id, "local and remote changed since last pull")
            next
          end

          if local_changed && !remote_changed
            unchanged << "#{type}/#{id}"
            next
          end

          if base_sha.blank? && File.exist?(absolute_file) && local_hash.present? && local_hash != remote_sha
            conflicts << conflict_row(type, id, "local file exists but is not tracked by manifest")
            next
          end

          action = if !File.exist?(absolute_file)
                     :created
                   elsif local_hash == remote_sha
                     :unchanged
                   else
                     :updated
                   end

          unless dry_run
            write_json_file(absolute_file, remote_normalized)
            put_manifest_entry(manifest, type, id, relative_file, endpoint, remote_sha)
          end

          case action
          when :created then created << "#{type}/#{id}"
          when :updated then updated << "#{type}/#{id}"
          else unchanged << "#{type}/#{id}"
          end
        end

        next unless prune

        local_ids = manifest.fetch("resources", {}).fetch(type, {}).keys
        to_remove = local_ids - seen_ids.to_a
        to_remove.each do |id|
          entry = manifest.dig("resources", type, id) || {}
          relative_file = entry["file"] || relative_path_for(type, id)
          absolute_file = File.join(root_dir, relative_file)

          local_hash = file_digest(absolute_file)
          base_sha = entry["base_sha256"]
          if base_sha.present? && local_hash.present? && local_hash != base_sha
            conflicts << conflict_row(type, id, "cannot prune; local file modified")
            next
          end

          unless dry_run
            FileUtils.rm_f(absolute_file)
            manifest.dig("resources", type)&.delete(id)
          end
          updated << "#{type}/#{id} (pruned)"
        end
      end

      save_manifest(manifest) unless dry_run
      report("pull", created:, updated:, unchanged:, conflicts:)
      { created:, updated:, unchanged:, conflicts: }
    end

    def push(types: RESOURCE_TYPES.keys, dry_run: false)
      manifest = load_manifest
      selected = normalize_types(types)
      conflicts = []
      pushed = []
      unchanged = []

      selected.each do |type|
        endpoint = resolve_endpoint_for_type(type, mode: :push, manifest:)
        entries = manifest.fetch("resources", {}).fetch(type, {})

        entries.each do |id, entry|
          relative_file = entry["file"] || relative_path_for(type, id)
          absolute_file = File.join(root_dir, relative_file)
          base_sha = entry["base_sha256"]

          unless File.exist?(absolute_file)
            conflicts << conflict_row(type, id, "local file is missing")
            next
          end

          if base_sha.blank?
            conflicts << conflict_row(type, id, "missing base hash; run pull first")
            next
          end

          local_payload = parse_json_file(absolute_file)
          local_normalized = normalize_hash(local_payload)
          local_sha = digest_for(local_normalized)

          if local_sha == base_sha
            unchanged << "#{type}/#{id}"
            next
          end

          remote_payload = get_item(endpoint, id)
          remote_normalized = normalize_hash(remote_payload)
          remote_sha = digest_for(remote_normalized)

          if remote_sha != base_sha
            conflicts << conflict_row(type, id, "remote changed since last pull")
            next
          end

          next if dry_run

          response = client.update_resource(endpoint, id, local_normalized)
          response_normalized = normalize_hash(response)
          response_sha = digest_for(response_normalized)
          write_json_file(absolute_file, response_normalized)
          put_manifest_entry(manifest, type, id, relative_file, endpoint, response_sha)
          pushed << "#{type}/#{id}"
        end
      end

      save_manifest(manifest) unless dry_run
      report("push", created: pushed, updated: [], unchanged:, conflicts:)
      { pushed:, unchanged:, conflicts: }
    end

    private

    attr_reader :client, :root_dir, :stdout

    def normalize_types(types)
      Array(types).map(&:to_s).flat_map { |t| t.split(",") }.map(&:strip).reject(&:blank?).tap do |result|
        invalid = result - RESOURCE_TYPES.keys
        raise ArgumentError, "unsupported types: #{invalid.join(', ')}" if invalid.any?
      end
    end

    def list_items(endpoint)
      response = client.list_resources(endpoint)
      return response if response.is_a?(Array)
      return response["data"] if response.is_a?(Hash) && response["data"].is_a?(Array)

      []
    end

    def get_item(endpoint, id)
      response = client.get_resource(endpoint, id)
      return response["data"] if response.is_a?(Hash) && response["data"].is_a?(Hash)

      response
    end

    def resolve_endpoint_for_type(type, mode:, manifest: nil)
      env_key = "VAPI_SYNC_#{type.upcase}_PATH"
      override = ENV[env_key].to_s.strip
      return override if override.present?

      if mode == :push
        from_manifest = manifest&.dig("endpoints", type)
        return from_manifest if from_manifest.present?
      end

      RESOURCE_TYPES.fetch(type).each do |candidate|
        begin
          list_items(candidate)
          return candidate
        rescue StandardError
          next
        end
      end

      raise "unable to resolve endpoint for #{type}. Set #{env_key}"
    end

    def relative_path_for(type, id)
      safe = id.gsub(/[^a-zA-Z0-9._-]/, "_")
      File.join(type, "#{safe}.json")
    end

    def write_json_file(file_path, payload)
      FileUtils.mkdir_p(File.dirname(file_path))
      File.write(file_path, JSON.pretty_generate(payload) + "\n")
    end

    def parse_json_file(file_path)
      JSON.parse(File.read(file_path))
    rescue JSON::ParserError => e
      raise "invalid JSON file #{file_path}: #{e.message}"
    end

    def normalize_hash(value)
      case value
      when Hash
        value.keys.sort.each_with_object({}) do |key, normalized|
          normalized[key] = normalize_hash(value[key])
        end
      when Array
        value.map { |v| normalize_hash(v) }
      else
        value
      end
    end

    def digest_for(payload)
      Digest::SHA256.hexdigest(JSON.generate(payload))
    end

    def file_digest(file_path)
      return nil unless File.exist?(file_path)

      digest_for(normalize_hash(parse_json_file(file_path)))
    end

    def manifest_path
      File.join(root_dir, MANIFEST_FILE)
    end

    def load_manifest
      return default_manifest unless File.exist?(manifest_path)

      parsed = JSON.parse(File.read(manifest_path))
      parsed["version"] ||= VERSION
      parsed["resources"] ||= {}
      parsed["endpoints"] ||= {}
      parsed
    rescue JSON::ParserError => e
      raise "invalid manifest #{manifest_path}: #{e.message}"
    end

    def default_manifest
      {
        "version" => VERSION,
        "resources" => {},
        "endpoints" => {}
      }
    end

    def save_manifest(manifest)
      FileUtils.mkdir_p(root_dir)
      File.write(manifest_path, JSON.pretty_generate(manifest) + "\n")
    end

    def put_manifest_entry(manifest, type, id, relative_file, endpoint, sha)
      manifest["resources"][type] ||= {}
      manifest["resources"][type][id] = {
        "id" => id,
        "file" => relative_file,
        "base_sha256" => sha,
        "updated_at" => Time.current.utc.iso8601
      }
      manifest["endpoints"][type] = endpoint
    end

    def conflict_row(type, id, reason)
      { type:, id:, reason: }
    end

    def report(action, created:, updated:, unchanged:, conflicts:)
      stdout.puts("[vapi:configs:#{action}] created=#{created.size} updated=#{updated.size} unchanged=#{unchanged.size} conflicts=#{conflicts.size}")
      conflicts.each do |row|
        stdout.puts("  conflict #{row[:type]}/#{row[:id]}: #{row[:reason]}")
      end
    end
  end
end
