class ProcessVapiWebhookJob < ApplicationJob
  queue_as :default

  def perform(webhook_receipt_id)
    webhook_receipt = WebhookReceipt.find(webhook_receipt_id)

    # Idempotent guard (important)
    return if webhook_receipt.processed_at.present?

    case webhook_receipt.event_type
    when "end-of-call-report"
      HandleEndOfCallJob.perform_later(webhook_receipt.id)
    else
      Rails.logger.info("[vapi_webhook_job] ignoring event_type=#{webhook_receipt.event_type}")
      webhook_receipt.update!(processed_at: Time.current)
    end
  rescue => e
    receipt_id = webhook_receipt&.id || webhook_receipt_id
    idem_key = webhook_receipt&.idempotency_key
    Rails.logger.error("[vapi_webhook_job] failed receipt_id=#{receipt_id} receipt_idem_key=#{idem_key} error=#{e.class}: #{e.message}")
    raise # let Solid Queue retry
  end
end
