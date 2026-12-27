# frozen_string_literal: true

require "spec_helper"

describe "help center articles about transferring purchases", type: :view do
  let(:self_serve) { "You can move your purchases to another Gumroad account yourself" }
  let(:support_only) { "we can transfer all of your purchases to one email address" }

  it "offers only support while Library transfers are off" do
    render partial: "help_center/articles/contents/252-multiple-accounts"
    expect(rendered).to include(support_only)
    expect(rendered).not_to include(self_serve)
  end

  it "points buyers to their Library once transfers are on for everyone" do
    Feature.activate(LibraryTransfer::FEATURE)

    render partial: "help_center/articles/contents/252-multiple-accounts"
    expect(rendered).to include(self_serve, "The new owner also gets the receipts")
    expect(rendered).not_to include(support_only)
  end

  it "links the account merging article to the steps once transfers are on" do
    Feature.activate(LibraryTransfer::FEATURE)

    render partial: "help_center/articles/contents/209-how-do-i-combine-two-accounts"
    expect(rendered).to include("move the purchases yourself from your Library")
  end
end
