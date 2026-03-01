class Task < ApplicationRecord
  STATES = %w[INTAKE AWAITING_USER NEGOTIATING DONE FAILED].freeze
  AWAITING_REASONS = %w[
    missing_intake_info
    decision_required
    institution_needs_info
    callback_scheduled
    consent_check
  ].freeze
  DONE_SUBTYPES = %w[success partial cancelled_by_user no_action_needed].freeze
  FAILED_SUBTYPES = %w[
    consent_refused
    institution_unreachable
    institution_closed
    task_impossible
    insufficient_user_info
    user_abandoned
  ].freeze

  has_many :interactions, dependent: :nullify

  validates :state, presence: true, inclusion: { in: STATES }
  validates :retry_count, numericality: { greater_than_or_equal_to: 0 }
  validate :reason_valid_for_state
  validate :subtype_valid_for_state

  scope :active, -> { where(state: %w[INTAKE AWAITING_USER NEGOTIATING]) }
  scope :awaiting_retry, -> { where(state: "NEGOTIATING").where.not(next_attempt_at: nil) }

  before_validation :set_defaults

  def awaiting_user?
    state == "AWAITING_USER"
  end

  def negotiating?
    state == "NEGOTIATING"
  end

  private

  def set_defaults
    self.state ||= "INTAKE"
    self.context ||= {}
    self.pending_fields ||= []
    self.retry_count ||= 0
  end

  def reason_valid_for_state
    if state == "AWAITING_USER"
      return if reason.blank? || AWAITING_REASONS.include?(reason)

      errors.add(:reason, "is not valid for AWAITING_USER")
      return
    end

    return if reason.blank?

    errors.add(:reason, "must be blank unless state is AWAITING_USER")
  end

  def subtype_valid_for_state
    return if subtype.blank?

    case state
    when "DONE"
      errors.add(:subtype, "is not valid for DONE") unless DONE_SUBTYPES.include?(subtype)
    when "FAILED"
      errors.add(:subtype, "is not valid for FAILED") unless FAILED_SUBTYPES.include?(subtype)
    else
      errors.add(:subtype, "must be blank unless state is DONE or FAILED")
    end
  end
end
