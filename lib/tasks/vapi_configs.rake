namespace :vapi do
  namespace :configs do
    desc "Pull Vapi assistants/squads/structured outputs into config/vapi"
    task pull: :environment do
      sync = Vapi::ConfigSync.new
      types = ENV.fetch("TYPES", Vapi::ConfigSync::RESOURCE_TYPES.keys.join(","))
      prune = ActiveModel::Type::Boolean.new.cast(ENV["PRUNE"])
      dry_run = ActiveModel::Type::Boolean.new.cast(ENV["DRY_RUN"])

      result = sync.pull(types:, prune:, dry_run:)
      abort("pull aborted due to #{result[:conflicts].size} conflict(s)") if result[:conflicts].any?
    end

    desc "Push local Vapi config changes from config/vapi to Vapi API"
    task push: :environment do
      sync = Vapi::ConfigSync.new
      types = ENV.fetch("TYPES", Vapi::ConfigSync::RESOURCE_TYPES.keys.join(","))
      dry_run = ActiveModel::Type::Boolean.new.cast(ENV["DRY_RUN"])

      result = sync.push(types:, dry_run:)
      abort("push aborted due to #{result[:conflicts].size} conflict(s)") if result[:conflicts].any?
    end

    desc "Generate structured output JSON configs from config/vapi/config-as-text.md"
    task generate_structured_outputs: :environment do
      generator = Vapi::StructuredOutputGenerator.new(
        source_path: ENV.fetch("SOURCE", Rails.root.join("config", "vapi", "config-as-text.md").to_s),
        output_dir: ENV.fetch("OUT_DIR", Rails.root.join("config", "vapi", "structured_outputs").to_s)
      )
      dry_run = ActiveModel::Type::Boolean.new.cast(ENV["DRY_RUN"])
      generator.generate(dry_run:)
    end
  end
end
