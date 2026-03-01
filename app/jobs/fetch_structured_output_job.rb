class FetchStructuredOutputJob < ApplicationJob
  queue_as :default

  MAX_POLL_ATTEMPTS = 3
  RETRY_DELAY = 8.seconds

  def perform(interaction_id, attempt: 1)
    interaction = Interaction.find(interaction_id)

    if interaction.structured_output.present?
      AdvanceTaskFromInteractionJob.perform_later(interaction.id)
      return
    end

    response = Vapi::Client.new.get_call(interaction.external_id)
    structured = response.dig("analysis", "structuredData") ||
                 response.dig("analysis", "structuredDataMulti")

    if structured.is_a?(Hash) && structured.present?
      interaction.update!(structured_output: structured)
      AdvanceTaskFromInteractionJob.perform_later(interaction.id)
    elsif attempt < MAX_POLL_ATTEMPTS
      FetchStructuredOutputJob.set(wait: RETRY_DELAY).perform_later(interaction_id, attempt: attempt + 1)
    else
      Rails.logger.warn("[fetch_structured_output] no structured output after #{attempt} attempts for interaction=#{interaction_id}")
      AdvanceTaskFromInteractionJob.perform_later(interaction.id)
    end
  end
end
