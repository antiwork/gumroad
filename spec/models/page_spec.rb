# frozen_string_literal: true

require "spec_helper"

describe Page do
  let(:product) { create(:product) }
  let(:user) { create(:user) }

  describe "root pages (custom HTML takeovers)" do
    it "normalizes blank custom_html to nil" do
      page = described_class.create!(pageable: product, custom_html: "")

      expect(page.reload.custom_html).to be_nil
    end

    it "normalizes custom_html to nil when sanitization removes all content" do
      page = described_class.create!(pageable: product, custom_html: %(<script src="https://evil.com/x.js"></script>))

      expect(page.reload.custom_html).to be_nil
    end

    it "allows only one root page per owner" do
      described_class.create!(pageable: user, custom_html: "<h1>Root</h1>")
      duplicate = described_class.new(pageable: user, custom_html: "<h1>Another root</h1>")

      expect(duplicate).not_to be_valid
      expect(duplicate.errors[:slug]).to be_present
    end

    it "allows a root page alongside slugged pages" do
      described_class.create!(pageable: user, slug: "about", title: "About", content: "<p>Hi</p>")
      root = described_class.new(pageable: user, custom_html: "<h1>Root</h1>")

      expect(root).to be_valid
    end
  end

  describe "card collection guard" do
    [
      '<input name="card_number">',
      '<label for="payment">Card number</label><input id="payment">',
      '<label>CVV <input name="code"></label>',
      '<input autocomplete="cc-csc">',
      '<span id="card-label">Card number</span><input aria-labelledby="card-label">',
      '<span id="hint">Card number</span><span id="hint">Nickname</span><input aria-labelledby="hint">',
      '<span id="card-hint">CVV</span><span>Other</span><input aria-describedby="card-hint">',
      '<template><label>Card number <input name="n"></label></template>',
      '<template><template><label>CVV <input name="n"></label></template></template>',
      '<p>CVV</p><template id="hidden"></template><input name="sec">',
      '<div>CVV</div><template><b>hidden text</b></template><input name="sec">',
      '<p>Card number</p><template>hidden text</template><input name="n">',
      '<label>CVV <template><input name="sec"></template></label>',
      '<input name="number" aria-label="Credit or gift card number">',
      '<input name="payment_card_number">',
      '<input name="billing_cvv">',
      '<input name="cvv2">',
      '<input name="cardNumberInput">',
      '<input name="card_number_1">',
      '<input name="cardNo">',
      '<input name="cardNoInput">',
      '<input name="cardNoInput1">',
      '<input name="cardNumValue">',
      '<input name="card_num">',
      '<input name="cc_num">',
      '<input name="ccNumField">',
      '<input name="ccNumFieldId">',
      '<input name="card[number]">',
      '<input name="payment[card][number]">',
      '<input name="card.number">',
      '<input name="cc/number">',
      '<label for="n">Card num</label><input id="n">',
      '<label for="c">Card&nbsp;number</label><input id="c">',
      "<label>Card\u200Bnumber<input></label>",
      '<label for="c">Credit card</label><div id="c" contenteditable="true"></div>',
      '<div contenteditable="true" aria-label="Card number"></div>',
      '<div>CVV</div><input name="sec">',
      '<p>Card number</p><input name="n">',
      '<div>CVV</div><!-- invisible --><input name="sec">',
      "<div>CVV</div>" + "<!-- invisible -->" * 100 + '<input name="sec">',
      '<p>Card number</p><style>p { color: red; }</style><input name="n">',
      '<p>Card number</p><link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Inter"><input name="n">',
      '<div>CVV</div><x>removed by sanitizer</x><input name="sec">',
      '<svg><style><div></div><input name="card_number"><input name="cvv"></style></svg>',
      '<p>Card number</p><div><input name="n"></div>',
      '<div><p>CVV</p></div><div><span><input name="v"></span></div>',
      '<p>Card number</p><br><input name="n">',
      '<p>Card number</p><div><span>*</span><input name="n"></div>',
    ].each do |html|
      it "rejects #{html}" do
        page = described_class.new(pageable: user, custom_html: html)

        expect(page).not_to be_valid
        expect(page.errors[:custom_html]).to include("cannot collect card numbers or security codes")
      end
    end

    it "recognizes a request to enter a card number beside an input" do
      page = described_class.new(pageable: user, custom_html: '<p>Please enter your card number:</p><input name="number">')

      expect(page).not_to be_valid
      expect(page.errors[:custom_html]).to include("cannot collect card numbers or security codes")
    end

    it "allows nonpayment card numbers without ignoring a separate payment field" do
      page = described_class.new(pageable: user, custom_html: '<input name="gift_card_number"><input name="gift_card[number]"><input name="user[library_card_number]"><label>Library card number<input></label><input placeholder="Membership card number">')
      expect(page).to be_valid

      page.custom_html += '<input autocomplete="cc-number">'
      expect(page).not_to be_valid
    end

    it "stops at the nearest text before a wrapped field" do
      page = described_class.new(pageable: user, custom_html: '<p>Card number</p><p>Email</p><div><input name="email"></div>')

      page.send(:reject_card_collection_fields)

      expect(page.errors[:custom_html]).to be_empty
    end

    [
      '<div><input type="radio" name="method" value="card">Credit card</div><div><input type="radio" name="method" value="cash">Cash</div>',
      '<input type="radio" name="method" value="card">Credit card<br><input type="radio" name="method" value="cash">Cash',
      '<div><input type="radio" name="method" value="card">Credit card</div><div><input type="email" placeholder="Email"></div>',
      '<h2>Credit card</h2><form><input type="hidden" name="plan" value="pro"></form>',
    ].each do |html|
      it "allows a card named as a payment choice or heading in #{html}" do
        expect(described_class.new(pageable: user, custom_html: html)).to be_valid
      end
    end

    it "still rejects a card named right beside a field" do
      expect(described_class.new(pageable: user, custom_html: '<p>Credit card</p> <input name="n">')).not_to be_valid
    end

    it "finds a caption split across elements" do
      page = described_class.new(pageable: user, custom_html: '<p>Card <b>number</b></p><div><input name="n"></div>')

      expect(page).not_to be_valid
    end

    it "reads each text once when wrapped fields are nested" do
      html = "<div>" * 50 + " " * 1_000 + "</div><div><input></div>" * 50
      fragment = Nokogiri::HTML5.fragment(html)
      text_nodes = fragment.xpath(".//text()").to_a
      reads = 0
      allow(text_nodes.first).to receive(:text).and_wrap_original { |original| reads += 1; original.call }

      expect(described_class.new.send(:card_collection_result, fragment)).to be_nil
      expect(reads).to eq(1)
    end

    it "allows plain requests for nonpayment card numbers" do
      html = '<input placeholder="Enter your gift card number"><label>Your library card number<input></label><input title="Gift card number (optional)">'
      expect(described_class.new(pageable: user, custom_html: html)).to be_valid
    end

    it "uses the visible card prompt when a label contains hidden text" do
      html = "<label><span hidden>Gift </span>Card number<input></label>"
      expect(described_class.new(pageable: user, custom_html: html)).not_to be_valid
    end

    it "does not use textarea content to identify a nonpayment card" do
      html = '<label for="n">Please enter your <textarea hidden>gift </textarea>card number</label><input id="n">'
      expect(described_class.new(pageable: user, custom_html: html)).not_to be_valid
    end

    it "allows ordinary email and login code fields" do
      page = described_class.new(pageable: user, custom_html: '<p>We do not collect card numbers</p><label>Security code <input name="login_code"></label><input type="email" name="email"><input name="cardNotification"><div contenteditable="false" aria-label="Card number">Example</div>')

      expect(page).to be_valid
    end

    it "ignores hidden template text beside an ordinary field" do
      page = described_class.new(pageable: user, custom_html: '<template>CVV</template><input name="login_code">')

      expect(page).to be_valid
    end

    it "rejects a field flood before inspecting captions" do
      page = described_class.new(pageable: user, custom_html: "<input>" * (described_class::MAX_CUSTOM_HTML_FIELDS + 1))

      expect(Nokogiri::HTML).not_to receive(:fragment)
      expect(Ai::PageSanitizer).not_to receive(:sanitize)
      page.send(:reject_card_collection_fields)

      expect(page.errors[:custom_html]).to include("cannot contain more than 5,000 editable fields")
    end

    it "does not scan custom HTML already over the size limit" do
      page = described_class.new(pageable: user, custom_html: "x" * (described_class::MAX_CUSTOM_HTML_LENGTH + 1))
      allow(page).to receive(:content_moderation_check)

      expect(page).not_to receive(:reject_card_collection_fields)
      expect(page).not_to be_valid
      expect(page.errors[:custom_html]).not_to be_empty
    end

    it "checks a repeated aria-labelledby reference once" do
      page = described_class.new(pageable: user, custom_html: %(<p id="hint">#{"c" * 20_000}</p><input aria-labelledby="#{"hint " * 100}">))

      page.send(:reject_card_collection_fields)

      expect(page.errors[:custom_html]).to be_empty
    end

    it "checks labels shared by many fields once" do
      page = described_class.new(pageable: user, custom_html: %(<label for="n">#{"c" * 20_000}</label>) + '<input id="n">' * 100)

      page.send(:reject_card_collection_fields)

      expect(page.errors[:custom_html]).to be_empty
    end

    it "rejects excessive distinct form label text" do
      stub_const("Page::MAX_CARD_DESCRIPTION_BYTES", 80)
      page = described_class.new(pageable: user, custom_html: %(<div id="one"><div id="two">#{"c" * 50}</div></div><input aria-labelledby="one two">))

      page.send(:reject_card_collection_fields)

      expect(page.errors[:custom_html]).to include("contains too much form label text")
    end

    it "allows removing a previously published page" do
      page = described_class.create!(pageable: user, custom_html: "<h1>Store</h1>")
      page.custom_html = nil

      expect(page).to be_valid
    end
  end

  describe "concurrent root page saves" do
    # Each save runs on its own connection and has to see the other's committed
    # rows, so this group cannot run inside the fixture transaction.
    self.use_transactional_tests = false

    let!(:owners) { create_list(:user, 2) }

    after do
      Page.where(pageable_type: "User", pageable_id: owners.map(&:id)).delete_all
      User.where(id: owners.map(&:id)).delete_all
    end

    # Holds every save after validation and before its INSERT until all of them
    # got there, the interleaving two concurrent API saves hit in production.
    def save_root_pages_concurrently(pageables)
      barrier = Concurrent::CyclicBarrier.new(pageables.size)
      allow_any_instance_of(described_class).to receive(:sanitize_html).and_wrap_original do |original, *args|
        barrier.wait(10) || raise("the other save never reached its INSERT")
        original.call(*args)
      end

      threads = pageables.map do |pageable|
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            described_class.create!(pageable:, custom_html: "<h1>Root</h1>")
            nil
          rescue => e
            e
          end
        end
      end
      threads.map { _1.join(20)&.value }
    end

    it "does not deadlock two owners that create their first root page at the same time" do
      results = save_root_pages_concurrently(owners)

      expect(results).to eq([nil, nil])
      expect(described_class.roots.where(pageable: owners).count).to eq(2)
    end

    it "lets the database keep one root page when two saves race for the same owner" do
      results = save_root_pages_concurrently([owners.first, owners.first])

      expect(results.compact.map(&:class)).to eq([ActiveRecord::RecordNotUnique])
      expect(described_class.roots.where(pageable: owners.first).count).to eq(1)
    end
  end

  describe "content moderation" do
    let(:strategy_result) { Struct.new(:status, :reasoning, keyword_init: true) }

    def stub_strategies(blocklist: "compliant", classifier: "compliant", prompt: "compliant", reasons: [])
      {
        ContentModeration::Strategies::BlocklistStrategy => blocklist,
        ContentModeration::Strategies::ClassifierStrategy => classifier,
        ContentModeration::Strategies::PromptStrategy => prompt,
      }.each do |klass, status|
        allow(klass).to receive(:new).and_return(
          instance_double(klass, perform: strategy_result.new(status:, reasoning: status == "flagged" ? reasons : []))
        )
      end
    end

    before do
      Feature.activate(:content_moderation)
      stub_strategies
    end

    it "blocks a page whose content is flagged and tells the seller what to change" do
      stub_strategies(blocklist: "flagged", reasons: ["OpenAI moderation flagged: violence (score: 0.95, threshold: 0.9)"])

      page = described_class.new(pageable: user, slug: "about", title: "About", custom_html: "<p>Anything</p>")

      expect(page).not_to be_valid
      expect(page.errors[:base].first).to include("violent content")
      expect(page.errors[:base].first).to include("About")
    end

    it "tells a seller with no published product to list one when a spam flag blocks their page" do
      stub_strategies(prompt: "flagged", reasons: ["spam: brand links only"])

      page = described_class.new(pageable: user, custom_html: "<p>Anything</p>")

      expect(page).not_to be_valid
      expect(page.errors[:base].first).to include("Publish a product first")
    end

    it "saves a page whose content passes" do
      page = described_class.new(pageable: user, slug: "about", title: "About", custom_html: "<p>Hand-lettered posters</p>")

      expect(page).to be_valid
    end

    it "moderates the root custom HTML takeover as well as slugged pages" do
      stub_strategies(blocklist: "flagged", reasons: ["Matched blocked word: forbidden"])

      expect(described_class.new(pageable: user, custom_html: "<p>Anything</p>")).not_to be_valid
    end

    it "moderates rich text pages written in the editor" do
      stub_strategies(blocklist: "flagged", reasons: ["Matched blocked word: forbidden"])

      expect(described_class.new(pageable: user, slug: "about", title: "About", content: "<p>Anything</p>")).not_to be_valid
    end

    it "moderates a save that changes only the SEO description" do
      page = create(:user_page, pageable: user)
      stub_strategies(blocklist: "flagged", reasons: ["Blocklist match"])

      page.seo_description = "Anything"

      expect(page).not_to be_valid
    end

    it "does not re-moderate a save that leaves the content alone" do
      page = described_class.create!(pageable: user, slug: "about", title: "About", content: "<p>Hi</p>")
      expect(ContentModeration::ContentExtractor).not_to receive(:new)

      page.update!(slug: "about-us")
    end

    it "skips moderation for VIP creators" do
      stub_strategies(blocklist: "flagged", reasons: ["Matched blocked word: forbidden"])
      allow(user).to receive(:vip_creator?).and_return(true)

      expect(described_class.new(pageable: user, slug: "about", title: "About", content: "<p>Anything</p>")).to be_valid
    end

    it "moderates the submitted HTML rather than the sanitized result" do
      # marquee is dropped by the sanitizer but its text is visible to the
      # extractor, so this text only reaches moderation if the check runs on the
      # submitted document.
      expect(ContentModeration::Strategies::BlocklistStrategy).to receive(:new) do |text:, image_urls:|
        expect(text).to include("hiddenFromSanitizer")
        instance_double(ContentModeration::Strategies::BlocklistStrategy, perform: strategy_result.new(status: "compliant", reasoning: []))
      end

      described_class.new(pageable: user, slug: "about", title: "About", custom_html: "<p>Visible copy</p><marquee>hiddenFromSanitizer</marquee>").valid?
    end

    it "sends a video's poster to the classifier and never the video file itself" do
      # gumroad-private#1728: the video src rode along with the poster, and a
      # file over OpenAI's limit then blocked the publish for good. Asserted at
      # the save rather than on the extractor alone, because the poster has to
      # survive the sanitizer and reach the strategy for the page to publish.
      expect(ContentModeration::Strategies::ClassifierStrategy).to receive(:new) do |text:, image_urls:, max_images:, image_urls_are_stored:|
        expect(image_urls).to eq(["https://cdn.example.com/frame.jpg"])
        # A page's custom_html is the storage, so nothing re-signs its URLs.
        expect(image_urls_are_stored).to eq(true)
        instance_double(ContentModeration::Strategies::ClassifierStrategy,
                        perform: strategy_result.new(status: "compliant", reasoning: []))
      end

      page = described_class.new(
        pageable: user, slug: "about", title: "About",
        custom_html: %(<video src="https://public-files.gumroad.com/clip.mov" poster="https://cdn.example.com/frame.jpg"></video>)
      )

      expect(page).to be_valid
    end

    it "lets a seller unpublish a page without waiting on the moderation service" do
      page = described_class.create!(pageable: user, custom_html: "<p>Hand-lettered posters</p>")
      stub_strategies(blocklist: "flagged", reasons: ["Matched blocked word: forbidden"])
      expect(ContentModeration::ContentExtractor).not_to receive(:new)

      page.custom_html = nil

      expect(page).to be_valid
    end
  end

  describe "SEO fields" do
    it "squishes whitespace and stores a blank value as nil" do
      page = create(:user_page, pageable: user, seo_title: "  Hand-lettered   posters ", seo_description: " \n ")

      expect(page.seo_title).to eq("Hand-lettered posters")
      expect(page.seo_description).to be_nil
    end

    it "limits the SEO title and description to what a search result shows" do
      page = build(:user_page, pageable: user,
                               seo_title: "a" * (described_class::MAX_SEO_TITLE_LENGTH + 1),
                               seo_description: "a" * (described_class::MAX_SEO_DESCRIPTION_LENGTH + 1))

      expect(page).not_to be_valid
      expect(page.errors[:seo_title]).to be_present
      expect(page.errors[:seo_description]).to be_present
    end
  end

  describe "slugged pages (first-class Pages)" do
    it "requires a title" do
      page = described_class.new(pageable: user, slug: "about", content: "<p>Hi</p>")

      expect(page).not_to be_valid
      expect(page.errors[:title]).to be_present
    end

    it "rejects slugs with invalid characters" do
      %w[About about_me -about about- a--b].each do |slug|
        page = described_class.new(pageable: user, slug:, title: "About", content: "<p>Hi</p>")
        expect(page).not_to be_valid, "expected #{slug.inspect} to be invalid"
      end
    end

    it "accepts well-formed slugs" do
      %w[about about-me faq2 a-b-c].each do |slug|
        page = described_class.new(pageable: user, slug:, title: "About", content: "<p>Hi</p>")
        expect(page).to be_valid, "expected #{slug.inspect} to be valid: #{page.errors.full_messages}"
      end
    end

    it "rejects reserved slugs that would shadow storefront routes" do
      %w[l d p posts library follow subscribe pages profile edit].each do |slug|
        page = described_class.new(pageable: user, slug:, title: "About", content: "<p>Hi</p>")
        expect(page).not_to be_valid, "expected #{slug.inspect} to be reserved"
        expect(page.errors[:slug]).to include("is reserved")
      end
    end

    it "enforces slug uniqueness per owner but not across owners" do
      described_class.create!(pageable: user, slug: "about", title: "About", content: "<p>Hi</p>")

      duplicate = described_class.new(pageable: user, slug: "about", title: "About again", content: "<p>Hi</p>")
      expect(duplicate).not_to be_valid

      other_owner = described_class.new(pageable: create(:user), slug: "about", title: "About", content: "<p>Hi</p>")
      expect(other_owner).to be_valid
    end

    it "only allows users to have slugged pages" do
      page = described_class.new(pageable: product, slug: "about", title: "About", content: "<p>Hi</p>")

      expect(page).not_to be_valid
      expect(page.errors[:pageable_type]).to be_present
    end

    describe ".generate_slug_for" do
      it "parameterizes the title" do
        expect(described_class.generate_slug_for(user, "About Me!")).to eq("about-me")
      end

      it "falls back to 'page' when the title has no URL-safe characters" do
        expect(described_class.generate_slug_for(user, "!!!")).to eq("page")
      end

      it "numbers the slug when it collides with an existing page" do
        described_class.create!(pageable: user, slug: "about", title: "About", content: "<p>Hi</p>")

        expect(described_class.generate_slug_for(user, "About")).to eq("about-2")
      end

      it "numbers the slug when it collides with a reserved slug" do
        expect(described_class.generate_slug_for(user, "Posts")).to eq("posts-2")
      end

      it "truncates long titles so the slug fits within the length limit" do
        long_title = (["word"] * 40).join(" ") # 199 characters — valid title, but slugs to ~199
        slug = described_class.generate_slug_for(user, long_title)

        expect(slug.length).to be <= Page::MAX_SLUG_LENGTH
        expect(slug).not_to end_with("-")
        expect(described_class.new(pageable: user, slug:, title: long_title, content: "<p>Hi</p>")).to be_valid
      end

      it "keeps numbered candidates within the length limit when the base uses the full length" do
        long_title = (["word"] * 40).join(" ")
        first_slug = described_class.generate_slug_for(user, long_title)
        described_class.create!(pageable: user, slug: first_slug, title: long_title, content: "<p>Hi</p>")

        second_slug = described_class.generate_slug_for(user, long_title)

        expect(second_slug.length).to be <= Page::MAX_SLUG_LENGTH
        expect(second_slug).to end_with("-2")
        expect(second_slug).not_to eq(first_slug)
      end
    end

    it "sanitizes rich text content down to editor-supported markup" do
      page = described_class.create!(
        pageable: user, slug: "about", title: "About",
        content: %(<p>Hello</p><script>alert(1)</script><p onclick="alert(2)">World</p>)
      )

      expect(page.reload.content).to include("<p>Hello</p>")
      expect(page.content).not_to include("<script>")
      expect(page.content).not_to include("onclick")
    end

    it "drops upsell-card nodes that the published static page cannot render" do
      page = described_class.create!(
        pageable: user, slug: "about", title: "About",
        content: %(<p>Hello</p><upsell-card productid="abc"></upsell-card><p>World</p>)
      )

      expect(page.reload.content).to include("<p>Hello</p>")
      expect(page.content).to include("<p>World</p>")
      expect(page.content).not_to include("upsell-card")
    end

    it "strips unsafe URI schemes from links while keeping safe ones" do
      page = described_class.create!(
        pageable: user, slug: "links", title: "Links",
        content: <<~HTML
          <p><a href="https://example.com">safe</a></p>
          <p><a href="javascript:alert(1)">js</a></p>
          <p><a href="JaVaScRiPt:alert(1)">js mixed case</a></p>
          <p><a href="java&#115;cript:alert(1)">js entity-encoded</a></p>
          <p><a href="data:text/html,<script>alert(1)</script>">data uri</a></p>
          <p><a href="vbscript:msgbox(1)">vbscript</a></p>
          <img src="javascript:alert(1)">
        HTML
      )

      content = page.reload.content
      expect(content).to include(%(href="https://example.com"))
      expect(content.downcase).not_to include("javascript:")
      expect(content).not_to include("data:text/html")
      expect(content).not_to include("vbscript:")
    end

    it "keeps custom_html and content independent so an agent takeover wins over rich text" do
      page = described_class.create!(pageable: user, slug: "studio", title: "Studio", content: "<p>Rich text</p>")
      page.update!(custom_html: "<h1>Custom</h1>")

      expect(page.reload.custom_html).to include("Custom")
      expect(page.content).to include("Rich text")
    end
  end

  describe "associations" do
    it "scopes User#page to the root page and User#pages to slugged pages" do
      root = described_class.create!(pageable: user, custom_html: "<h1>Root</h1>")
      slugged = described_class.create!(pageable: user, slug: "about", title: "About", content: "<p>Hi</p>")

      expect(user.reload.page).to eq(root)
      expect(user.pages).to eq([slugged])
    end
  end
end
