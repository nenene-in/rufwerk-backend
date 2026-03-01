class CreateTasks < ActiveRecord::Migration[8.1]
  def change
    create_table :tasks do |t|
      t.string :state, null: false
      t.string :reason
      t.string :subtype
      t.string :task_type
      t.jsonb :context, null: false, default: {}
      t.text :pending_user_question
      t.jsonb :pending_fields, null: false, default: []
      t.datetime :last_activity_at
      t.integer :retry_count, null: false, default: 0
      t.string :retry_policy
      t.datetime :next_attempt_at

      t.timestamps
    end

    add_index :tasks, :state
    add_index :tasks, :next_attempt_at
    add_index :tasks, [ :state, :next_attempt_at ]
  end
end
