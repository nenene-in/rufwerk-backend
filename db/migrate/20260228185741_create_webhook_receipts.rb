class CreateWebhookReceipts < ActiveRecord::Migration[8.1]
  def change
    create_table :webhook_receipts do |t|
      t.string :provider, null: false
      t.string :event_type, null: false
      t.string :external_id
      t.string :idempotency_key, null: false
      t.jsonb :payload, null: false, default: {}
      t.datetime :processed_at

      t.timestamps
    end

    add_index :webhook_receipts, :idempotency_key, unique: true
  end
end
