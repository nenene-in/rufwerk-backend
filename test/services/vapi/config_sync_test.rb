require "test_helper"
require "digest"
require "stringio"
require "tmpdir"

module Vapi
  class ConfigSyncTest < ActiveSupport::TestCase
    class FakeClient
      attr_reader :updated

      def initialize(resources = {})
        @resources = resources
        @updated = []
      end

      def list_resources(path)
        @resources.fetch(path).values.map { |item| { "id" => item.fetch("id") } }
      end

      def get_resource(path, id)
        deep_copy(@resources.fetch(path).fetch(id))
      end

      def update_resource(path, id, payload)
        @updated << [path, id]
        @resources.fetch(path)[id] = deep_copy(payload)
        deep_copy(payload)
      end

      private

      def deep_copy(payload)
        JSON.parse(JSON.generate(payload))
      end
    end

    test "pull marks conflicts when local and remote changed since last pull" do
      Dir.mktmpdir do |dir|
        initial = { "id" => "asst_1", "name" => "Alpha" }
        remote_now = { "id" => "asst_1", "name" => "Bravo" }
        local_now = { "id" => "asst_1", "name" => "Local change" }

        client = FakeClient.new("/assistant" => { "asst_1" => remote_now })
        sync = Vapi::ConfigSync.new(client:, root_dir: dir, stdout: StringIO.new)
        base_sha = digest(initial)

        FileUtils.mkdir_p(File.join(dir, "assistants"))
        File.write(File.join(dir, "assistants", "asst_1.json"), JSON.pretty_generate(local_now) + "\n")
        File.write(
          File.join(dir, ".manifest.json"),
          JSON.pretty_generate(
            {
              "version" => 1,
              "resources" => {
                "assistants" => {
                  "asst_1" => {
                    "id" => "asst_1",
                    "file" => "assistants/asst_1.json",
                    "base_sha256" => base_sha,
                    "updated_at" => Time.current.utc.iso8601
                  }
                }
              },
              "endpoints" => { "assistants" => "/assistant" }
            }
          ) + "\n"
        )

        result = sync.pull(types: ["assistants"])
        assert_equal 1, result[:conflicts].size
        assert_equal "Local change", JSON.parse(File.read(File.join(dir, "assistants", "asst_1.json")))["name"]
      end
    end

    test "push marks conflicts when remote changed since last pull" do
      Dir.mktmpdir do |dir|
        base = { "id" => "squad_1", "name" => "Base" }
        local_now = { "id" => "squad_1", "name" => "Local" }
        remote_now = { "id" => "squad_1", "name" => "Remote" }

        client = FakeClient.new("/squad" => { "squad_1" => remote_now })
        sync = Vapi::ConfigSync.new(client:, root_dir: dir, stdout: StringIO.new)

        FileUtils.mkdir_p(File.join(dir, "squads"))
        File.write(File.join(dir, "squads", "squad_1.json"), JSON.pretty_generate(local_now) + "\n")
        File.write(
          File.join(dir, ".manifest.json"),
          JSON.pretty_generate(
            {
              "version" => 1,
              "resources" => {
                "squads" => {
                  "squad_1" => {
                    "id" => "squad_1",
                    "file" => "squads/squad_1.json",
                    "base_sha256" => digest(base),
                    "updated_at" => Time.current.utc.iso8601
                  }
                }
              },
              "endpoints" => { "squads" => "/squad" }
            }
          ) + "\n"
        )

        result = sync.push(types: ["squads"])
        assert_equal 1, result[:conflicts].size
        assert_empty client.updated
      end
    end

    private

    def digest(payload)
      normalized = payload.deep_stringify_keys
      Digest::SHA256.hexdigest(JSON.generate(normalized.sort.to_h))
    end
  end
end
