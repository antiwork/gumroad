# frozen_string_literal: true

require "spec_helper"

describe SellerProfile do
  describe "SEO fields" do
    let(:seller_profile) { create(:user).seller_profile }

    it "squishes whitespace and stores a blank value as nil" do
      seller_profile.update!(seo_title: "  Hand-lettered   posters ", seo_description: " ")

      expect(seller_profile.seo_title).to eq("Hand-lettered posters")
      expect(seller_profile.seo_description).to be_nil
    end

    it "limits the SEO title and description to what a search result shows" do
      seller_profile.assign_attributes(seo_title: "a" * (Page::MAX_SEO_TITLE_LENGTH + 1),
                                       seo_description: "a" * (Page::MAX_SEO_DESCRIPTION_LENGTH + 1))

      expect(seller_profile).not_to be_valid
      expect(seller_profile.errors[:seo_title]).to be_present
      expect(seller_profile.errors[:seo_description]).to be_present
    end
  end

  describe "layout" do
    let(:seller_profile) { create(:user).seller_profile }

    it "is classic until the seller picks another one" do
      expect(seller_profile.profile_layout).to eq("classic")
      seller_profile.update!(profile_layout: "centered")
      expect(described_class.find(seller_profile.id).profile_layout).to eq("centered")
    end

    it "refuses a layout that does not exist" do
      seller_profile.profile_layout = "masonry"
      expect(seller_profile).not_to be_valid
    end
  end

  describe "share image" do
    let(:seller_profile) { create(:user).seller_profile }

    def attach_share_image(fixture: "smilie.png", content_type: "image/png")
      seller_profile.share_image.attach(
        io: File.open(Rails.root.join("spec", "support", "fixtures", fixture)),
        filename: fixture,
        content_type:
      )
    end

    it "resolves no URL until the seller uploads one" do
      expect(seller_profile.share_image_url).to be_nil
    end

    it "resolves the uploaded image's URL" do
      attach_share_image
      seller_profile.save!

      expect(seller_profile.share_image_url).to eq(seller_profile.share_image.url)
    end

    it "resolves no URL when the storage URL cannot be built" do
      attach_share_image
      seller_profile.save!
      allow(seller_profile.share_image).to receive(:url).and_raise(Aws::Sigv4::Errors::MissingCredentialsError)

      expect(seller_profile.share_image_url).to be_nil
    end

    it "rejects a file that is not a JPG or PNG" do
      attach_share_image(fixture: "test.pdf", content_type: "application/pdf")

      expect(seller_profile).not_to be_valid
      expect(seller_profile.errors[:base]).to include(a_string_matching(/JPG or PNG/))
    end

    it "rejects a blob already attached to another record" do
      other_user = create(:user)
      other_user.avatar.attach(
        io: File.open(Rails.root.join("spec", "support", "fixtures", "smilie.png")),
        filename: "smilie.png",
        content_type: "image/png"
      )
      seller_profile.share_image = other_user.avatar.blob

      expect(seller_profile).not_to be_valid
      expect(seller_profile.errors[:base]).to include(a_string_matching(/already used elsewhere/))
    end

    it "accepts its own share image again" do
      attach_share_image
      seller_profile.save!
      seller_profile.share_image = seller_profile.share_image.blob

      expect(seller_profile).to be_valid
    end

    it "rejects an image over the size limit" do
      # Nothing is uploaded for this one: the size check reads the byte count
      # off the blob, so an identified blob is enough to exercise it.
      blob = ActiveStorage::Blob.create!(
        filename: "huge.png",
        byte_size: described_class::MAXIMUM_SHARE_IMAGE_FILE_SIZE + 1,
        checksum: Digest::MD5.base64digest("pixels"),
        content_type: "image/png",
        identified: true
      )
      seller_profile.share_image.attach(blob)

      expect(seller_profile).not_to be_valid
      expect(seller_profile.errors[:base]).to include(a_string_matching(/smaller than/))
    end
  end

  describe "banner" do
    let(:seller_profile) { create(:seller_profile) }

    def attach_banner(fixture: "smilie.png", content_type: "image/png")
      seller_profile.banner.attach(
        io: File.open(Rails.root.join("spec", "support", "fixtures", fixture)),
        filename: fixture,
        content_type:
      )
    end

    it "resolves no URL until the seller uploads one" do
      expect(seller_profile.banner_url).to be_nil
    end

    it "serves the upload until the display variant exists, then the variant" do
      attach_banner
      expect(seller_profile.banner_url).to eq(seller_profile.banner.url)

      variant = seller_profile.banner.variant(:display).processed
      expect(seller_profile.reload.banner_url).to eq(variant.url)
      expect(variant.url).not_to eq(seller_profile.banner.url)
    end

    it "makes the display variant in a job after the upload" do
      expect { attach_banner }.to have_enqueued_job(ActiveStorage::TransformJob)
    end

    it "resolves no URL when the storage URL cannot be built" do
      attach_banner
      allow(seller_profile.banner).to receive(:variant).and_raise(Aws::Sigv4::Errors::MissingCredentialsError)

      expect(seller_profile.banner_url).to be_nil
    end

    it "rejects a file that is not a JPG or PNG" do
      attach_banner(fixture: "test.pdf", content_type: "application/pdf")

      expect(seller_profile.errors[:base]).to eq(["Please upload a banner in JPG or PNG format."])
    end

    it "rejects a blob already attached to another record" do
      other_user = create(:user)
      other_user.avatar.attach(
        io: File.open(Rails.root.join("spec", "support", "fixtures", "smilie.png")),
        filename: "smilie.png",
        content_type: "image/png"
      )
      seller_profile.banner = other_user.avatar.blob

      expect(seller_profile).not_to be_valid
      expect(seller_profile.errors[:base]).to eq(["That image is already used elsewhere. Please upload a new banner."])
    end

    it "rejects an image over the size limit" do
      blob = ActiveStorage::Blob.create!(
        filename: "huge.png",
        byte_size: described_class::MAXIMUM_BANNER_FILE_SIZE + 1,
        checksum: Digest::MD5.base64digest("pixels"),
        content_type: "image/png",
        identified: true
      )
      seller_profile.banner = blob

      expect(seller_profile).not_to be_valid
      expect(seller_profile.errors[:base]).to eq(["Please upload a banner smaller than 5 MB."])
    end
  end

  describe "#custom_styles" do
    subject { create(:seller_profile, highlight_color: "#009a49", font: "Roboto Mono", background_color: "#000000") }

    it "has CSS for background color, accent color, and font" do
      # APCA reads white as the readable text colour on this green, but white on #009a49 is only
      # 3.67:1, so the displayed accent is darkened to #008941 (0 137 65) to clear 4.5:1. The saved
      # colour is unchanged and is what --accent carries.
      expect(subject.custom_styles).to include("--accent: 0 154 73;--accent-with-text: 0 137 65")
      expect(subject.custom_styles).to include("--contrast-accent: 255 255 255")
      expect(subject.reload.highlight_color).to eq("#009a49")
      expect(subject.custom_styles).to include("--filled: 0 0 0")
      expect(subject.custom_styles).to include("--body-bg: #000000")
      expect(subject.custom_styles).to include("--color: 255 255 255")
      expect(subject.custom_styles).to include("--danger: 220 52 30;--contrast-danger: 255 255 255")
      expect(subject.custom_styles).to include("--font-family: \"Roboto Mono\", \"ABC Favorit\", monospace")
    end

    it "rebuilds CSS when custom style attribute is saved" do
      subject.update_attribute(:highlight_color, "#ff90e8")
      expect(Rails.cache.exist?(subject.custom_style_cache_name)).to eq(false)
      expect(subject.custom_styles).to include("--accent: 255 144 232;--accent-with-text: 255 144 232;--contrast-accent: 0 0 0")

      subject.update_attribute(:background_color, "#fff")
      expect(Rails.cache.exist?(subject.custom_style_cache_name)).to eq(false)
      expect(subject.custom_styles).to include("--filled: 255 255 255")
      expect(subject.custom_styles).to include("--color: 0 0 0")

      subject.update_attribute(:font, "ABC Favorit")
      expect(Rails.cache.exist?(subject.custom_style_cache_name)).to eq(false)
      expect(subject.custom_styles).to include("--font-family: \"ABC Favorit\", \"ABC Favorit\", sans-serif")
      expect(Rails.cache.exist?(subject.custom_style_cache_name)).to eq(true)
    end

    it "sets the radius and button hover tokens, with stock values by default" do
      expect(subject.custom_styles).to include("--radius: 0.25rem;--button-hover-offset: 0.25rem")

      subject.update!(border_radius: "large")
      expect(Rails.cache.exist?(subject.custom_style_cache_name)).to eq(false)
      expect(subject.custom_styles).to include("--radius: 1rem")

      subject.update!(button_hover: "none")
      expect(Rails.cache.exist?(subject.custom_style_cache_name)).to eq(false)
      expect(subject.custom_styles).to include("--button-hover-offset: 0rem")
    end

    it "expires cached CSS" do
      subject.custom_styles
      expect(Rails.cache.exist?(subject.custom_style_cache_name)).to eq(true)

      travel_to(described_class::CUSTOM_STYLES_CACHE_TTL.from_now + 1.second) do
        expect(Rails.cache.exist?(subject.custom_style_cache_name)).to eq(false)
      end
    end

    it "keeps cached CSS until the theme update commits" do
      subject.custom_styles

      subject.transaction do
        subject.update!(highlight_color: "#ff90e8")
        expect(Rails.cache.exist?(subject.custom_style_cache_name)).to eq(true)
      end

      expect(Rails.cache.exist?(subject.custom_style_cache_name)).to eq(false)
    end

    it "picks the accent text colour by contrast, not by HSL lightness" do
      # A bright green accent reads as "dark" to HSL lightness (54.9%, just under the old 55%
      # cutoff) and used to get white text at 1.37:1. Black is 15.36:1 against it.
      subject.update_attribute(:highlight_color, "#19ff1d")

      expect(subject.custom_styles).to include("--accent: 25 255 29;--accent-with-text: 25 255 29;--contrast-accent: 0 0 0")
    end

    it "gives a saturated red accent white text by darkening only the displayed colour" do
      # The regression this replaced: black narrowly wins the WCAG comparison on #ff0000 (5.25:1 vs
      # 4.00:1), so a red pay button rendered its price in black, which sellers read as broken.
      subject.update_attribute(:highlight_color, "#ff0000")

      expect(subject.custom_styles).to include("--accent: 255 0 0;--accent-with-text: 238 0 0")
      expect(subject.custom_styles).to include("--contrast-accent: 255 255 255")
      expect(subject.reload.highlight_color).to eq("#ff0000")
    end

    it "gives the same accent text colour to visually identical colours either side of the old cutoff" do
      subject.update_attribute(:highlight_color, "#19ff1d")
      just_under_the_old_cutoff = subject.custom_styles[/--contrast-accent: [\d ]+/]

      subject.update_attribute(:highlight_color, "#1aff1e")
      just_over_the_old_cutoff = subject.custom_styles[/--contrast-accent: [\d ]+/]

      expect(just_under_the_old_cutoff).to eq(just_over_the_old_cutoff)
    end

    it "expands a legacy three-digit accent colour rather than breaking on it" do
      # Normal saves reject short hex, but legacy raw writes bypassed the validator.
      subject.update_column(:highlight_color, "#0f0")
      subject.reload

      expect(subject.custom_styles).to include("--accent: 0 255 0")
    end

    it "does not compile stored values that can inject SCSS" do
      subject.custom_styles
      subject.update_column(
        :highlight_color,
        "#ffffff\n)}; } body { display:none !important; } :root { --x: \#{split-color(#ffffff"
      )

      expect(subject.reload.custom_styles).to eq("")
    end

    it "does not compile an unknown stored radius or button hover value" do
      subject.custom_styles
      subject.update_column(:border_radius, "1rem; } body { display: none }")
      expect(subject.reload.custom_styles).to eq("")

      subject.update_columns(border_radius: "small", button_hover: "0; } body { display: none }")
      expect(subject.reload.custom_styles).to eq("")
    end

    it "does not return cached CSS for an unsafe stored font" do
      subject.custom_styles
      subject.update_column(:font, "Roboto Mono; } body { display: none }")

      expect(subject.reload.custom_styles).to eq("")
    end
  end

  describe "validations" do
    it "normalizes legacy three-digit colours on save" do
      subject = build(:seller_profile, background_color: "#fff", highlight_color: "#0F0")

      subject.save!

      expect(subject).to have_attributes(background_color: "#ffffff", highlight_color: "#00ff00")
    end

    it "rejects a radius or button hover outside the choices" do
      subject = build(:seller_profile, border_radius: "huge", button_hover: "bounce")

      expect(subject).not_to be_valid
      expect(subject.errors[:border_radius]).to include("is not included in the list")
      expect(subject.errors[:button_hover]).to include("is not included in the list")
    end

    it "rejects a colour with a valid first line and trailing content" do
      subject = build(:seller_profile, highlight_color: "#ffffff\nbody { display: none }")

      expect(subject).not_to be_valid
      expect(subject.errors[:highlight_color]).to include("is not a valid hexadecimal color")
    end
  end

  describe "text colour helpers" do
    subject { create(:seller_profile, highlight_color: "#19ff1d", background_color: "#0a0a0a") }

    it "picks readable text for the accent and background colours" do
      expect(subject.text_color_on_highlight).to eq("#000000")
      expect(subject.text_color_on_background).to eq("#ffffff")
    end

    it "leaves an accent that can already carry readable text exactly as the seller saved it" do
      expect(subject.accent_color_for_text_areas).to eq("#19ff1d")
      expect(subject.highlight_color).to eq("#19ff1d")
    end

    it "picks text that contrasts with the body text colour for filled primary surfaces" do
      # --primary is the body text colour, so --contrast-primary sits on top of that.
      expect(subject.text_color_on_primary).to eq("#000000")
    end

    it "fills an email button with the accent and borders it with the accent too" do
      expect(subject.email_primary_button_style).to eq("background-color: #19ff1d; color: #000000; border-color: #19ff1d; mso-border-alt: solid #19ff1d 8pt;")
    end

    it "gives an email button a visible border when its accent matches the surface behind it" do
      profile = build(:seller_profile, highlight_color: "#ffffff", background_color: "#ffffff")

      expect(profile.email_primary_button_style).to start_with("background-color: #ffffff; color: #000000; border-color: #")
      expect(profile.email_primary_button_style).not_to include("border-color: #ffffff")
      expect(profile.email_primary_button_style(surface: "#000000")).to end_with("border-color: #ffffff; mso-border-alt: solid #ffffff 8pt;")
    end

    it "repeats the theme for a post email's wrapper, with a font list that is safe inside a style attribute" do
      expect(subject.email_body_style).to eq(%(background-color: #0a0a0a; color: #ffffff; font-family: '#{subject.font}', 'ABC Favorit', sans-serif;))
    end

    it "gives the email footer the wordmark that stays visible on the background" do
      expect(subject.email_wordmark_image_path).to eq("email/wordmark_logo_light.png")
      expect(build(:seller_profile, background_color: "#ffffff").email_wordmark_image_path).to eq("email/wordmark_logo.png")
    end

    describe "#email_follows_reader_color_scheme?" do
      let(:seller) { create(:user) }

      it "is true for a seller on the default background once the feature is on for them" do
        profile = build(:seller_profile, seller:, background_color: "#FFFFFF")
        expect(profile.email_follows_reader_color_scheme?).to eq(false)

        Feature.activate_user(:post_email_reader_color_scheme, seller)

        expect(profile.email_follows_reader_color_scheme?).to eq(true)
        expect(profile.email_wordmark_image_path).to eq("email/wordmark_logo_on_white.png")
      end

      it "is false for a seller who picked a background, so their look stays the same for every reader" do
        Feature.activate_user(:post_email_reader_color_scheme, seller)
        profile = build(:seller_profile, seller:, background_color: "#fafafa")

        expect(profile.email_follows_reader_color_scheme?).to eq(false)
        expect(profile.email_wordmark_image_path).to eq("email/wordmark_logo.png")
      end
    end
  end

  describe "#default_theme?" do
    it "is true until the seller changes any part of the look" do
      expect(build(:seller_profile).default_theme?).to eq(true)
      expect(build(:seller_profile, highlight_color: "#FF90E8").default_theme?).to eq(true)

      { font: "Inter", background_color: "#000000", highlight_color: "#009a49", border_radius: "none", button_hover: "none" }.each do |attribute, value|
        expect(build(:seller_profile, attribute => value).default_theme?).to eq(false)
      end
    end
  end

  describe "#custom_styles_with_visible_indicator" do
    it "keeps the saved highlight as the indicator where it shows on the background" do
      profile = build(:seller_profile, highlight_color: "#009a49", background_color: "#ffffff")

      expect(profile.custom_styles_with_visible_indicator).to eq("#{profile.custom_styles}\n:root { --indicator: 0 154 73; }")
    end

    it "moves the indicator away from a background the highlight vanishes into" do
      [["#ffffe0", "#ffffff"], ["#0a0a0a", "#101418"]].each do |highlight_color, background_color|
        styles = build(:seller_profile, highlight_color:, background_color:).custom_styles_with_visible_indicator
        rgb = styles[/--indicator: ([\d ]+);/, 1].split.map(&:to_i)

        expect(ContrastColor.ratio_between(format("#%02x%02x%02x", *rgb), background_color)).to be >= 3
      end
    end

    it "is empty when the theme cannot be rendered safely" do
      expect(build(:seller_profile, highlight_color: "red;}").custom_styles_with_visible_indicator).to eq("")
    end
  end

  describe "danger colour helpers" do
    it "keeps the standard red when it contrasts with the background" do
      subject = build(:seller_profile, background_color: "#ffffff")

      expect(subject.danger_color).to eq("#dc341e")
      expect(subject.text_color_on_danger).to eq("#ffffff")
    end

    it "uses a darker red on a light background where the standard red is not legible" do
      subject = build(:seller_profile, background_color: "#f8efe3")

      expect(subject.danger_color).to eq("#9b1c12")
      expect(ContrastColor.ratio_between(subject.danger_color, subject.background_color)).to be >= 4.5
    end

    it "falls back to readable neutral text when no red candidate contrasts" do
      subject = build(:seller_profile, background_color: "#dc341e")

      expect(subject.danger_color).to eq("#ffffff")
      expect(subject.text_color_on_danger).to eq("#000000")
    end
  end

  describe "#font_family" do
    subject { create(:seller_profile) }

    it "returns the active font, then ABC Favorit and a generic fallback" do
      expect(subject.font_family).to eq(%("ABC Favorit", "ABC Favorit", sans-serif))
    end

    it "returns a serif fallback for a serif font" do
      subject.update!(font: "Domine")
      expect(subject.font_family).to eq(%("Domine", "ABC Favorit", serif))
    end

    it "returns a monospace fallback for a monospace font" do
      subject.update!(font: "Roboto Mono")
      expect(subject.font_family).to eq(%("Roboto Mono", "ABC Favorit", monospace))
    end
  end

  describe "FONT_CHOICES" do
    it "matches the list the profile settings editor offers" do
      # The editor hardcodes its own copy of this list, so a font added here alone would never be
      # offered to sellers, and one added there alone would fail the inclusion validation on save.
      source = File.read(Rails.root.join("app", "javascript", "pages", "Settings", "Profile", "Show.tsx"))
      declaration = source[/const FONT_CHOICES = \[(.*?)\];/m, 1]
      expect(declaration).to be_present, "could not find FONT_CHOICES in Show.tsx"

      editor_fonts = declaration.scan(/"([^"]+)"/).flatten
      # The editor's first entry is the DEFAULT_PROFILE_FONT constant rather than a literal.
      expect([SellerProfile::FONT_CHOICES.first] + editor_fonts).to eq(SellerProfile::FONT_CHOICES)
    end
  end

  describe "#accent_color_for_indicators" do
    it "keeps the saved accent when it is already visible on the background" do
      subject = build(:seller_profile, highlight_color: "#009a49", background_color: "#f8efe3")

      expect(subject.accent_color_for_indicators).to eq("#009a49")
    end

    it "keeps the default pink on the default white background" do
      subject = build(:seller_profile, highlight_color: "#ff90e8", background_color: "#ffffff")

      expect(subject.accent_color_for_indicators).to eq("#ff90e8")
    end

    it "moves an accent that matches the background far enough to be seen" do
      subject = build(:seller_profile, highlight_color: "#ffffff", background_color: "#ffffff")

      indicator = subject.accent_color_for_indicators
      expect(indicator).not_to eq("#ffffff")
      expect(ContrastColor.ratio_between(indicator, "#ffffff")).to be >= ContrastColor::WCAG_AA_NON_TEXT
    end

    it "leaves the saved accent itself untouched" do
      subject = build(:seller_profile, highlight_color: "#ffffff", background_color: "#ffffff")
      subject.accent_color_for_indicators

      expect(subject.highlight_color).to eq("#ffffff")
    end
  end

  describe "font CSS sources" do
    it "builds one Stripe-compatible stylesheet containing every seller font" do
      source = described_class.seller_fonts_css_source

      expect(source).not_to include("ABC%20Favorit")
      described_class::FONT_CHOICES.without("ABC Favorit").each do |font|
        expect(source).to include("family=#{Addressable::URI.encode(font)}:wght@400;600")
      end
    end

    it "builds the active font's storefront stylesheet from the same source" do
      subject = build(:seller_profile, font: "Roboto Mono")

      expect(subject.font_css_source).to eq(
        "https://fonts.googleapis.com/css2?family=Roboto%20Mono:wght@400;600&display=swap"
      )
    end
  end
end
