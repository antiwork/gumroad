# frozen_string_literal: true

require "spec_helper"

describe "MCP email and workflow drafts" do
  before do
    @seller = create(:user)
    @app = create(:oauth_application, owner: create(:user))
    @product = create(:product, user: @seller, name: "Field notes", price_cents: 1900)
    @token = create("doorkeeper/access_token", application: @app, resource_owner_id: @seller.id, scopes: "edit_emails")
    # The audience count reads Elasticsearch; these specs are about the MCP tools, not the count.
    allow(AudienceMember).to receive(:filter_count).and_return(0)
  end

  def call_tool(name, arguments = {})
    post "/muse/v1/mcp",
         params: { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name:, arguments: } }.to_json,
         headers: { "CONTENT_TYPE" => "application/json", "HOST" => DOMAIN, "ACCEPT" => "application/json, text/event-stream", "Authorization" => "Bearer #{@token.token}" }
    response.parsed_body
  end

  def content(body) = body.dig("result", "structuredContent")
  def tool_error(body) = body.dig("result", "isError") && body.dig("result", "content", 0, "text")

  describe "create_draft_email" do
    it "saves a draft to everyone without sending it" do
      expect(SendPostBlastEmailsJob).not_to receive(:perform_async)

      email = content(call_tool("create_draft_email", { subject: "New chapter", body: "<p>It is out.</p>" }))["email"]

      expect(email).to include("subject" => "New chapter", "audience" => "everyone", "state" => "draft")
      expect(email["edit_url"]).to end_with("/emails/#{email["id"]}/edit")
      installment = Installment.find_by_external_id(email["id"])
      expect(installment).to have_attributes(seller: @seller, message: "<p>It is out.</p>", published_at: nil, ready_to_publish: false)
      expect(PostEmailBlast.count).to eq(0)
    end

    it "writes to the buyers of one product" do
      email = content(call_tool("create_draft_email", { subject: "Update", body: "<p>Hi</p>", audience: "product", product_id: @product.unique_permalink }))["email"]

      expect(email).to include("audience" => "product", "product_id" => @product.external_id)
      expect(Installment.find_by_external_id(email["id"]).bought_products).to eq([@product.unique_permalink])
    end

    it "asks for a product when the audience is product" do
      expect(call_tool("create_draft_email", { subject: "Update", body: "<p>Hi</p>", audience: "product" }).dig("error", "message")).to eq("product_id is required for audience product")
    end

    it "refuses another creator's product" do
      other = create(:product)

      expect(tool_error(call_tool("create_draft_email", { subject: "Update", body: "<p>Hi</p>", audience: "product", product_id: other.unique_permalink }))).to eq(Mcp::Server::PRODUCT_OF_ANOTHER_SELLER)
    end

    it "needs the edit_emails scope" do
      @token.update!(scopes: "edit_products")

      expect(call_tool("create_draft_email", { subject: "Update", body: "<p>Hi</p>" }).dig("error", "message")).to include("edit_emails")
      expect(Installment.count).to eq(0)
    end
  end

  describe "get_draft_email" do
    it "reads the saved HTML of a draft before a partial edit" do
      email = create(:installment, seller: @seller, message: "<p>Keep <strong>this</strong>.</p>")

      result = content(call_tool("get_draft_email", { id: email.external_id })).fetch("email")
      expect(result).to include("id" => email.external_id, "body" => email.message, "edit_url" => end_with("/emails/#{email.external_id}/edit"))
      expect(result).not_to have_key("workflow_id")
    end

    it "reads a scheduled email and a sent email that list_emails returned" do
      sent = create(:installment, seller: @seller, message: "<p>Sent body</p>", published_at: 1.day.ago)
      scheduled = create(:scheduled_installment, seller: @seller, message: "<p>Scheduled body</p>")
      listed_ids = content(call_tool("list_emails"))["emails"].pluck("id")
      expect(listed_ids).to contain_exactly(sent.external_id, scheduled.external_id)

      expect(content(call_tool("get_draft_email", { id: sent.external_id })).fetch("email"))
        .to include("state" => "published", "body" => "<p>Sent body</p>")
      expect(content(call_tool("get_draft_email", { id: scheduled.external_id })).fetch("email"))
        .to include("state" => "scheduled", "body" => "<p>Scheduled body</p>")
    end

    it "reads a workflow email that list_workflows returned" do
      workflow = create(:product_workflow, seller: @seller, link: @product)
      create(:workflow_installment, seller: @seller, link: @product, workflow:, name: "Welcome", message: "<p>Thanks for buying.</p>")
      listed = content(call_tool("list_workflows"))["workflows"].sole

      email = content(call_tool("get_draft_email", { id: listed["emails"].sole["id"] })).fetch("email")

      expect(email).to include(
        "id" => listed["emails"].sole["id"],
        "subject" => "Welcome",
        "body" => "<p>Thanks for buying.</p>",
        "audience" => "product",
        "product_id" => @product.external_id,
        "workflow_id" => listed["id"],
        "edit_url" => listed["edit_url"]
      )
    end

    it "does not read another seller's email, another seller's workflow email or a deleted email" do
      foreign = create(:installment, seller: create(:user))
      foreign_workflow_email = create(:workflow_installment, seller: create(:user))
      deleted = create(:installment, seller: @seller, published_at: 1.day.ago, deleted_at: Time.current)
      deleted_workflow_email = create(:workflow_installment, seller: @seller)
      deleted_workflow_email.workflow.mark_deleted!

      [foreign, foreign_workflow_email, deleted, deleted_workflow_email].each do |email|
        expect(tool_error(call_tool("get_draft_email", { id: email.external_id }))).to eq("The email was not found.")
      end
    end
  end

  describe "update_draft_email" do
    it "changes the subject and body of a draft" do
      id = content(call_tool("create_draft_email", { subject: "Draft", body: "<p>One</p>" }))["email"]["id"]

      email = content(call_tool("update_draft_email", { id:, subject: "Final", body: "<p>Two</p>" }))["email"]

      expect(email).to include("subject" => "Final", "state" => "draft")
      expect(Installment.find_by_external_id(id).message).to eq("<p>Two</p>")
    end

    it "edits a legacy product email and retains its audience" do
      email = create(:product_installment, link: @product, seller: nil)
      email.bought_products = [@product.unique_permalink]
      email.save!(validate: false)

      result = content(call_tool("update_draft_email", { id: email.external_id, subject: "Revised" }))
      expect(result.fetch("email")).to include("subject" => "Revised")
      expect(email.reload).to have_attributes(seller: @seller, bought_products: [@product.unique_permalink])
    end

    it "leaves a sent email alone" do
      sent = create(:installment, seller: @seller, installment_type: Installment::AUDIENCE_TYPE, name: "Sent", published_at: 1.day.ago)

      expect(tool_error(call_tool("update_draft_email", { id: sent.external_id, subject: "Changed" }))).to eq("This email is published. Change it in Gumroad.")
      expect(sent.reload.name).to eq("Sent")
    end

    it "leaves the email of an unpublished workflow alone" do
      email = create(:workflow_installment, seller: @seller, name: "Welcome", published_at: nil)

      expect(tool_error(call_tool("update_draft_email", { id: email.external_id, subject: "Changed" })))
        .to eq("This email belongs to a workflow. Change it in Gumroad from the edit_url in get_draft_email.")
      expect(email.reload.name).to eq("Welcome")
    end
  end

  describe "list_emails" do
    it "pages through drafts with the same timestamp" do
      now = Time.current.change(usec: 0)
      first, last = create_list(:installment, 2, seller: @seller, created_at: now)
      create(:installment, seller: @seller, created_at: now, published_at: now)

      page = content(call_tool("list_emails", { state: "draft", limit: 1 }))
      expect(page.fetch("emails").pluck("id")).to eq([last.external_id])
      page = content(call_tool("list_emails", { state: "draft", limit: 1, cursor: page.fetch("next_cursor") }))
      expect(page.fetch("emails").pluck("id")).to eq([first.external_id])
      expect(page).not_to have_key("next_cursor")
    end

    it "lists the creator's emails by state" do
      draft_id = content(call_tool("create_draft_email", { subject: "Draft", body: "<p>One</p>" }))["email"]["id"]
      create(:installment, seller: @seller, installment_type: Installment::AUDIENCE_TYPE, name: "Sent", published_at: 1.day.ago)

      expect(content(call_tool("list_emails"))["emails"].map { _1["subject"] }).to contain_exactly("Draft", "Sent")
      expect(content(call_tool("list_emails", { state: "draft" }))["emails"].map { _1["id"] }).to eq([draft_id])
    end
  end

  describe "create_draft_workflow" do
    let(:emails) do
      [
        { subject: "Welcome", body: "<p>Thanks for buying.</p>", delay_amount: 0, delay_unit: "hour" },
        { subject: "Tips", body: "<p>Three tips.</p>", delay_amount: 3, delay_unit: "day" }
      ]
    end

    it "saves an unpublished workflow with its emails in order" do
      workflow = content(call_tool("create_draft_workflow", { name: "Onboarding", audience: "product", product_id: @product.unique_permalink, emails: }))["workflow"]

      expect(workflow).to include("name" => "Onboarding", "audience" => "product", "product_id" => @product.external_id, "published" => false)
      expect(workflow["emails"].map { _1.slice("subject", "delay_amount", "delay_unit") }).to eq([
                                                                                                   { "subject" => "Welcome", "delay_amount" => 0, "delay_unit" => "hour" },
                                                                                                   { "subject" => "Tips", "delay_amount" => 3, "delay_unit" => "day" }
                                                                                                 ])
      record = Workflow.find_by_external_id(workflow["id"])
      expect(record).to have_attributes(seller: @seller, published_at: nil, link: @product)
      expect(record.alive_installments.map(&:published_at)).to all(be_nil)
    end

    it "defaults to all customers" do
      workflow = content(call_tool("create_draft_workflow", { name: "Onboarding", emails: }))["workflow"]

      expect(workflow["audience"]).to eq("customers")
    end

    %w[subject body].each do |field|
      it "rejects a non-string #{field} in a workflow email" do
        response = call_tool("create_draft_workflow", { name: "Onboarding", emails: [emails.first.merge(field.to_sym => 42)] })
        expect(response.fetch("error")).to include("code" => -32602, "message" => "emails[0].#{field} must be a string")
        expect(Workflow.count).to eq(0)
      end
    end

    it "pages through workflows with the same timestamp" do
      first, last = create_list(:workflow, 2, seller: @seller, created_at: Time.current.change(usec: 0))
      page = content(call_tool("list_workflows", { limit: 1 }))
      expect(page.fetch("workflows").pluck("id")).to eq([last.external_id])
      page = content(call_tool("list_workflows", { limit: 1, cursor: page.fetch("next_cursor") }))
      expect(page.fetch("workflows").pluck("id")).to eq([first.external_id])
      expect(page).not_to have_key("next_cursor")
    end

    it "saves nothing when an email is invalid" do
      body = call_tool("create_draft_workflow", { name: "Onboarding", emails: [emails.first.merge(delay_unit: "year")] })

      expect(body.dig("error", "message")).to eq("emails[0].delay_unit must be one of: hour, day, week, month")
      expect(Workflow.count).to eq(0)
    end

    it "lists it in list_workflows" do
      id = content(call_tool("create_draft_workflow", { name: "Onboarding", emails: }))["workflow"]["id"]

      workflows = content(call_tool("list_workflows"))["workflows"]
      expect(workflows.map { _1["id"] }).to eq([id])
      expect(workflows.first["edit_url"]).to include("/workflows/#{id}/emails")
    end
  end
end
