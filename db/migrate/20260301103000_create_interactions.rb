class CreateInteractions < ActiveRecord::Migration[8.1]
  def change
    create_table :interactions do |t|
      t.string :channel, null: false
      t.string :external_id, null: false
      t.string :mode
      t.string :direction
      t.string :status
      t.datetime :started_at
      t.datetime :ended_at
      t.jsonb :openai_messages, null: false, default: []
      t.text :transcript_text
      t.jsonb :raw, null: false, default: {}

      t.timestamps
    end

    add_index :interactions, [ :channel, :external_id ], unique: true
    add_index :interactions, :ended_at
  end
end
