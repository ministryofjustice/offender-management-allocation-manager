require 'rails_helper'

describe HmppsApi::Client do
  let(:api_host) { Rails.configuration.prison_api_host }
  let(:client) { described_class.new(api_host) }
  let(:token_service) { HmppsApi::Oauth::TokenService }
  let(:access_token) { "access_token" }
  let(:valid_token) { HmppsApi::Oauth::Token.new(access_token: access_token) }

  let(:auth_header) do
    {
      headers: {
        'Authorization': "Bearer #{access_token}"
      }
    }
  end

  before do
    allow(token_service).to receive(:valid_token).and_return(valid_token)
    allow(token_service).to receive(:refresh_token!).and_return(valid_token)
    allow(Rails.logger).to receive(:warn)
  end

  describe 'with a valid request' do
    it 'sets the Authorization header' do
      WebMock.stub_request(:get, /\w/).to_return(body: '{}')

      username = 'MOIC_POM'
      route = "/api/users/#{username}"
      client.get(route)

      expect(WebMock).to have_requested(:get, /\w/)
        .with(auth_header)
    end
  end

  describe 'when a HTTP error response is received' do
    let(:status) { nil }
    let(:route) { '/api/endpoint' }

    before do
      WebMock.stub_request(:get, api_host + route)
        .to_return(status: status)
    end

    describe 'a 401 error' do
      let(:status) { 401 }

      it 'raises a HmppsApi::Error::Unauthorized error' do
        expect { client.get(route) }
          .to raise_error(HmppsApi::Error::Unauthorized)
      end

      context 'when a refreshed token resolves the request' do
        let(:refreshed_access_token) { 'refreshed_access_token' }
        let(:refreshed_token) { HmppsApi::Oauth::Token.new(access_token: refreshed_access_token) }

        before do
          allow(token_service).to receive(:valid_token).and_return(valid_token, refreshed_token)
          allow(token_service).to receive(:refresh_token!).and_return(refreshed_token)
          WebMock.stub_request(:get, api_host + route)
            .to_return({ status: 401 }, { status: 200, body: '{}' })
        end

        it 'retries with a refreshed token' do
          expect(client.get(route)).to eq({})
          expect(token_service).to have_received(:refresh_token!).once
          expect(Rails.logger).to have_received(:warn).with(
            'event=hmpps_api_retry_refresh_token,method=GET,route=/api/endpoint,retry_count=0'
          ).once
          expect(WebMock).to have_requested(:get, api_host + route)
            .with(headers: { 'Authorization' => "Bearer #{access_token}" }).once
          expect(WebMock).to have_requested(:get, api_host + route)
            .with(headers: { 'Authorization' => "Bearer #{refreshed_access_token}" }).once
        end
      end
    end

    describe 'a 4xx error' do
      let(:status) { 403 }

      it 'raises a Faraday::ClientError error' do
        expect { client.get(route) }
          .to raise_error(Faraday::ClientError)
        expect(WebMock).to have_requested(:get, api_host + route).once
      end
    end

    describe '404 Not Found' do
      let(:status) { 404 }

      it 'raises a Faraday::ResourceNotFound error' do
        expect { client.get(route) }
          .to raise_error(Faraday::ResourceNotFound)
      end
    end

    describe 'a 5xx error' do
      let(:status) { 500 }

      it 'raises the correct error' do
        expect { client.get(route) }
          .to raise_error(Faraday::ServerError)
      end
    end
  end

  describe 'when the request times out' do
    let(:route) { '/api/endpoint' }

    before do
      WebMock.stub_request(:get, api_host + route)
        .to_timeout
    end

    it 'logs the failed request details after retries are exhausted' do
      expect { client.get(route) }.to raise_error(Faraday::TimeoutError)
      expect(Rails.logger).to have_received(:warn)
        .with(include('event=hmpps_api_request_failed,reason=Faraday::TimeoutError,method=GET,route=/api/endpoint'))
        .once
    end
  end

  describe 'concurrent unauthorized requests' do
    around do |example|
      Singleton.__init__(HmppsApi::Oauth::TokenService)
      example.run
    ensure
      Singleton.__init__(HmppsApi::Oauth::TokenService)
    end

    it 'shares one token refresh across requests rejected with the same token' do
      old_token = HmppsApi::Oauth::Token.new(access_token: 'old-token', expires_in: 3600)
      new_token = HmppsApi::Oauth::Token.new(access_token: 'new-token', expires_in: 3600)
      allow(token_service).to receive(:valid_token).and_call_original
      allow(token_service).to receive(:refresh_token!).and_call_original
      allow(HmppsApi::Oauth::Api).to receive(:fetch_new_auth_token).and_return(old_token, new_token)
      token_service.valid_token

      all_rejected = Concurrent::CountDownLatch.new(5)
      routes = 5.times.map { "/api/concurrent/#{it}" }
      routes.each do |route|
        stub_request(:get, api_host + route).with(headers: { 'Authorization' => 'Bearer old-token' }).to_return do
          all_rejected.count_down
          raise 'Requests did not overlap' unless all_rejected.wait(2)

          { status: 401 }
        end
        stub_request(:get, api_host + route).with(headers: { 'Authorization' => 'Bearer new-token' })
          .to_return(body: '{"found":true}')
      end

      reads = routes.each_with_index.to_h do |route, index|
        [:"read_#{index}", -> { described_class.new(api_host).get(route, cache: false) }]
      end

      expect(ParallelApiReads.call(**reads).values).to all(eq('found' => true))
      expect(HmppsApi::Oauth::Api).to have_received(:fetch_new_auth_token).twice
    end
  end

  describe 'when a timeout is transient' do
    let(:route) { '/api/endpoint' }

    before do
      WebMock.stub_request(:get, api_host + route)
        .to_raise(Faraday::TimeoutError.new('request timed out')).then
        .to_return(status: 200, body: '{}')
    end

    it 'retries and logs the retry event' do
      expect(client.get(route)).to eq({})
      expect(WebMock).to have_requested(:get, api_host + route).twice
      expect(Rails.logger).to have_received(:warn)
        .with(include('event=hmpps_api_retry,reason=Faraday::TimeoutError,method=GET,route=/api/endpoint'))
        .once
    end
  end

  describe 'request logging' do
    let(:route) { '/api/endpoint?access_token=route-secret' }

    before do
      allow(Rails.logger).to receive(:info)
      allow(Rails.logger).to receive(:error)
    end

    [403, 502].each do |status|
      it "omits query strings and bodies from explicit logs for HTTP #{status} errors" do
        stub_request(:post, api_host + route).with(body: '{"password":"body-secret"}').to_return(status:)

        expect { client.post(route, { password: 'body-secret' }) }.to raise_error(Faraday::Error)
        [:info, :warn, :error].each do |level|
          expect(Rails.logger).not_to have_received(level).with(include('route-secret'))
          expect(Rails.logger).not_to have_received(level).with(include('body-secret'))
        end
      end
    end

    it 'omits query strings from cache and instrumentation logs on success' do
      stub_request(:get, api_host + route).to_return(body: '{"found":true}')

      2.times { expect(client.get(route)).to eq('found' => true) }

      expect(Rails.logger).to have_received(:info).with(include('route=/api/endpoint,event=cache_hit')).once
      expect(Rails.logger).to have_received(:info).with(match(/\] GET \/api\/endpoint \(/)).once
      expect(Rails.logger).not_to have_received(:info).with(include('route-secret'))
    end

    it 'omits query strings from the final unauthorized log' do
      stub_request(:get, api_host + route).to_return(status: 401)

      expect { client.get(route) }.to raise_error(HmppsApi::Error::Unauthorized)
      expect(Rails.logger).to have_received(:error).with(include('route=/api/endpoint')).once
      expect(Rails.logger).not_to have_received(:error).with(include('route-secret'))
    end

    it 'omits query strings from final timeout logs' do
      stub_request(:get, api_host + route).to_timeout

      expect { client.get(route) }.to raise_error(Faraday::TimeoutError)
      expect(Rails.logger).not_to have_received(:warn).with(include('route-secret'))
    end
  end

  describe 'configuration' do
    it 'uses the shared HMPPS API timeout settings' do
      connection = client.instance_variable_get(:@connection)

      expect(connection.options.open_timeout).to eq(Rails.configuration.hmpps_api_open_timeout_seconds)
      expect(connection.options.timeout).to eq(Rails.configuration.hmpps_api_timeout_seconds)
    end

    [[], [:post]].each do |extra_methods|
      it "configures the retry policy with extra methods #{extra_methods.inspect}" do
        expect(Faraday::Retry::Middleware).to receive(:new).with(
          anything,
          hash_including(
            max: 3, interval: 0.05, interval_randomness: 0.5, backoff_factor: 2, max_interval: 5,
            retry_statuses: [502],
            methods: Faraday::Retry::Middleware::IDEMPOTENT_METHODS + extra_methods,
            exceptions: Faraday::Retry::Middleware::DEFAULT_EXCEPTIONS +
              [Faraday::ConnectionFailed, Faraday::UnauthorizedError]
          )
        ).and_call_original
        stub_request(:get, "#{api_host}/api/endpoint").to_return(body: '{}')

        described_class.new(api_host, extra_retry_methods: extra_methods).get('/api/endpoint')
      end
    end
  end

  describe 'retry policy' do
    let(:route) { '/api/endpoint' }
    let(:body) { { prisonerNumbers: ['A1234BC'] } }

    it 'retries a transient 502 response' do
      stub_request(:get, api_host + route).to_return(status: 502).then.to_return(body: '{"found":true}')

      expect(client.get(route)).to eq('found' => true)
      expect(WebMock).to have_requested(:get, api_host + route).twice
      expect(Rails.logger).to have_received(:warn).with(
        "event=hmpps_api_retry,reason=Faraday::RetriableResponse,method=GET,route=#{route}," \
        "status=502,retry_count=0,open_timeout_seconds=#{Rails.configuration.hmpps_api_open_timeout_seconds}," \
        "timeout_seconds=#{Rails.configuration.hmpps_api_timeout_seconds}"
      ).once
      expect(Rails.logger).not_to have_received(:warn).with(include('event=hmpps_api_request_failed,'))
    end

    it 'propagates and logs a final 502 without caching the failure' do
      stub_request(:get, api_host + route).to_return(status: 502, body: '{"error":"bad gateway"}')

      expect { client.get(route) }.to raise_error(Faraday::ServerError) { |e| expect(e.response_status).to eq(502) }
      expect(Rails.logger).to have_received(:warn).with(
        include('event=hmpps_api_request_failed,reason=Faraday::ServerError,method=GET,route=/api/endpoint,status=502,')
      ).once
      stub_request(:get, api_host + route).to_return(body: '{"found":true}')
      expect(client.get(route)).to eq('found' => true)
    end

    it 'does not retry a 502 response for POST by default' do
      stub_request(:post, api_host + route).to_return(status: 502)

      expect { client.post(route, body) }.to raise_error(Faraday::ServerError)
      expect(WebMock).to have_requested(:post, api_host + route).once
    end

    it 'preserves the body when retrying an explicitly enabled POST after a 502' do
      client = described_class.new(api_host, extra_retry_methods: [:post])
      stub_request(:post, api_host + route).with(body: body.to_json)
        .to_return(status: 502, body: '{"error":"bad gateway"}').then.to_return(body: '{"found":true}')

      expect(client.post(route, body)).to eq('found' => true)
      expect(WebMock).to have_requested(:post, api_host + route).with(body: body.to_json).twice
    end

    it 'preserves the JSON body and query parameters when explicitly retrying POST requests' do
      client = described_class.new(api_host, extra_retry_methods: [:post])
      url = "#{api_host}#{route}?movementTypes=ADM&movementTypes=TRN"
      stub_request(:post, url).with(body: body.to_json)
        .to_timeout.then.to_return(status: 200, body: '{"found":true}')

      expect(client.post(route, body, queryparams: { movementTypes: %w[ADM TRN] })).to eq('found' => true)
      expect(WebMock).to have_requested(:post, url).with(body: body.to_json).twice
    end

    it 'keeps repeated query parameters and caller-supplied headers' do
      url = "#{api_host}#{route}?movementTypes=ADM&movementTypes=TRN"
      stub_request(:get, url).with(headers: { 'Page-Limit' => '100' }).to_return(body: '{}')

      expect(client.get(route, queryparams: { movementTypes: %w[ADM TRN] },
                               extra_headers: { 'Page-Limit' => 100 })).to eq({})
    end

    {
      429 => Faraday::ClientError,
      500 => Faraday::ServerError,
    }.each do |status, error|
      it "raises #{error} for HTTP #{status} without adding retries" do
        stub_request(:get, api_host + route).to_return(status:)

        expect { client.get(route) }.to raise_error(error) { |e| expect(e.response_status).to eq(status) }
        expect(WebMock).to have_requested(:get, api_host + route).once
      end
    end
  end

  describe '#raw_get' do
    it 'returns non-JSON response bodies unchanged' do
      stub_request(:get, "#{api_host}/document").to_return(body: 'plain text')

      expect(client.raw_get('/document')).to eq('plain text')
    end
  end

  describe 'instance method' do
    let(:route) { '/api/some/endpoint' }
    let(:stub_url) { api_host + route }
    let(:response_body) { '{"key": "value", "success": true}' }

    shared_examples 'handles JSON response' do
      it 'decodes the response JSON' do
        expect(response).to be_a(Hash)
        expect(response).to eq JSON.parse(response_body)
      end
    end

    def perform_cached_request(http_method, route, request_body = nil)
      case http_method
      when :get
        client.get(route, cache: true)
      when :post
        client.post(route, request_body, cache: true)
      when :put
        client.put(route, request_body)
      else
        raise ArgumentError, "Unsupported method: #{http_method}"
      end
    end

    shared_examples 'does not cache empty-like response' do
      before do
        WebMock.reset!
        WebMock.stub_request(http_method, stub_url)
               .to_return(status: empty_status, body: empty_body, headers: empty_headers)
      end

      it 'does not cache the response' do
        3.times do
          if expect_parse_error
            expect { perform_cached_request(http_method, route, request_body) }
              .to raise_error(JSON::ParserError)
          else
            perform_cached_request(http_method, route, request_body)
          end
        end

        expect(a_request(http_method, stub_url)).to have_been_made.times(3)
      end
    end

    describe '#get' do
      let(:response) do
        client.get(route)
      end

      before do
        WebMock.stub_request(:get, stub_url)
          .to_return(body: response_body)

        # Trigger the request
        response
      end

      it 'performs an authenticated GET request' do
        expect(WebMock).to have_requested(:get, stub_url)
          .with(auth_header)
      end

      include_examples 'handles JSON response'

      describe 'request caching' do
        let(:memory_store) { ActiveSupport::Cache.lookup_store(:memory_store) }

        before do
          # Set up a cache store for these tests
          allow(Rails).to receive(:cache).and_return(memory_store)
          Rails.cache.clear
          WebMock.reset_executed_requests!
        end

        it 'caches responses by default' do
          5.times { client.get(route) }
          expect(a_request(:get, stub_url)).to have_been_made.once
        end

        context 'with cache: true' do
          it 'caches responses' do
            5.times { client.get(route, cache: true) }
            expect(a_request(:get, stub_url)).to have_been_made.once
          end

          it 'logs when serving a cached response' do
            allow(Rails.logger).to receive(:info)

            2.times { client.get(route, cache: true) }

            expect(Rails.logger).to have_received(:info)
              .with(include('method=GET,route=/api/some/endpoint,event=cache_hit'))
              .once
          end

          it 'logs a cache miss before writing to cache' do
            allow(Rails.logger).to receive(:info)

            client.get(route, cache: true)

            expect(Rails.logger).to have_received(:info)
              .with(include('method=GET,route=/api/some/endpoint,event=cache_miss'))
              .once
          end
        end

        context 'with cache: false' do
          it 'does not cache responses' do
            5.times { client.get(route, cache: false) }
            expect(a_request(:get, stub_url)).to have_been_made.times(5)
          end

          it 'logs when cache is disabled' do
            allow(Rails.logger).to receive(:info)

            client.get(route, cache: false)

            expect(Rails.logger).to have_received(:info)
              .with(include('method=GET,route=/api/some/endpoint,event=cache_disabled'))
              .once
          end
        end

        context 'when the response is 204' do
          let(:http_method) { :get }
          let(:empty_status) { 204 }
          let(:empty_body) { '' }
          let(:empty_headers) { {} }
          let(:expect_parse_error) { false }
          let(:request_body) { nil }

          include_examples 'does not cache empty-like response'
        end

        context 'when the response JSON is empty' do
          let(:http_method) { :get }
          let(:empty_status) { 200 }
          let(:empty_body) { '[]' }
          let(:empty_headers) { { 'Content-Type' => 'application/json' } }
          let(:expect_parse_error) { false }
          let(:request_body) { nil }

          include_examples 'does not cache empty-like response'
        end

        context 'when the response body is blank non-JSON' do
          let(:http_method) { :get }
          let(:empty_status) { 200 }
          let(:empty_body) { " \n\t" }
          let(:empty_headers) { { 'Content-Type' => 'text/plain' } }
          let(:expect_parse_error) { true }
          let(:request_body) { nil }

          include_examples 'does not cache empty-like response'
        end
      end
    end

    describe '#post' do
      let(:request_body) { { id: 123, someKey: 'Some value' } }
      let(:response) do
        client.post(route, request_body)
      end

      before do
        WebMock.stub_request(:post, stub_url)
          .to_return(body: response_body)

        # Trigger the request
        response
      end

      it 'performs an authenticated POST request' do
        expect(WebMock).to have_requested(:post, stub_url)
          .with(auth_header)
      end

      it 'encodes the request body as JSON' do
        expect(WebMock).to have_requested(:post, stub_url)
          .with(
            headers: {
              'Content-Type': 'application/json'
            },
            body: request_body.to_json
          )
      end

      include_examples 'handles JSON response'

      describe 'request caching' do
        let(:memory_store) { ActiveSupport::Cache.lookup_store(:memory_store) }

        before do
          # Set up a cache store for these tests
          allow(Rails).to receive(:cache).and_return(memory_store)
          Rails.cache.clear
          WebMock.reset_executed_requests!
        end

        it 'does not cache responses by default' do
          5.times { client.post(route, request_body) }
          expect(a_request(:post, stub_url)).to have_been_made.times(5)
        end

        context 'with cache: true' do
          it 'caches responses' do
            5.times { client.post(route, request_body, cache: true) }
            expect(a_request(:post, stub_url)).to have_been_made.once
          end

          it 'logs when serving a cached response' do
            allow(Rails.logger).to receive(:info)

            2.times { client.post(route, request_body, cache: true) }

            expect(Rails.logger).to have_received(:info)
              .with(include('method=POST,route=/api/some/endpoint,event=cache_hit'))
              .once
          end

          it 'logs a cache miss before writing to cache' do
            allow(Rails.logger).to receive(:info)

            client.post(route, request_body, cache: true)

            expect(Rails.logger).to have_received(:info)
              .with(include('method=POST,route=/api/some/endpoint,event=cache_miss'))
              .once
          end
        end

        context 'with cache: false' do
          it 'does not cache responses' do
            5.times { client.post(route, request_body, cache: false) }
            expect(a_request(:post, stub_url)).to have_been_made.times(5)
          end

          it 'logs when cache is disabled' do
            allow(Rails.logger).to receive(:info)

            client.post(route, request_body, cache: false)

            expect(Rails.logger).to have_received(:info)
              .with(include('method=POST,route=/api/some/endpoint,event=cache_disabled'))
              .once
          end
        end

        context 'when the response is 204' do
          let(:http_method) { :post }
          let(:empty_status) { 204 }
          let(:empty_body) { '' }
          let(:empty_headers) { {} }
          let(:expect_parse_error) { true }

          include_examples 'does not cache empty-like response'
        end

        context 'when the response JSON is empty' do
          let(:http_method) { :post }
          let(:empty_status) { 200 }
          let(:empty_body) { '{}' }
          let(:empty_headers) { { 'Content-Type' => 'application/json' } }
          let(:expect_parse_error) { false }

          include_examples 'does not cache empty-like response'
        end

        context 'when the response body is blank non-JSON' do
          let(:http_method) { :post }
          let(:empty_status) { 200 }
          let(:empty_body) { " \n\t" }
          let(:empty_headers) { { 'Content-Type' => 'text/plain' } }
          let(:expect_parse_error) { true }

          include_examples 'does not cache empty-like response'
        end
      end
    end

    describe '#put' do
      let(:request_body) { { id: 123, someKey: 'Some value' } }
      let(:response) do
        client.put(route, request_body)
      end

      before do
        WebMock.stub_request(:put, stub_url)
          .to_return(body: response_body)

        # Trigger the request
        response
      end

      it 'performs an authenticated PUT request' do
        expect(WebMock).to have_requested(:put, stub_url)
          .with(auth_header)
      end

      it 'encodes the request body as JSON' do
        expect(WebMock).to have_requested(:put, stub_url)
          .with(
            headers: {
              'Content-Type': 'application/json'
            },
            body: request_body.to_json
          )
      end

      include_examples 'handles JSON response'

      describe 'request caching' do
        let(:memory_store) { ActiveSupport::Cache.lookup_store(:memory_store) }

        before do
          allow(Rails).to receive(:cache).and_return(memory_store)
          Rails.cache.clear
          WebMock.reset_executed_requests!
        end

        context 'with a non-empty response' do
          it 'does not cache responses' do
            3.times { client.put(route, request_body) }
            expect(a_request(:put, stub_url)).to have_been_made.times(3)
          end
        end

        context 'with an empty response' do
          let(:http_method) { :put }
          let(:empty_status) { 200 }
          let(:empty_body) { '{}' }
          let(:empty_headers) { { 'Content-Type' => 'application/json' } }
          let(:expect_parse_error) { false }

          include_examples 'does not cache empty-like response'
        end

        context 'with a blank non-JSON response' do
          let(:http_method) { :put }
          let(:empty_status) { 200 }
          let(:empty_body) { " \n\t" }
          let(:empty_headers) { { 'Content-Type' => 'text/plain' } }
          let(:expect_parse_error) { true }

          include_examples 'does not cache empty-like response'
        end
      end
    end

    describe '#delete' do
      before do
        WebMock.stub_request(:delete, stub_url)
          .to_return(status: 200)

        client.delete(route)
      end

      it 'performs an authenticated DELETE request' do
        expect(WebMock).to have_requested(:delete, stub_url)
          .with(auth_header)
      end
    end
  end

  describe 'request caching' do
    let(:memory_store) { ActiveSupport::Cache.lookup_store(:memory_store) }

    let(:base_request) do
      {
        root: 'https://example.com',
        route: '/some/endpoint',
        queryparams: {},
        extra_headers: {},
        body: nil,
        # HTTP methods to test caching for – we support caching both GET and POST requests
        methods: [:get, :post],
      }
    end

    # Helper to send a request
    def send_request(req)
      client = described_class.new(req[:root])

      if req[:method] == :get
        client.get(req[:route], queryparams: req[:queryparams], extra_headers: req[:extra_headers])
      else
        client.post(req[:route], req[:body],
                    queryparams: req[:queryparams], extra_headers: req[:extra_headers], cache: true)
      end
    end

    before do
      # Set up a cache store for these tests
      allow(Rails).to receive(:cache).and_return(memory_store)
      Rails.cache.clear

      # Stub all HTTP requests and return a unique response for each
      counter = 0
      WebMock.stub_request(:any, /.*/)
             .to_return { |_req| { body: ["Response #{counter += 1}"].to_json } }

      # Warm up the cache by sending each request once
      requests.each do |req|
        send_request(req)
      end
    end

    context 'when the requests are different' do
      # An array of requests to send – each one differing slightly
      let(:requests) do
        requests = [
          # A base request
          base_request,

          # Change the Root URL (e.g. API hostname)
          base_request.merge(root: 'https://some-other-hostname.com'),

          # Change the route (e.g. API endpoint)
          base_request.merge(route: '/a/different/endpoint'),

          # Change the query string parameters
          base_request.merge(queryparams: { movementTypes: %w[one two] }),

          # Send additional headers
          base_request.merge(extra_headers: { 'Page-Limit' => 100 }),

          # Send something in the request body – this is only supported for POST requests
          base_request.merge(body: ['a json array', 'in the request body'], methods: [:post]),
        ]

        # Make one request for each HTTP method (GET, POST)
        get_requests = requests.select { |req| req[:methods].include?(:get) }.map { |req| req.merge(method: :get) }
        post_requests = requests.select { |req| req[:methods].include?(:post) }.map { |req| req.merge(method: :post) }

        get_requests + post_requests
      end

      it 'caches them independently' do
        # Perform each request and keep the response
        responses = requests.map do |req|
          send_request(req)
        end

        expected_responses = (1..requests.length).map { |n| ["Response #{n}"] }

        # Expect: Response 1, Response 2, Response 3, etc...
        expect(responses).to eq(expected_responses)

        # Unique responses mean each request was cached independently - they didn't share a cache
        expect(responses.count).to eq(responses.uniq.count)
      end
    end

    context 'when the requests are the same' do
      # An array of 5 identical GET requests
      let(:requests) do
        [base_request.merge(method: :get)] * 5
      end

      it 'reuses the existing cache' do
        # Perform each request and keep the response
        responses = requests.map do |req|
          send_request(req)
        end

        # Expect cached "Response 1" to be returned 5 times
        expect(responses).to eq([['Response 1']] * 5)

        # Expect only 1 unique response – subsequent requests get the cached response
        expect(responses.uniq.count).to eq(1)
      end
    end
  end

  describe 'expiring cache' do
    let(:memory_store) { ActiveSupport::Cache.lookup_store(:memory_store) }
    let(:route) { '/api/some/endpoint' }
    let(:stub_url) { api_host + route }
    let(:response_body) { '{"key": "value"}' }

    before do
      allow(Rails).to receive(:cache).and_return(memory_store)
      Rails.cache.clear
      WebMock.stub_request(:get, stub_url).to_return(body: response_body)
    end

    it 'removes the cached response for a request' do
      # Prime the cache
      client.get(route)
      expect(a_request(:get, stub_url)).to have_been_made.once

      # Expire the cache
      client.expire_cache_key(:get, route)

      # Next request should hit the API again
      client.get(route)
      expect(a_request(:get, stub_url)).to have_been_made.twice
    end
  end

  describe '#cacheable_response?' do
    subject(:cacheable_response) { client.send(:cacheable_response?, response) }

    shared_examples 'is cacheable' do
      it { is_expected.to be(true) }
    end

    shared_examples 'is not cacheable' do
      it { is_expected.to be(false) }
    end

    context 'when status is 204' do
      let(:response) do
        instance_double(Faraday::Response,
                        status: 204,
                        body: '{"key":"value"}',
                        headers: { 'content-type' => 'application/json' })
      end

      include_examples 'is not cacheable'
    end

    context 'when body is blank whitespace' do
      let(:response) do
        instance_double(Faraday::Response,
                        status: 200,
                        body: " \n\t",
                        headers: { 'content-type' => 'text/plain' })
      end

      include_examples 'is not cacheable'
    end

    context 'when JSON body is an empty object' do
      let(:response) do
        instance_double(Faraday::Response,
                        status: 200,
                        body: '{}',
                        headers: { 'content-type' => 'application/json' })
      end

      include_examples 'is not cacheable'
    end

    context 'when JSON body is an empty array' do
      let(:response) do
        instance_double(Faraday::Response,
                        status: 200,
                        body: '[]',
                        headers: { 'content-type' => 'application/json' })
      end

      include_examples 'is not cacheable'
    end

    context 'when JSON body is non-empty' do
      let(:response) do
        instance_double(Faraday::Response,
                        status: 200,
                        body: '{"key":"value"}',
                        headers: { 'content-type' => 'application/json' })
      end

      include_examples 'is cacheable'
    end

    context 'when non-JSON body is non-empty' do
      let(:response) do
        instance_double(Faraday::Response,
                        status: 200,
                        body: 'ok',
                        headers: { 'content-type' => 'text/plain' })
      end

      include_examples 'is cacheable'
    end
  end
end
