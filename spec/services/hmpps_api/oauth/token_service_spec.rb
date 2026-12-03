require 'rails_helper'

describe HmppsApi::Oauth::TokenService do
  # Ensure that we have a new instance to prevent other specs interfering
  around do |ex|
    Singleton.__init__(described_class)
    ex.run
    Singleton.__init__(described_class)
  end

  it 'returns an unexpired token' do
    unexpired_token = HmppsApi::Oauth::Token.new(access_token: 'xxxxxxxxxxxxxxxxxxxxxxxx', expires_in: 3600)

    allow(HmppsApi::Oauth::Api)
      .to receive(:fetch_new_auth_token)
      .and_return(unexpired_token)

    token_service = described_class.instance

    expect(token_service.valid_token).to eq(unexpired_token)
  end

  it 'fetches a new auth token if it is expired' do
    expired_token = HmppsApi::Oauth::Token.new(access_token: 'xxxxxxxxxxxxxxxxxxxxxxxx', expires_in: 3600)

    allow(HmppsApi::Oauth::Api)
      .to receive(:fetch_new_auth_token)
      .and_return(expired_token)

    token_service = described_class.instance
    token_service.valid_token
    travel 3600

    unexpired_token = HmppsApi::Oauth::Token.new(access_token: 'yyyyyyyyyyyyyyyyyyyyyyyy', expires_in: 3600)
    allow(HmppsApi::Oauth::Api).to receive(:fetch_new_auth_token).and_return(unexpired_token)

    expect(token_service.valid_token).to eq(unexpired_token)
  end

  it 'can refresh the token explicitly' do
    current_token = HmppsApi::Oauth::Token.new(access_token: 'xxxxxxxxxxxxxxxxxxxxxxxx', expires_in: 3600)
    refreshed_token = HmppsApi::Oauth::Token.new(access_token: 'yyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyy', expires_in: 3600)

    allow(HmppsApi::Oauth::Api)
      .to receive(:fetch_new_auth_token)
      .and_return(current_token, refreshed_token)

    token_service = described_class.instance

    expect(token_service.valid_token).to eq(current_token)
    expect(token_service.refresh_token!).to eq(refreshed_token)
    expect(token_service.valid_token).to eq(refreshed_token)
  end

  it 'only refreshes once for callers rejected with the same token' do
    old_token = HmppsApi::Oauth::Token.new(access_token: 'xxxxxxxxxxxxxxxxxxxxxxxx', expires_in: 3600)
    new_token = HmppsApi::Oauth::Token.new(access_token: 'yyyyyyyyyyyyyyyyyyyyyyyy', expires_in: 3600)
    allow(HmppsApi::Oauth::Api).to receive(:fetch_new_auth_token).and_return(old_token, new_token)

    token_service = described_class.instance
    token_service.valid_token

    2.times do
      expect(token_service.refresh_token!(rejected_access_token: old_token.access_token)).to eq(new_token)
    end
    expect(HmppsApi::Oauth::Api).to have_received(:fetch_new_auth_token).twice
  end

  describe 'when several callers need a token at the same time' do
    let(:token_service) { described_class.instance }

    def call_concurrently(&block)
      Array.new(5) { Thread.new(&block) }.map(&:value)
    end

    # The delay keeps the first fetch in progress while the other callers arrive
    def stub_slow_fetch(&outcome)
      allow(HmppsApi::Oauth::Api).to receive(:fetch_new_auth_token) do
        sleep 0.1
        outcome.call
      end
    end

    it 'fetches a single token and shares it' do
      token = HmppsApi::Oauth::Token.new(access_token: 'xxxxxxxxxxxxxxxxxxxxxxxx', expires_in: 3600)
      stub_slow_fetch { token }

      expect(call_concurrently { token_service.valid_token }).to all(eq(token))
      expect(HmppsApi::Oauth::Api).to have_received(:fetch_new_auth_token).once
    end

    it 'shares a failed fetch with them, and a later caller can try again' do
      stub_slow_fetch { raise Faraday::TimeoutError }

      results = call_concurrently do
        token_service.valid_token
      rescue Faraday::TimeoutError => e
        e
      end

      expect(results).to all(be_a(Faraday::TimeoutError))
      expect(HmppsApi::Oauth::Api).to have_received(:fetch_new_auth_token).once

      token = HmppsApi::Oauth::Token.new(access_token: 'xxxxxxxxxxxxxxxxxxxxxxxx', expires_in: 3600)
      allow(HmppsApi::Oauth::Api).to receive(:fetch_new_auth_token).and_return(token)
      expect(token_service.valid_token).to eq(token)
    end
  end
end
