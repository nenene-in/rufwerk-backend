class Interaction < ApplicationRecord
  belongs_to :task, optional: true

  validates :channel, presence: true
  validates :external_id, presence: true
end
