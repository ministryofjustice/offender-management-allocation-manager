# frozen_string_literal: true

class BankHolidays
  UnsuccessfulRetrievalError = Class.new(StandardError)

  API_URL = 'https://www.gov.uk/bank-holidays.json'
  DEFAULT_GROUP = 'england-and-wales'
  OPEN_TIMEOUT = 2
  READ_TIMEOUT = 5

  def self.dates(group = DEFAULT_GROUP) = new.dates(group)

  def dates(group = DEFAULT_GROUP)
    return [] if data.empty?

    dates = data.dig(group, 'events')&.pluck('date')
    dates.map { |date_string| Date.parse(date_string) }
  end

private

  def data
    @data ||= Rails.cache.fetch('bank-holidays', expires_in: 1.month) do
      uri = URI.parse(API_URL)
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT) do |http|
        http.get(uri.request_uri)
      end

      unless response.is_a?(Net::HTTPOK)
        raise UnsuccessfulRetrievalError, "Retrieval Failed: #{response.message} (#{response.code}) #{response.body}"
      end

      parsed = JSON.parse(response.body)
      unless parsed.is_a?(Hash) && parsed.key?(DEFAULT_GROUP)
        raise UnsuccessfulRetrievalError, "Bank holidays response is missing the '#{DEFAULT_GROUP}' key"
      end

      parsed
    end
  end
end
