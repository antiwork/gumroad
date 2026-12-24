# frozen_string_literal: true

require "spec_helper"

describe Purchase, "access notification webhooks" do
  let(:purchase) { create(:free_purchase) }

  it "queues an access_revoked ping when access is revoked, and access_restored when it is restored" do
    purchase.revoke_access!

    expect(purchase.reload.is_access_revoked).to eq(true)
    expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(purchase.id, purchase.url_parameters, "access_revoked")

    purchase.restore_access!

    expect(purchase.reload.is_access_revoked).to eq(false)
    expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(purchase.id, purchase.url_parameters, "access_restored")
  end

  it "queues nothing for the sender's side of a gift" do
    allow(purchase).to receive(:is_gift_sender_purchase).and_return(true)
    PostToPingEndpointsWorker.jobs.clear

    purchase.revoke_access!

    expect(PostToPingEndpointsWorker.jobs).to be_empty
  end

  it "posts to the matching resource subscription with access_revoked in the payload" do
    seller = purchase.seller
    oauth_application = create(:oauth_application, owner: seller)
    create("doorkeeper/access_token", application: oauth_application, resource_owner_id: seller.id, scopes: "view_sales")
    create(:resource_subscription, user: seller, oauth_application:, resource_name: "access_revoked", post_url: "https://example.com/revoked")
    purchase.revoke_access!
    PostToIndividualPingEndpointWorker.jobs.clear

    PostToPingEndpointsWorker.new.perform(purchase.id, nil, "access_revoked")

    post_url, params = PostToIndividualPingEndpointWorker.jobs.sole["args"]
    expect(post_url).to eq("https://example.com/revoked")
    expect(params).to include("resource_name" => "access_revoked", "access_revoked" => true)
  end

  it "skips an event that no longer matches the purchase when the job runs" do
    seller = purchase.seller
    oauth_application = create(:oauth_application, owner: seller)
    create("doorkeeper/access_token", application: oauth_application, resource_owner_id: seller.id, scopes: "view_sales")
    %w[access_revoked access_restored].each do |resource_name|
      create(:resource_subscription, user: seller, oauth_application:, resource_name:, post_url: "https://example.com/#{resource_name}")
    end
    purchase.revoke_access!
    purchase.restore_access!
    PostToIndividualPingEndpointWorker.jobs.clear

    PostToPingEndpointsWorker.new.perform(purchase.id, nil, "access_revoked")
    expect(PostToIndividualPingEndpointWorker.jobs).to be_empty

    PostToPingEndpointsWorker.new.perform(purchase.id, nil, "access_restored")
    post_url, params = PostToIndividualPingEndpointWorker.jobs.sole["args"]
    expect(post_url).to eq("https://example.com/access_restored")
    expect(params).to include("resource_name" => "access_restored", "access_revoked" => false)
  end
end
