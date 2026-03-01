module TaskPolicies
  class OutcomeClassifier
    class << self
      def classify(interaction:, task:)
        text = interaction.transcript_text.to_s.downcase
        {
          task_type: detect_task_type(text, task.task_type),
          kind: detect_kind(text),
          notes: summarize_signal(text)
        }
      end

      private

      def detect_task_type(text, current_task_type)
        return current_task_type if current_task_type.present?

        return "booking" if text.match?(/appointment|book|booking|schedule|termin/)
        return "repair" if text.match?(/repair|broken|defect|issue|problem|kaputt/)
        return "cancel" if text.match?(/cancel|kündig|storno/)
        return "info" if text.match?(/question|ask|info|information/)
        return "dispute" if text.match?(/dispute|complaint|refund|chargeback|beschwerde/)

        nil
      end

      def detect_kind(text)
        return :success if text.match?(/confirmed|booked|scheduled|resolved|completed|done/)
        return :task_impossible if text.match?(/impossible|cannot be done|not possible/)
        return :institution_closed if text.match?(/closed|feierabend|geschlossen/)
        return :consent_refused if text.match?(/no ai|refus|won't talk to ai|nicht mit ki/)
        return :institution_needs_info if text.match?(/need.*(number|reference|details|versicherung|kundennummer)/)
        return :decision_required if text.match?(/which option|choose|available slot|confirm option|decide/)
        return :callback_scheduled if text.match?(/call back|callback|rückruf|later today|tomorrow/)
        return :voicemail if text.match?(/voicemail|mailbox|answering machine|beep/)
        return :busy if text.match?(/\bbusy\b|engaged line|besetzt/)
        return :no_answer if text.match?(/no answer|did not answer|rings out|keiner rangegangen/)
        return :uncertain if text.blank?

        :uncertain
      end

      def summarize_signal(text)
        text.split(/\s+/).first(24).join(" ")
      end
    end
  end
end
