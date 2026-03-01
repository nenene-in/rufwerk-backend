# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_03_01_130000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "interactions", force: :cascade do |t|
    t.string "channel", null: false
    t.datetime "created_at", null: false
    t.string "direction"
    t.datetime "ended_at"
    t.string "external_id", null: false
    t.string "mode"
    t.jsonb "openai_messages", default: [], null: false
    t.jsonb "raw", default: {}, null: false
    t.datetime "started_at"
    t.string "status"
    t.jsonb "structured_output", default: {}, null: false
    t.bigint "task_id"
    t.text "transcript_text"
    t.datetime "updated_at", null: false
    t.index ["channel", "external_id"], name: "index_interactions_on_channel_and_external_id", unique: true
    t.index ["ended_at"], name: "index_interactions_on_ended_at"
    t.index ["task_id"], name: "index_interactions_on_task_id"
  end

  create_table "tasks", force: :cascade do |t|
    t.jsonb "context", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "last_activity_at"
    t.datetime "next_attempt_at"
    t.jsonb "pending_fields", default: [], null: false
    t.text "pending_user_question"
    t.string "reason"
    t.integer "retry_count", default: 0, null: false
    t.string "retry_policy"
    t.string "state", null: false
    t.string "subtype"
    t.string "task_type"
    t.datetime "updated_at", null: false
    t.index ["next_attempt_at"], name: "index_tasks_on_next_attempt_at"
    t.index ["state", "next_attempt_at"], name: "index_tasks_on_state_and_next_attempt_at"
    t.index ["state"], name: "index_tasks_on_state"
  end

  create_table "webhook_receipts", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "event_type", null: false
    t.string "external_id"
    t.string "idempotency_key", null: false
    t.jsonb "payload", default: {}, null: false
    t.datetime "processed_at"
    t.string "provider", null: false
    t.datetime "updated_at", null: false
    t.index ["idempotency_key"], name: "index_webhook_receipts_on_idempotency_key", unique: true
  end

  add_foreign_key "interactions", "tasks"
end
