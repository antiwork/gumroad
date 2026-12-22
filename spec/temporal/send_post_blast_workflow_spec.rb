# frozen_string_literal: true

require "spec_helper"
require "temporalio/testing"
require "temporalio/worker"

describe SendPostBlastWorkflow do
  around do |example|
    Temporalio::Testing::WorkflowEnvironment.start_local do |env|
      @env = env
      example.run
    end
  end

  let(:blast_id) { 42 }
  let(:workflow_id) { "test-#{SecureRandom.uuid}" }

  let(:fake_load) do
    Class.new(Temporalio::Activity::Definition) do
      activity_name SendPostBlastWorkflow::LOAD_AUDIENCE_ACTIVITY
      attr_reader :calls

      def initialize(result)
        @result = result
        @calls = 0
      end

      def execute(_blast_id)
        @calls += 1
        raise @result if @result.is_a?(Exception)

        @result
      end
    end
  end

  let(:fake_admit) do
    Class.new(Temporalio::Activity::Definition) do
      activity_name SendPostBlastWorkflow::ADMIT_ACTIVITY
      attr_reader :calls

      def initialize(deferrals = [])
        @deferrals = deferrals
        @calls = 0
      end

      def execute(_blast_id, _recipient_count)
        @calls += 1
        @deferrals.shift&.then { (Time.now.utc + _1).iso8601(3) }
      end
    end
  end

  let(:fake_chunk) do
    Class.new(Temporalio::Activity::Definition) do
      activity_name SendPostBlastWorkflow::SEND_CHUNK_ACTIVITY
      activity_cancel_raise false
      attr_reader :sent, :canceled

      # A chunk in `failing` fails for good; one in `ending` reports the blast ended; one in `hanging`
      # sends until it is canceled.
      def initialize(failing: [], ending: [], hanging: [])
        @failing = failing
        @ending = ending
        @hanging = hanging
        @sent = []
        @canceled = []
        @lock = Mutex.new
      end

      def execute(_blast_id, offset, limit, _resume_at = nil)
        context = Temporalio::Activity::Context.current
        if @hanging.include?(offset)
          until context.cancellation.canceled?
            context.heartbeat
            sleep 0.1
          end
          @lock.synchronize { @canceled << offset }
          raise Temporalio::Error::CanceledError, "canceled"
        end
        raise Temporalio::Error::ApplicationError.new("provider down", non_retryable: true) if @failing.include?(offset)
        raise Temporalio::Error::ApplicationError.new("post removed", type: SendPostBlastWorkflow::ENDED_ERROR_TYPE, non_retryable: true) if @ending.include?(offset)

        @lock.synchronize { @sent << [offset, limit] }
      end
    end
  end

  let(:fake_finish) do
    Class.new(Temporalio::Activity::Definition) do
      activity_name SendPostBlastWorkflow::FINISH_ACTIVITY
      attr_reader :calls

      def initialize
        @calls = 0
      end

      def execute(_blast_id)
        @calls += 1
      end
    end
  end

  def plan(recipient_count, chunk_size) = { "recipient_count" => recipient_count, "chunk_size" => chunk_size }

  before do
    stub_const("#{described_class}::CHUNK_TASK_QUEUE", "test-chunks-#{SecureRandom.uuid}")
    stub_const("#{described_class}::AUDIENCE_TASK_QUEUE", "test-audiences-#{SecureRandom.uuid}")
  end

  def with_worker(load:, admit: fake_admit.new, chunk: fake_chunk.new, finish: fake_finish.new)
    task_queue = "test-#{SecureRandom.uuid}"
    workflow_worker = Temporalio::Worker.new(client: @env.client, task_queue:, workflows: [described_class], activities: [admit, finish])
    # Heartbeats carry cancellation to an activity, and the SDK otherwise holds them back for up to a minute.
    audience_worker = Temporalio::Worker.new(client: @env.client, task_queue: described_class::AUDIENCE_TASK_QUEUE, activities: [load],
                                             max_heartbeat_throttle_interval: 0.2)
    chunk_worker = Temporalio::Worker.new(client: @env.client, task_queue: described_class::CHUNK_TASK_QUEUE, activities: [chunk],
                                          max_heartbeat_throttle_interval: 0.2)
    Temporalio::Worker.run_all(workflow_worker, audience_worker, chunk_worker) { yield task_queue }
  end

  def start(task_queue)
    @env.client.start_workflow(described_class, blast_id, id: workflow_id, task_queue:, execution_timeout: 60)
  end

  it "loads the audience once, sends every chunk of the send list, then finishes the blast" do
    load = fake_load.new(plan(5, 2))
    admit = fake_admit.new
    chunk = fake_chunk.new
    finish = fake_finish.new

    result = with_worker(load:, admit:, chunk:, finish:) { start(_1).result }

    expect(chunk.sent).to contain_exactly([0, 2], [2, 2], [4, 1])
    expect([load.calls, admit.calls, finish.calls]).to eq([1, 1, 1])
    expect(result).to include("phase" => "sent", "chunk_count" => 3, "chunks_sent" => 3)
  end

  describe "chunk routing" do
    let(:chunk) do
      Class.new(fake_chunk) do
        activity_name SendPostBlastWorkflow::SEND_CHUNK_ACTIVITY
        activity_cancel_raise false
        attr_reader :routes

        def execute(*)
          info = Temporalio::Activity::Context.current.info
          (@routes ||= []) << [info.task_queue, info.priority.priority_key]
          super
        end
      end.new
    end

    it "sends a small blast's chunks on the blast queue ahead of large blasts" do
      with_worker(load: fake_load.new(plan(2, 1)), chunk:) { start(_1).result }

      expect(chunk.routes).to eq([[described_class::CHUNK_TASK_QUEUE, described_class::SMALL_BLAST_PRIORITY]] * 2)
    end

    it "sends a large blast's chunks behind small ones" do
      stub_const("#{described_class}::SMALL_BLAST_RECIPIENTS", 2)

      with_worker(load: fake_load.new(plan(2, 1)), chunk:) { start(_1).result }

      expect(chunk.routes).to eq([[described_class::CHUNK_TASK_QUEUE, described_class::LARGE_BLAST_PRIORITY]] * 2)
    end
  end

  it "finishes a blast with no recipients without asking for the quota" do
    admit = fake_admit.new
    chunk = fake_chunk.new
    finish = fake_finish.new

    with_worker(load: fake_load.new(plan(0, 2)), admit:, chunk:, finish:) { start(_1).result }

    expect([admit.calls, finish.calls]).to eq([0, 1])
    expect(chunk.sent).to be_empty
  end

  it "ends without sending when loading finds the blast already ended" do
    ended = Temporalio::Error::ApplicationError.new("post removed", type: SendPostBlastWorkflow::ENDED_ERROR_TYPE, non_retryable: true)
    chunk = fake_chunk.new
    finish = fake_finish.new

    result = with_worker(load: fake_load.new(ended), chunk:, finish:) { start(_1).result }

    expect(result).to include("phase" => "ended")
    expect(chunk.sent).to be_empty
    expect(finish.calls).to eq(0)
  end

  it "sleeps until the time the quota gives, then asks again before sending" do
    admit = fake_admit.new([2])
    chunk = fake_chunk.new

    started = Time.current
    with_worker(load: fake_load.new(plan(1, 2)), admit:, chunk:) { start(_1).result }

    expect(admit.calls).to eq(2)
    expect(Time.current - started).to be >= 2
    expect(chunk.sent).to eq([[0, 1]])
  end

  it "asks again as soon as a wake arrives, and answers progress while it waits" do
    admit = fake_admit.new([3_600])

    with_worker(load: fake_load.new(plan(1, 2)), admit:) do |task_queue|
      handle = start(task_queue)
      Timeout.timeout(10) { sleep 0.1 until admit.calls == 1 }
      progress = handle.query(:progress)
      handle.signal(:wake)

      expect(progress).to include("phase" => "waiting", "deferred_until" => be_present)
      expect(handle.result).to include("phase" => "sent")
    end
    expect(admit.calls).to eq(2)
  end

  it "cancels the chunks still sending and skips finishing once a chunk reports the blast ended" do
    chunk = fake_chunk.new(ending: [0], hanging: [1, 2])
    finish = fake_finish.new

    result = with_worker(load: fake_load.new(plan(3, 1)), chunk:, finish:) { start(_1).result }

    expect(result).to include("phase" => "ended")
    expect(chunk.canceled).to contain_exactly(1, 2)
    expect(finish.calls).to eq(0)
  end

  it "keeps sending the other chunks when one fails for good, then fails the run without finishing" do
    chunk = fake_chunk.new(failing: [1])
    finish = fake_finish.new

    with_worker(load: fake_load.new(plan(3, 1)), chunk:, finish:) do |task_queue|
      expect { start(task_queue).result }.to raise_error(Temporalio::Error::WorkflowFailedError) { |error|
        expect(error.cause.type).to eq("PostBlastChunksFailed")
      }
    end
    expect(chunk.sent).to contain_exactly([0, 1], [2, 1])
    expect(finish.calls).to eq(0)
  end

  it "schedules a chunk again from where it stopped each time a worker hands it back, past the retry limit" do
    chunk = Class.new(Temporalio::Activity::Definition) do
      activity_name SendPostBlastWorkflow::SEND_CHUNK_ACTIVITY
      attr_reader :calls

      def execute(_blast_id, offset, limit, resume_at = nil)
        (@calls ||= []) << [offset, limit, resume_at]
        return if @calls.size > SendPostBlastWorkflow::RETRY_POLICY.max_attempts + 1

        raise Temporalio::Error::ApplicationError.new("shutting down", @calls.size, type: SendPostBlastWorkflow::HANDED_BACK_ERROR_TYPE, non_retryable: true)
      end
    end.new

    result = with_worker(load: fake_load.new(plan(20, 20)), chunk:) { start(_1).result }

    expect(result).to include("phase" => "sent", "chunks_sent" => 1, "chunks_failed" => 0)
    expect(chunk.calls).to eq([[0, 20, nil]] + (1..11).map { [0, 20, _1] })
  end

  it "continues as new past a run's chunks, carrying where it got to" do
    stub_const("#{described_class}::CHUNKS_PER_RUN", 2)
    load = fake_load.new(plan(5, 1))
    chunk = fake_chunk.new

    result = with_worker(load:, chunk:) { start(_1).result }

    expect(chunk.sent.map(&:first)).to contain_exactly(0, 1, 2, 3, 4)
    expect(load.calls).to eq(1)
    expect(result).to include("phase" => "sent", "chunks_sent" => 5)
  end

  describe "with the real activities" do
    let(:seller) { create(:named_user) }

    it "sends the blast in chunks, a provider batch at a time, and completes it" do
      $redis.set(RedisKey.blast_child_slice_size, 2)
      $redis.set(RedisKey.blast_recipients_slice_size, 1)
      post = create(:audience_post, :published, seller:)
      5.times { create(:active_follower, user: seller) }
      blast = create(:blast, :just_requested, post:)

      task_queue = "test-#{SecureRandom.uuid}"
      workers = TemporalWorker.new(client: @env.client, task_queue:).build
      result = Temporalio::Worker.run_all(*workers) do
        @env.client.execute_workflow(described_class, blast.id, id: described_class.workflow_id(blast.id), task_queue:, execution_timeout: 60)
      end

      expect(result).to include("phase" => "sent", "chunk_count" => 3)
      expect(PostSendgridApi.mails.size).to eq(5)
      expect(blast.reload.completed_at).to be_present
      expect(blast.sender).to eq(PostEmailBlast::TEMPORAL)
      expect($redis.exists?(RedisKey.blast_send_list(blast.id))).to eq(false)
    ensure
      $redis.del(RedisKey.blast_child_slice_size, RedisKey.blast_recipients_slice_size)
    end
  end
end
