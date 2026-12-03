# frozen_string_literal: true

# Runs independent, read-only API calls at the same time and returns their
# results by name, in the order given:
#
#   ParallelApiReads.call(
#     alerts: -> { HmppsApi::PrisonAlertsApi.active_alert_labels(offender_no) },
#     keyworker: -> { KeyworkerService.get_keyworker(offender_no) },
#   )
#   # => { alerts: [...], keyworker: ... }
#
# The calling thread runs reads too, and borrows up to MAX_HELPERS_PER_CALL
# threads from a per-process pool. By default, the pool has enough threads for
# every Puma thread to borrow its full share at once. It never waits for a free
# thread: if the pool is busy, the calling thread runs the remaining reads itself
# and logs `event=parallel_api_reads_pool_full`. Set the pool size with
# PARALLEL_API_READS_MAX_THREADS; 0 runs every read on the calling thread.
#
# Reads can run on other threads, so only call APIs from them and only capture
# plain values (such as an offender number or CRN), not ActiveRecord objects or
# objects that wrap them.
#
# Once every read has finished, the first error (in the order given) is raised
# on the calling thread.
#
class ParallelApiReads
  MAX_POOL_THREADS = Rails.configuration.parallel_api_reads_max_threads
  MAX_HELPERS_PER_CALL = Rails.configuration.parallel_api_reads_helpers_per_call

  # Keep the executor outside this reloadable class so development reloads reuse it
  POOL = Rails.application.config.x.parallel_api_reads.pool ||= Concurrent::ThreadPoolExecutor.new(
    name: 'parallel-api-reads',
    max_queue: 0,
    min_threads: 0,
    max_threads: [MAX_POOL_THREADS, 1].max,
    # Never queue work: when every thread is busy, `post` returns false
    synchronous: true,
    fallback_policy: :discard,
  )

  def self.call(**reads)
    new(reads).call
  end

  def initialize(reads)
    @reads = reads
    @outcomes = Concurrent::Map.new
    @reads_finished = Concurrent::CountDownLatch.new(reads.size)
    @pending = Queue.new
    reads.each_key { @pending << it }
    @pending.close
  end

  def call
    start_helpers
    run_pending_reads

    # Wait for the reads, not the helper threads. A helper that hasn't started
    # a read has nothing to finish, and it might be waiting for Rails to reload
    # code in development, which can't happen until this request finishes.
    @reads_finished.wait

    @reads.keys.index_with do |name|
      value, error = @outcomes.fetch(name)
      raise error if error

      value
    end
  end

private

  def start_helpers
    log_tags = current_log_tags
    helper_count = [MAX_HELPERS_PER_CALL, MAX_POOL_THREADS, @reads.size - 1].min

    declined = helper_count.times.count do
      accepted = POOL.post do
        Rails.application.executor.wrap do
          with_log_tags(log_tags) { run_pending_reads }
        end
      end

      !accepted
    end

    report_pool_full(helper_count, declined) if declined.positive?
  end

  # The calling thread runs the reads instead, so this only costs speed
  # If it happens often, increase `PARALLEL_API_READS_MAX_THREADS`
  def report_pool_full(helpers_requested, helpers_declined)
    Rails.logger.info(
      "event=parallel_api_reads_pool_full,reads=#{@reads.size}," \
      "helpers_requested=#{helpers_requested},helpers_declined=#{helpers_declined}"
    )
  end

  def run_pending_reads
    while (name = @pending.pop)
      @outcomes[name] = run(@reads.fetch(name))
      @reads_finished.count_down
    end
  end

  # Errors are re-raised on the calling thread, as if the read had run there
  def run(read)
    [read.call, nil]
  rescue Exception => e # rubocop:disable Lint/RescueException
    [nil, e]
  end

  # Some processes, such as Shoryuken, use a logger without tags
  def current_log_tags
    formatter = Rails.logger.formatter
    formatter.respond_to?(:current_tags) ? formatter.current_tags.dup : []
  end

  # Keep the request's log tags (such as the request ID) on helper threads
  def with_log_tags(tags, &)
    return yield if tags.empty?

    Rails.logger.tagged(*tags, &)
  end
end
