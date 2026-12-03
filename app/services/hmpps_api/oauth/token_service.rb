# frozen_string_literal: true

module HmppsApi
  module Oauth
    class TokenService
      include Singleton

      class << self
        delegate :valid_token, :refresh_token!, to: :instance
      end

      def initialize
        @mutex = Mutex.new
      end

      def valid_token
        fetch_if_needed do
          @token.nil? || @token.needs_refresh?
        end
      end

      def refresh_token!(rejected_access_token: nil)
        fetch_if_needed do
          rejected_access_token.nil? || @token.nil? ||
            @token.access_token == rejected_access_token || @token.needs_refresh?
        end
      end

    private

      # Share failures too, rather than queueing an OAuth timeout for each waiter
      def fetch_if_needed
        fetch = false

        pending = @mutex.synchronize do
          if @refresh
            @refresh
          elsif yield
            fetch = true
            @refresh = Concurrent::IVar.new
          else
            return @token
          end
        end

        if fetch
          begin
            token = HmppsApi::Oauth::Api.fetch_new_auth_token
            @mutex.synchronize { @token = token }
            pending.set(token)
          rescue Exception => e # rubocop:disable Lint/RescueException
            pending.fail(e)
          ensure
            @mutex.synchronize { @refresh = nil }
          end
        end

        pending.value!
      end
    end
  end
end
