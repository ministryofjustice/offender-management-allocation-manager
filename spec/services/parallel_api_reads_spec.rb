require 'rails_helper'

RSpec.describe ParallelApiReads do
  it 'returns each result by name, in the order given' do
    results = described_class.call(b: -> { 2 }, a: -> { 1 }, c: -> {})

    expect(results.to_a).to eq([[:b, 2], [:a, 1], [:c, nil]])
  end

  it 'overlaps reads on the calling thread and every helper, without borrowing more helpers' do
    helpers = described_class::MAX_HELPERS_PER_CALL
    expect(described_class::POOL).to receive(:post).exactly(helpers).times.and_call_original
    all_started = Concurrent::CountDownLatch.new(helpers + 1)
    read = lambda do
      all_started.count_down
      all_started.wait(2)
    end
    reads = (helpers + 2).times.to_h { [:"read_#{it}", read] }

    expect(described_class.call(**reads).values).to eq([true] * reads.size)
  end

  it 'runs every read on the calling thread when no helper thread is free' do
    allow(described_class::POOL).to receive(:post).and_return(false)

    threads = described_class.call(a: -> { Thread.current }, b: -> { Thread.current })

    expect(threads.values).to all(eq(Thread.current))
  end

  it 'logs the number of helpers declined, not the number requested' do
    allow(described_class::POOL).to receive(:post).and_return(true, false)
    allow(Rails.logger).to receive(:info)

    described_class.call(a: -> { 1 }, b: -> { 2 }, c: -> { 3 })

    expect(Rails.logger).to have_received(:info)
      .with('event=parallel_api_reads_pool_full,reads=3,helpers_requested=2,helpers_declined=1')
  end

  it 'sizes the pool from PARALLEL_API_READS_MAX_THREADS' do
    expect(described_class::POOL.max_length).to eq(Rails.configuration.parallel_api_reads_max_threads)
  end

  it 'runs every read on the calling thread, without reporting a full pool, when the pool size is 0' do
    stub_const('ParallelApiReads::MAX_POOL_THREADS', 0)
    allow(described_class::POOL).to receive(:post)
    allow(Rails.logger).to receive(:info)

    threads = described_class.call(a: -> { Thread.current }, b: -> { Thread.current })

    expect(threads.values).to all(eq(Thread.current))
    expect(described_class::POOL).not_to have_received(:post)
    expect(Rails.logger).not_to have_received(:info).with(/parallel_api_reads_pool_full/)
  end

  # For example, a helper waiting for Rails to reload code in development
  it 'completes without a pool-full warning if an accepted helper never starts' do
    allow(described_class::POOL).to receive(:post).and_return(true)
    allow(Rails.logger).to receive(:info)

    result = Timeout.timeout(2) { described_class.call(a: -> { 1 }, b: -> { 2 }) }

    expect(result).to eq(a: 1, b: 2)
    expect(Rails.logger).not_to have_received(:info).with(/parallel_api_reads_pool_full/)
  end

  it 'works with a logger that has no tags' do
    allow(Rails).to receive(:logger).and_return(Logger.new(nil))

    expect(described_class.call(a: -> { 1 }, b: -> { 2 })).to eq(a: 1, b: 2)
  end

  it 'waits for every read, then raises the first error in the order given' do
    last_read_finished = Concurrent::AtomicBoolean.new

    expect {
      described_class.call(
        a: lambda {
          sleep 0.05
          raise ArgumentError, 'from a'
        },
        b: -> { raise KeyError, 'from b' },
        c: lambda {
          sleep 0.1
          last_read_finished.make_true
        },
      )
    }.to raise_error(ArgumentError, 'from a')

    expect(last_read_finished.value).to be(true)
  end

  it 'runs reads on helper threads inside the Rails executor, with the caller’s log tags' do
    both_started = Concurrent::CountDownLatch.new(2)
    read = lambda do
      both_started.count_down
      both_started.wait(2)

      {
        thread: Thread.current,
        log_tags: Rails.logger.formatter.current_tags.dup,
        executor_active: Rails.application.executor.active?,
      }
    end

    results = Rails.logger.tagged('request-id') { described_class.call(a: read, b: read) }
    helper_result = results.values.find { it[:thread] != Thread.current }

    expect(helper_result).to include(log_tags: ['request-id'], executor_active: true)
  end
end
