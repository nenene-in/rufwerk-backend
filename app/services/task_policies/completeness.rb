module TaskPolicies
  class Completeness
    REQUIRED_FIELDS = {
      "booking" => %w[
        first_name last_name task_summary desired_outcome
        booking_service_type booking_item preferred_slots
      ],
      "contract" => %w[
        first_name last_name task_summary desired_outcome
        property_address issue_description
      ]
    }.freeze

    DEFAULT_REQUIRED_FIELDS = %w[
      first_name last_name task_summary desired_outcome
    ].freeze

    class << self
      def missing_fields(task)
        context = normalized_context(task.context)
        required_fields_for(task.task_type, context:).reject do |field|
          present_value?(context[field])
        end
      end

      def complete?(task)
        missing_fields(task).empty?
      end

      def required_fields_for(task_type, context: {})
        base_fields = REQUIRED_FIELDS.fetch(normalize_task_type(task_type), DEFAULT_REQUIRED_FIELDS)
        (base_fields + %w[institution_selection_method] + institution_fields_for(context)).uniq
      end

      private

      def normalized_context(context)
        raw = context.is_a?(Hash) ? context : {}
        normalized = raw.transform_keys(&:to_s)

        alias_pairs.each do |canonical, aliases|
          aliases.each do |alias_key|
            if present_value?(normalized[alias_key]) && !present_value?(normalized[canonical])
              normalized[canonical] = normalized[alias_key]
            end
          end
        end

        normalized
      end

      # Derives institution requirements from intake mode.
      # TODO(hackathon): implement recommendation flow so
      # "recommendation_needed" can progress with only search criteria.
      # For now, both modes require a concrete institution + contact.
      def institution_fields_for(context)
        selection_method = context["institution_selection_method"].to_s

        case selection_method
        when "known"
          %w[institution_name institution_contact]
        when "recommendation_needed"
          %w[institution_name institution_contact]
        else
          []
        end
      end

      def alias_pairs
        {
          "first_name"           => %w[firstName customer_first_name],
          "last_name"            => %w[lastName customer_last_name],
          "institution_name"     => %w[institutionName provider_name],
          "institution_contact"  => %w[institutionContact provider_contact],
          "task_summary"         => %w[taskSummary summary],
          "desired_outcome"      => %w[desiredOutcome target_outcome],
          "booking_service_type" => %w[bookingServiceType service_type],
          "booking_item"         => %w[bookingItem item],
          "preferred_slots"      => %w[preferredSlots preferred_dates desired_time_options],
          "property_address"     => %w[propertyAddress address],
          "issue_description"    => %w[issueDescription issue],
          "issue_duration"       => %w[issueDuration duration]
        }
      end

      def normalize_task_type(task_type)
        task_type.to_s.downcase.strip
      end

      def present_value?(value)
        case value
        when String then value.strip.present?
        when Array  then value.present?
        when Hash   then value.present?
        else             value.present?
        end
      end
    end
  end
end
