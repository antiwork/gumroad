# frozen_string_literal: true

require "spec_helper"

describe "ContactingCreatorMailer#printed_copy_missing" do
  let(:print_job) { create(:lulu_print_job, status: "refused", status_message: "Reason of Lulu.", quantity: 2, returned_cost_cents: 14_84) }
  let(:purchase) { print_job.purchase }

  it "tells the seller which copies are missing" do
    mail = ContactingCreatorMailer.printed_copy_missing(print_job.id)

    expect(mail.to).to eq([purchase.seller.form_email])
    expect(mail.subject).to eq("2 printed copies of #{purchase.link.name} will not be sent")
    body = Nokogiri::HTML(mail.body.decoded).text.squish
    expect(body).to include("Lulu could not print 2 copies of #{purchase.link.name}, bought by #{purchase.email}.")
    expect(body).not_to include("Reason of Lulu.")
    expect(body).to include("We have put the printing and shipping cost we took for these copies back into your Gumroad balance.")
    expect(mail.body.encoded).to include(purchase.external_id)
  end

  it "does not promise a credit before the seller has it" do
    print_job.update!(returned_cost_cents: 0)

    mail = ContactingCreatorMailer.printed_copy_missing(print_job.id)

    expect(Nokogiri::HTML(mail.body.decoded).text.squish).not_to include("back into your Gumroad balance")
  end

  it "speaks of one copy when one is missing" do
    print_job.update!(quantity: 1)
    mail = ContactingCreatorMailer.printed_copy_missing(print_job.id)

    expect(mail.subject).to eq("A printed copy of #{purchase.link.name} will not be sent")
    body = Nokogiri::HTML(mail.body.decoded).text.squish
    expect(body).to include("Lulu could not print 1 copy of #{purchase.link.name}")
    expect(body).to include("cost we took for this copy back")
  end
end
