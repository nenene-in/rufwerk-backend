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

    def list_resources(path)
      get_json(path)
    end

    def get_resource(path, id)
      get_json("#{path}/#{id}")
    end

    def create_resource(path, payload)
      post_json(path, payload)
    end

    def update_resource(path, id, payload)
      put_json("#{path}/#{id}", payload)
    rescue RuntimeError => e
      raise unless e.message.include?("status=405")

      patch_json("#{path}/#{id}", payload)
    end

    private

    attr_reader :api_key, :base_url

    def put_json(path, payload)
      execute_json_request(Net::HTTP::Put, path, payload)
    end

    def patch_json(path, payload)
      execute_json_request(Net::HTTP::Patch, path, payload)
    end

    def post_json(path, payload)
      execute_json_request(Net::HTTP::Post, path, payload)
    end

    def get_json(path)
      execute_request(Net::HTTP::Get, path)
    end

    def execute_json_request(http_klass, path, payload)
      raise ArgumentError, "missing VAPI_API_KEY" if api_key.blank?

      uri = build_uri(path)
      request = http_klass.new(uri)
      request["Authorization"] = "Bearer #{api_key}"
      request["Content-Type"] = "application/json"
      request.body = JSON.generate(payload)

      execute_request_raw(uri, request)
    end

    def execute_request(http_klass, path)
      raise ArgumentError, "missing VAPI_API_KEY" if api_key.blank?

      uri = build_uri(path)
      request = http_klass.new(uri)
      request["Authorization"] = "Bearer #{api_key}"

      execute_request_raw(uri, request)
    end

    def execute_request_raw(uri, request)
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
