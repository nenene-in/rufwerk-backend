class AddTaskToInteractions < ActiveRecord::Migration[8.1]
  def change
    add_reference :interactions, :task, foreign_key: true, index: true

    add_index :interactions, :ended_at, if_not_exists: true
    add_index :interactions, [ :channel, :external_id ], unique: true, if_not_exists: true
  end
end
