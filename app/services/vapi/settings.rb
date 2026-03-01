module Vapi
  module Settings
    module_function

    def api_key
      setting(:api_key)
    end

    def base_url
      setting(:base_url).presence || "https://api.vapi.ai"
    end

    def webhook_secret
      setting(:webhook_secret)
    end

    def assistant_id
      setting(:assistant_id)
    end

    def negotiator_assistant_id
      setting(:negotiator_assistant_id).presence || assistant_id
    end

    def callback_assistant_id
      setting(:callback_assistant_id).presence || assistant_id
    end

    def phone_number_id
      setting(:phone_number_id)
    end

    def setting(key)
      config[key].presence
    end

    def config
      raw = Rails.application.config_for(:vapi)
      raw.is_a?(Hash) ? raw.deep_symbolize_keys : {}
    rescue Errno::ENOENT
      {}
    end
  end
end
