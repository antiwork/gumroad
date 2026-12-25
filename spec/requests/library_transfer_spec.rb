# frozen_string_literal: true

require "spec_helper"

describe "Library transfer", type: :system, js: true do
  let(:sender) { create(:named_user, email: "sender@example.com", password: "password") }
  let(:recipient) { create(:named_user, email: "recipient@example.com", password: "password") }
  let!(:purchase) { create(:purchase, link: create(:product, name: "Icon pack"), purchaser: sender, email: sender.email) }
  let!(:other_purchase) { create(:purchase, link: create(:product, name: "Font pack"), purchaser: sender, email: sender.email) }

  before { Feature.activate(LibraryTransfer::FEATURE) }

  def send_transfer(to:, everything: false)
    visit library_path
    within(find_product_card(purchase.link)) { find("button[aria-label='Open product action menu']").click }
    click_on "Transfer"
    within_modal "Transfer to another email" do
      choose "Everything in my Library" if everything
      fill_in "Recipient's email", with: to
      click_on "Send transfer"
    end
  end

  it "moves one product after the recipient accepts" do
    login_as sender
    send_transfer(to: recipient.email)
    expect(page).to have_alert(text: "Transfer sent! We emailed recipient@example.com a link to accept it.")
    expect(page).to have_text("Your transfer of Icon pack to recipient@example.com is waiting for them to accept.")
    token = LibraryTransfer.pending_for(sender).token
    expect(purchase.reload.purchaser).to eq(sender)

    login_as recipient
    visit library_transfer_path(token)
    expect(page).to have_text("sender@example.com wants to transfer a product to you.")
    expect(page).to have_text("Icon pack")
    expect(page).not_to have_text("Font pack")
    click_on "Accept transfer"

    expect(page).to have_alert(text: "Transfer accepted!")
    expect(page).to have_current_path(library_path)
    expect(page).to have_product_card(purchase.link)
    expect(purchase.reload).to have_attributes(purchaser: recipient, email: recipient.email)

    login_as sender
    visit library_path
    expect(page).to have_product_card(other_purchase.link)
    expect(page).not_to have_product_card(purchase.link)
  end

  it "moves everything after the recipient accepts", :sidekiq_inline do
    login_as sender
    send_transfer(to: recipient.email, everything: true)
    expect(page).to have_text("Your transfer of everything in your Library to recipient@example.com is waiting")

    login_as recipient
    visit library_transfer_path(LibraryTransfer.pending_for(sender).token)
    expect(page).to have_text("sender@example.com wants to transfer everything in their Library to you.")
    click_on "Accept transfer"

    expect(page).to have_alert(text: "Transfer accepted!")
    expect(page).to have_product_card(purchase.link)
    expect(page).to have_product_card(other_purchase.link)
  end

  it "shows why a product can't be transferred and lets the sender cancel" do
    purchase.update!(is_reassignment_locked: true)
    login_as sender
    send_transfer(to: recipient.email)
    within_modal("Transfer to another email") do
      expect(page).to have_text("This purchase is under review and can't be transferred.")
      choose "Everything in my Library"
      click_on "Send transfer"
    end
    expect(page).to have_text("Your transfer of everything in your Library")
    token = LibraryTransfer.pending_for(sender).token

    click_on "Cancel transfer"
    expect(page).not_to have_text("is waiting for them to accept")
    expect(LibraryTransfer.find(token)).to be_nil
  end

  it "explains a refusal that appears after the transfer was sent" do
    token = LibraryTransfer.create!(sender:, to_email: recipient.email, purchase:).token
    purchase.update!(is_reassignment_locked: true)
    login_as recipient
    visit library_transfer_path(token)
    click_on "Accept transfer"
    expect(page).to have_alert(text: "This purchase is under review and can't be transferred.")
    expect(page).to have_button("Accept transfer")
  end

  it "asks a visitor to log in, and lets someone on the wrong account switch" do
    path = library_transfer_path(LibraryTransfer.create!(sender:, to_email: recipient.email, purchase:).token)
    login_as create(:named_user)
    visit path
    expect(page).to have_text("This transfer was sent to another email address.")
    expect(page).not_to have_text("Icon pack")
    click_on "Log out"
    expect(page).to have_field("Password")

    visit path
    expect(page).to have_current_path(login_path(next: path))
    fill_in "Email", with: recipient.email
    fill_in "Password", with: "password"
    click_on "Login"
    expect(page).to have_text("sender@example.com wants to transfer a product to you.")
  end
end
