module TaskPolicies
  class Completeness
    REQUIRED_FIELDS = {
      "booking" => %w[institution_name institution_contact customer_name desired_time_options],
      "repair" => %w[institution_name institution_contact issue_description desired_outcome],
      "cancel" => %w[institution_name institution_contact reference_number],
      "info" => %w[institution_name institution_contact specific_question],
      "dispute" => %w[institution_name institution_contact situation_summary desired_outcome]
    }.freeze
    DEFAULT_REQUIRED_FIELDS = %w[institution_name institution_contact key_details desired_outcome].freeze

    class << self
      def missing_fields(task)
        context = normalized_context(task.context)
        required_fields_for(task.task_type).reject do |field|
          value = context[field]
          present_value?(value)
        end
      end

      def complete?(task)
        missing_fields(task).empty?
      end

      def required_fields_for(task_type)
        REQUIRED_FIELDS.fetch(normalize_task_type(task_type), DEFAULT_REQUIRED_FIELDS)
      end

      private

      def normalized_context(context)
        raw = context.is_a?(Hash) ? context : {}
        normalized = {}

        raw.each do |key, value|
          normalized[key.to_s] = value
        end

        alias_pairs.each do |canonical, aliases|
          aliases.each do |alias_key|
            if present_value?(normalized[alias_key]) && !present_value?(normalized[canonical])
              normalized[canonical] = normalized[alias_key]
            end
          end
        end

        normalized
      end

      def alias_pairs
        {
          "institution_name" => %w[institutionName provider_name],
          "institution_contact" => %w[institutionContact provider_contact],
          "customer_name" => %w[customerName user_name],
          "desired_time_options" => %w[preferred_time_options preferredDates preferred_dates],
          "issue_description" => %w[issueDescription issue],
          "desired_outcome" => %w[desiredOutcome target_outcome],
          "reference_number" => %w[referenceNumber booking_reference],
          "specific_question" => %w[specificQuestion question],
          "situation_summary" => %w[situationSummary summary],
          "key_details" => %w[keyDetails details]
        }
      end

      def normalize_task_type(task_type)
        task_type.to_s.downcase.strip
      end

      def present_value?(value)
        case value
        when String
          value.strip.present?
        when Array, Hash
          value.present?
        else
          value.present?
        end
      end
    end
  end
end
