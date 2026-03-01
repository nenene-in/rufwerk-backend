class AddStructuredOutputToInteractions < ActiveRecord::Migration[8.1]
  def change
    add_column :interactions, :structured_output, :jsonb, null: false, default: {}
  end
end
