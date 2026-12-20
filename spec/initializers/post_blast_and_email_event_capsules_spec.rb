# frozen_string_literal: true

require "spec_helper"

describe "Post blast and email event capsules" do
  include SidekiqCapsuleHelpers

  let(:main_queues) { %w[critical default low exports] }

  def configure_all(config, pool_size:)
    PartnerImportCapsule.configure(config, pool_size:)
    PostBlastCapsule.configure(config, pool_size:)
    EmailEventCapsule.configure(config, pool_size:)
  end

  it "gives post blast slices one thread and email events three in the main worker process" do
    config = sidekiq_config_for(main_queues)

    configure_all(config, pool_size: 15)

    expect(config.capsules.fetch("post_blasts")).to have_attributes(concurrency: 1, queues: %w[post_blasts])
    expect(config.capsules.fetch("email_events")).to have_attributes(concurrency: 3, queues: %w[email_events])
    expect(config.capsules.fetch("default").queues).to eq(main_queues)
  end

  it "keeps the main threads off both queues" do
    expect(sidekiq_worker_script_queues(:main)).to eq(main_queues)
  end

  it "attaches in the main worker process and never in the long-running one" do
    main = sidekiq_config_for(sidekiq_worker_script_queues(:main))
    long = sidekiq_config_for(sidekiq_worker_script_queues(:long))

    configure_all(main, pool_size: 15)
    configure_all(long, pool_size: 15)

    expect(main.capsules.keys).to contain_exactly("default", "post_blasts", "email_events")
    expect(long.capsules.keys).to contain_exactly("default", "partner_import")
  end

  it "gives post blasts the free connection first, and reports the email events capsule it cannot start" do
    config = sidekiq_config_for(main_queues)
    allow(ErrorNotifier).to receive(:notify)

    configure_all(config, pool_size: 12)
    config[:lifecycle_events][:startup].each(&:call)

    expect(config.capsules.fetch("post_blasts").concurrency).to eq(1)
    expect(config.capsules).not_to include("email_events")
    expect(ErrorNotifier).to have_received(:notify).once.with(/email_events.*Raise DB_POOL_SIZE/)
  end

  it "shrinks email events to the connections left over" do
    config = sidekiq_config_for(main_queues)

    configure_all(config, pool_size: 13)

    expect(config.capsules.fetch("email_events").concurrency).to eq(1)
  end

  it "gives the local all-queues process enough connections for every capsule" do
    %w[Procfile.dev Procfile.debug].each do |path|
      line = Rails.root.join(path).read.lines.find { _1.start_with?("sidekiq:") }
      config = sidekiq_config_for(line.scan(/-q (\S+)/).flatten, concurrency: line[/RAILS_MAX_THREADS=(\d+)/, 1].to_i)

      configure_all(config, pool_size: line[/DB_POOL_SIZE=(\d+)/, 1].to_i)

      expect(config.capsules.transform_values(&:concurrency)).to include("post_blasts" => 1, "email_events" => 3, "partner_import" => 3), path
    end
  end

  it "is the queue each moved job uses" do
    expect(SendPostBlastEmailsSliceJob.get_sidekiq_options["queue"].to_s).to eq(PostBlastCapsule::QUEUE)
    expect(HandleResendEventJob.get_sidekiq_options["queue"].to_s).to eq(EmailEventCapsule::QUEUE)
    expect(HandleSendgridEventJob.get_sidekiq_options["queue"].to_s).to eq(EmailEventCapsule::QUEUE)
    # Small blasts send inline from the parent, so it stays with the main threads.
    expect(SendPostBlastEmailsJob.get_sidekiq_options["queue"].to_s).to eq("default")
  end

  it "is the queue the Go intake pushes Resend events to" do
    go_queue = Rails.root.join("resend_callbacks/sidekiq.go").read[/jobQueue\s*=\s*"([^"]+)"/, 1]

    expect(go_queue).to eq(EmailEventCapsule::QUEUE)
  end
end
