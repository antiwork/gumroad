# frozen_string_literal: true

require "spec_helper"

describe GenerateProductFilesArchivesJob do
  let(:product) { create(:product) }
  let(:folder_id) { SecureRandom.uuid }

  def folder_group(files, uid:)
    {
      "type" => "fileEmbedGroup",
      "attrs" => { "name" => "Folder", "uid" => uid },
      "content" => files.map { |file| { "type" => "fileEmbed", "attrs" => { "id" => file.external_id, "uid" => SecureRandom.uuid } } },
    }
  end

  it "builds only the requested folder's archive for product-level content" do
    files = create_list(:product_file, 2, link: product)
    other_files = create_list(:product_file, 2, link: product)
    create(:rich_content, entity: product, description: [folder_group(files, uid: folder_id), folder_group(other_files, uid: SecureRandom.uuid)])

    described_class.new.perform(product.id, folder_id)

    archives = product.product_files_archives.folder_archives.alive
    expect(archives.map(&:folder_id)).to eq([folder_id])
    expect(archives.first.product_files).to match_array(files)
  end

  it "builds the version's archive when given a variant" do
    files = create_list(:product_file, 2, link: product)
    variant = create(:variant, variant_category: create(:variant_category, link: product), product_files: files)
    create(:rich_content, entity: variant, description: [folder_group(files, uid: folder_id)])

    described_class.new.perform(product.id, folder_id, variant.id)

    expect(variant.product_files_archives.folder_archives.alive.pluck(:folder_id)).to eq([folder_id])
    expect(product.product_files_archives.alive).to be_empty
  end

  it "does nothing when the content moved to the other level since the request" do
    files = create_list(:product_file, 2, link: product)
    variant = create(:variant, variant_category: create(:variant_category, link: product), product_files: files)
    create(:rich_content, entity: variant, description: [folder_group(files, uid: folder_id)])

    described_class.new.perform(product.id, folder_id)

    expect(ProductFilesArchive.alive.where(folder_id:)).to be_empty
  end

  it "does not add a second archive while one is alive for the folder" do
    files = create_list(:product_file, 2, link: product)
    create(:rich_content, entity: product, description: [folder_group(files, uid: folder_id)])
    product.product_files_archives.create!(folder_id:, product_files: files)

    expect { described_class.new.perform(product.id, folder_id) }.not_to change { product.product_files_archives.count }
  end

  describe ".enqueue_for" do
    it "enqueues once for a buildable folder and holds repeat requests to the cooldown" do
      files = create_list(:product_file, 2, link: product)
      create(:rich_content, entity: product, description: [folder_group(files, uid: folder_id)])

      3.times { described_class.enqueue_for(product, folder_id) }

      expect(described_class.jobs.map { _1["args"] }).to eq([[product.id, folder_id, nil]])
    end

    it "never enqueues for a folder it would not archive, however often it is asked" do
      file = create(:product_file, link: product)
      external_link = create(:product_file, link: product, filetype: "link", url: "https://example.com")
      create(:rich_content, entity: product, description: [folder_group([file, external_link], uid: folder_id)])

      3.times { described_class.enqueue_for(product, folder_id) }

      expect(described_class.jobs.size).to eq(0)
    end

    it "enqueues a version's folder with the version id, and nothing for the product while content is per version" do
      files = create_list(:product_file, 2, link: product)
      variant = create(:variant, variant_category: create(:variant_category, link: product), product_files: files)
      create(:rich_content, entity: variant, description: [folder_group(files, uid: folder_id)])

      described_class.enqueue_for(product, folder_id)
      described_class.enqueue_for(variant, folder_id)

      expect(described_class.jobs.map { _1["args"] }).to eq([[product.id, folder_id, variant.id]])
    end

    context "when the folder's last build failed" do
      let(:files) { create_list(:product_file, 2, link: product) }
      let(:cooldown_key) { described_class.cooldown_key(product.id, nil, folder_id) }

      before do
        create(:rich_content, entity: product, description: [folder_group(files, uid: folder_id)])
        # travel_to drops the fraction of a second, so the failure is stamped on a whole one.
        travel_to(Time.current) { product.product_files_archives.create!(folder_id:, product_files: files).mark_failed! }
      end

      it "does not enqueue until the failed archive's cooldown has passed, then enqueues one rebuild" do
        3.times { described_class.enqueue_for(product, folder_id) }
        travel_to((ProductFilesArchive::FAILED_REBUILD_COOLDOWN - 1.minute).from_now) { described_class.enqueue_for(product, folder_id) }
        expect(described_class.jobs.size).to eq(0)

        travel_to(ProductFilesArchive::FAILED_REBUILD_COOLDOWN.from_now) do
          3.times { described_class.enqueue_for(Link.find(product.id), folder_id) }
          expect(described_class.jobs.map { _1["args"] }).to eq([[product.id, folder_id, nil]])

          described_class.drain
          expect(product.product_files_archives.folder_archives.alive.where(folder_id:).map(&:product_files_archive_state)).to eq(["queueing"])
        end
      end

      it "holds a folder that fails every time to one build per cooldown, however often it is polled" do
        builds = 0
        (0..(24.hours / 1.minute)).each do |minute|
          travel_to(minute.minutes.from_now) do
            $redis.del(cooldown_key)
            described_class.enqueue_for(Link.find(product.id), folder_id)
            next if described_class.jobs.empty?

            described_class.drain
            product.product_files_archives.folder_archives.alive.find_by!(folder_id:).mark_failed!
            builds += 1
          end
        end

        # 15, 30, 60, 120, 240 and 480 minutes after each failure in turn: 945 minutes in all.
        expect(builds).to eq(6)
      end
    end

    it "never enqueues for a folder whose ZIP is too large" do
      files = create_list(:product_file, 2, link: product)
      create(:rich_content, entity: product, description: [folder_group(files, uid: folder_id)])
      product.product_files_archives.create!(folder_id:, product_files: files).mark_too_large!

      travel_to(1.month.from_now) { described_class.enqueue_for(Link.find(product.id), folder_id) }

      expect(described_class.jobs.size).to eq(0)
    end
  end

  describe "post ZIPs" do
    let(:post) { create(:installment) }
    let(:post_key) { described_class.post_cooldown_key(post.id) }

    before { create(:product_file, link: nil, installment: post) }

    it "enqueues once for a post with files and builds its ZIP" do
      described_class.enqueue_for(post, nil)
      described_class.enqueue_for(post, nil)

      expect(GeneratePostArchiveJob.jobs.map { _1["args"] }).to eq([[post.id]])
      expect(described_class.jobs.size).to eq(0)
      expect(described_class.queued_for?(post, nil)).to be(true)

      GeneratePostArchiveJob.drain
      archive = post.product_files_archives.alive.sole
      expect(archive.folder_id).to be_nil
      expect(archive.product_files).to eq(post.product_files.alive.to_a)
    end

    it "does not enqueue while the post's ZIP is alive, or for a post with nothing to zip" do
      post.product_files_archives.create!(product_files: post.product_files)
      described_class.enqueue_for(post, nil)

      stream_only_post = create(:installment)
      create(:streamable_video, link: nil, installment: stream_only_post, stream_only: true)
      described_class.enqueue_for(stream_only_post, nil)

      expect(GeneratePostArchiveJob.jobs.size).to eq(0)
      expect($redis.exists?(post_key)).to be(false)
    end
  end

  describe ".queued_for?" do
    it "is true from the enqueue until the cooldown lapses, per folder and per owner" do
      files = create_list(:product_file, 2, link: product)
      create(:rich_content, entity: product, description: [folder_group(files, uid: folder_id)])
      expect(described_class.queued_for?(product, folder_id)).to be(false)

      described_class.enqueue_for(product, folder_id)

      expect(described_class.queued_for?(product, folder_id)).to be(true)
      expect(described_class.queued_for?(product, SecureRandom.uuid)).to be(false)
      variant = create(:variant, variant_category: create(:variant_category, link: product))
      expect(described_class.queued_for?(variant, folder_id)).to be(false)
      expect(described_class.queued_for?(create(:installment), folder_id)).to be(false)
    end

    it "reads an unreachable Redis as queued" do
      allow($redis).to receive(:exists?).and_raise(Redis::CannotConnectError)

      expect(described_class.queued_for?(product, folder_id)).to be(true)
    end
  end

  it "skips jobs without a folder, deleted products and missing products" do
    expect_any_instance_of(Link).not_to receive(:generate_folder_archive!)

    described_class.new.perform(product.id)
    product.mark_deleted!
    described_class.new.perform(product.id, folder_id)
    described_class.new.perform(-1, folder_id)
  end

  # Same pairing as GenerateSslCertificate::RENEWAL_LOCK_OPTIONS: until_executing so a queued
  # build absorbs later enqueues, a positive TTL so a lock stranded by a killed enqueue
  # cannot mute every later enqueue forever. The TTL must stay above the buyer-poll cooldown
  # in UrlRedirect so a stranded lock, not the cooldown, is the recovery bound.
  it "pairs until_executing with a positive bounded lock ttl" do
    options = described_class.sidekiq_options

    expect(options["lock"].to_s).to eq("until_executing")
    expect(options["on_conflict"].to_s).to eq("log")
    expect(options["lock_ttl"]).to eq(described_class::LOCK_TTL.to_i)
    expect(options["lock_ttl"]).to be_positive
    expect(described_class::LOCK_TTL).to be > described_class::ENQUEUE_COOLDOWN
  end

  # The initializer disables SidekiqUniqueJobs in test, so these run the installed client and
  # server middleware and their Lua scripts against the test Redis for real. Sidekiq::Testing
  # keeps its own server chain, which does not carry the unique server middleware, so a plain
  # drain would never release an until_executing lock; the chain is extended for the example.
  context "with the unique lock enabled" do
    around do |example|
      SidekiqUniqueJobs.use_config(enabled: true) do
        Sidekiq::Testing.server_middleware { |chain| chain.add SidekiqUniqueJobs::Middleware::Server }
        example.run
      ensure
        Sidekiq::Testing.server_middleware { |chain| chain.remove SidekiqUniqueJobs::Middleware::Server }
      end
    end

    let(:lock_ttl_ms) { described_class::LOCK_TTL.in_milliseconds }

    def lock_key_for(job)
      SidekiqUniqueJobs::Key.new(job["lock_digest"])
    end

    def pttl(key)
      Sidekiq.redis { |conn| conn.pttl(key) }
    end

    def lock_held?(key)
      Sidekiq.redis { |conn| conn.exists(key.digest, key.locked) }.positive?
    end

    # Pro's reliable push holds a job in process memory when Redis refuses the push, but the
    # unique lock was already written to Redis before that push. Dropping the job from the
    # fake queue while leaving the lock keys alone is the state a process death leaves behind.
    # This is the lock state only, not the Pro client.
    def lose_pushed_job_keeping_lock!(job)
      Sidekiq::Queues.delete_for(job["jid"], job["queue"], described_class.name)
    end

    # Redis expiry is wall-clock, so the TTL elapsing is stood in for by re-issuing the PEXPIRE
    # lock.lua set at enqueue with a 1ms deadline, then observing the keys gone.
    def expire_lock!(key)
      Sidekiq.redis do |conn|
        [key.digest, key.locked, key.info].each { |redis_key| conn.pexpire(redis_key, 1) }
      end
      Timeout.timeout(2) { sleep 0.005 while lock_held?(key) }
    end

    it "stamps the lock with the declared ttl and expires a lock stranded by a lost push" do
      expect(described_class.perform_async(product.id, folder_id)).to be_present
      job = described_class.jobs.last
      key = lock_key_for(job)

      expect(job["lock_ttl"]).to eq(described_class::LOCK_TTL.to_i)
      [key.digest, key.locked].each do |redis_key|
        expect(pttl(redis_key)).to be_between((described_class::LOCK_TTL - 1.minute).in_milliseconds, lock_ttl_ms)
      end

      lose_pushed_job_keeping_lock!(job)
      expect(described_class.jobs).to be_empty
      expect(lock_held?(key)).to be(true)

      # The stranded state: every later push dedupes onto a job that no longer exists.
      3.times { expect(described_class.perform_async(product.id, folder_id)).to be_nil }
      expect(described_class.jobs).to be_empty

      expire_lock!(key)

      expect(described_class.perform_async(product.id, folder_id)).to be_present
      expect(described_class.jobs.size).to eq(1)
      expect(described_class).to have_enqueued_sidekiq_job(product.id, folder_id)
    end

    it "dedupes pushes while queued and releases the lock when execution starts" do
      expect(described_class.perform_async(product.id, folder_id)).to be_present
      key = lock_key_for(described_class.jobs.last)
      expect(described_class.perform_async(product.id, folder_id)).to be_nil
      expect(described_class.jobs.size).to eq(1)

      expect_any_instance_of(Link).to receive(:generate_folder_archive!)
      described_class.drain

      # Released at execution start, not at completion: a push after the job has begun is a new
      # job, so "one enqueue per ttl" is not a bound this lock provides.
      expect(lock_held?(key)).to be(false)
      expect(described_class.perform_async(product.id, folder_id)).to be_present
    end

    it "re-locks on a failed execution so retries stay deduplicated, and frees the digest when retries die" do
      expect(described_class.perform_async(product.id, folder_id)).to be_present
      job = described_class.jobs.last
      key = lock_key_for(job)
      allow_any_instance_of(Link).to receive(:generate_folder_archive!).and_raise("build failed")

      expect { described_class.drain }.to raise_error("build failed")

      expect(lock_held?(key)).to be(true)
      expect(pttl(key.locked)).to be_between(1, lock_ttl_ms)
      expect(described_class.perform_async(product.id, folder_id)).to be_nil

      SidekiqUniqueJobs::Server.death_handler.call(job, RuntimeError.new("build failed"))

      expect(lock_held?(key)).to be(false)
      expect(described_class.perform_async(product.id, folder_id)).to be_present
    end

    # The known cost of the bound: a TTL shorter than the queue backlog admits one
    # duplicate per TTL, which the product row lock in perform serializes behind the original.
    it "admits one duplicate when the ttl elapses under a still-queued job" do
      expect(described_class.perform_async(product.id, folder_id)).to be_present
      key = lock_key_for(described_class.jobs.last)

      expire_lock!(key)

      expect(described_class.perform_async(product.id, folder_id)).to be_present
      expect(described_class.jobs.size).to eq(2)
      expect(described_class.perform_async(product.id, folder_id)).to be_nil
      expect(described_class.jobs.size).to eq(2)
    end
  end
end
