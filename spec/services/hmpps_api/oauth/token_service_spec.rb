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

  [false, true].each do |expired|
    it "fetches only once for concurrent reads when the token is #{expired ? 'expired' : 'absent'}" do
      token_service = described_class.instance
      if expired
        token = HmppsApi::Oauth::Token.new(access_token: 'old-token', expires_in: 3600)
        allow(HmppsApi::Oauth::Api).to receive(:fetch_new_auth_token).and_return(token)
        token_service.valid_token
        travel 3600
      end

      new_token = HmppsApi::Oauth::Token.new(access_token: 'new-token', expires_in: 3600)
      fetch_started = Concurrent::Event.new
      release_fetch = Concurrent::Event.new
      allow(HmppsApi::Oauth::Api).to receive(:fetch_new_auth_token) do
        fetch_started.set
        raise 'Token fetch was not released' unless release_fetch.wait(2)

        new_token
      end

      threads = Array.new(5) { Thread.new { token_service.valid_token } }
      expect(fetch_started.wait(2)).to be(true)
      # All callers must have joined the in-flight fetch before it completes.
      Timeout.timeout(2) { Thread.pass until threads.all? { it.status == 'sleep' } }
      release_fetch.set

      expect(threads.map(&:value)).to all(eq(new_token))
      expect(HmppsApi::Oauth::Api).to have_received(:fetch_new_auth_token).exactly(expired ? 2 : 1).times
    ensure
      release_fetch&.set
      threads&.each(&:join)
    end
  end

  it 'shares a failed token fetch with waiting callers and allows a later retry' do
    token_service = described_class.instance
    fetch_started = Concurrent::Event.new
    release_fetch = Concurrent::Event.new
    allow(HmppsApi::Oauth::Api).to receive(:fetch_new_auth_token) do
      fetch_started.set
      raise 'Token fetch was not released' unless release_fetch.wait(2)

      raise Faraday::TimeoutError
    end
    threads = Array.new(5) do
      Thread.new do
        token_service.valid_token
      rescue Faraday::TimeoutError => e
        e
      end
    end
    expect(fetch_started.wait(2)).to be(true)
    Timeout.timeout(2) { Thread.pass until threads.all? { it.status == 'sleep' } }
    release_fetch.set

    expect(threads.map(&:value)).to all(be_a(Faraday::TimeoutError))
    expect(HmppsApi::Oauth::Api).to have_received(:fetch_new_auth_token).once

    token = HmppsApi::Oauth::Token.new(access_token: 'new-token', expires_in: 3600)
    allow(HmppsApi::Oauth::Api).to receive(:fetch_new_auth_token).and_return(token)

    expect(Timeout.timeout(2) { token_service.valid_token }).to eq(token)
  ensure
    release_fetch&.set
    threads&.each(&:join)
  end
end
