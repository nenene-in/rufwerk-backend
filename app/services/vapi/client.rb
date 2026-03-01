require "net/http"
require "uri"
require "json"

module Vapi
  class Client
    def initialize(api_key: ENV["VAPI_API_KEY"], base_url: ENV.fetch("VAPI_BASE_URL", "https://api.vapi.ai"))
      @api_key = api_key
      @base_url = base_url
    end

    def create_call(payload)
      post_json("/call", payload)
    end

    def get_call(call_id)
      get_json("/call/#{call_id}")
    end

    private

    attr_reader :api_key, :base_url

    def post_json(path, payload)
      raise ArgumentError, "missing VAPI_API_KEY" if api_key.blank?

      uri = build_uri(path)
      request = Net::HTTP::Post.new(uri)
      request["Authorization"] = "Bearer #{api_key}"
      request["Content-Type"] = "application/json"
      request.body = JSON.generate(payload)

      execute_request(uri, request)
    end

    def get_json(path)
      raise ArgumentError, "missing VAPI_API_KEY" if api_key.blank?

      uri = build_uri(path)
      request = Net::HTTP::Get.new(uri)
      request["Authorization"] = "Bearer #{api_key}"

      execute_request(uri, request)
    end

    def execute_request(uri, request)
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https") do |http|
        http.request(request)
      end

      body = parse_json_body(response.body)
      return body if response.is_a?(Net::HTTPSuccess)

      raise "[vapi_client] status=#{response.code} body=#{body}"
    end

    def build_uri(path)
      normalized_base = base_url.end_with?("/") ? base_url : "#{base_url}/"
      URI.join(normalized_base, path.sub(%r{\A/}, ""))
    end

    def parse_json_body(body)
      return {} if body.blank?

      JSON.parse(body)
    rescue JSON::ParserError
      { "raw_body" => body }
    end
  end
end
