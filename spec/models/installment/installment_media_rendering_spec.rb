# frozen_string_literal: true

require "spec_helper"

describe Installment do
  describe "#featured_image_url" do
    it "reads the image of a figure that opens the post" do
      post = build(:installment, message: %(<figure><img src="https://example.com/a.jpg"><figcaption>A</figcaption></figure><p>Text</p>))
      expect(post.featured_image_url).to eq("https://example.com/a.jpg")
    end

    it "is nil when the post opens with text, even with a figure further down" do
      post = build(:installment, message: %(<p>Text</p><figure><img src="https://example.com/a.jpg"></figure>))
      expect(post.featured_image_url).to be_nil
    end

    it "is nil without parsing when the post has no figure" do
      post = build(:installment, message: "<p>Only text</p>")
      expect(Nokogiri::HTML).not_to receive(:fragment)
      expect(post.featured_image_url).to be_nil
    end
  end

  describe "#message_with_inline_syntax_highlighting_and_upsells" do
    let(:installment) { create(:audience_installment, message:) }
    let(:rendered_message) { Capybara.string(installment.message_with_inline_syntax_highlighting_and_upsells) }

    # An embed reaches email as its thumbnail linked to the original, so the image's alt is all
    # that names the link.
    context "with a media embed that has a thumbnail" do
      let(:embed_url) { "https://www.youtube.com/watch?v=drMMDclhgsc" }
      let(:title_attribute) { %(data-title="Q4 2024 Antiwork All Hands") }
      let(:message) do
        %(<div class="tiptap__raw" #{title_attribute} data-url="#{embed_url}" data-thumbnail="https://i.ytimg.com/vi/drMMDclhgsc/maxresdefault.jpg"><iframe src="https://www.youtube-nocookie.com/embed/drMMDclhgsc"></iframe></div>)
      end

      it "names the link after the embed's title" do
        expect(rendered_message).to have_link("Q4 2024 Antiwork All Hands", href: embed_url, exact: true)
        expect(rendered_message).to have_css("img[src='https://i.ytimg.com/vi/drMMDclhgsc/maxresdefault.jpg']")
      end

      context "when the title contains an apostrophe" do
        let(:title_attribute) { %(data-title="Don't miss this") }

        it "keeps the whole title as the link's name" do
          expect(rendered_message).to have_link("Don't miss this", href: embed_url, exact: true)
        end
      end

      context "when the embed has no title" do
        let(:title_attribute) { "" }

        it "still names the link" do
          expect(rendered_message).to have_link("Open embedded media", href: embed_url, exact: true)
        end
      end
    end

    # The editor saves an image without an alt and has no field for one.
    context "with an image" do
      let(:caption) { "Our new studio" }
      let(:image) { %(<img src="https://example.com/studio.jpg">) }
      let(:message) { %(<figure>#{image}<p class="figcaption">#{caption}</p></figure>) }

      it "describes the image with its caption" do
        expect(rendered_message).to have_css("img[src='https://example.com/studio.jpg'][alt='Our new studio']")
      end

      context "when it has no caption" do
        let(:caption) { "" }

        it "leaves the alt for the seller to write instead of calling the image decorative" do
          expect(rendered_message).to have_css("img[src='https://example.com/studio.jpg']:not([alt])")
        end
      end

      context "when it is linked" do
        let(:image) { %(<a href="https://example.com/studio" target="_blank" rel="noopener noreferrer nofollow"><img src="https://example.com/studio.jpg"></a>) }

        it "names the link after the caption" do
          expect(rendered_message).to have_link("Our new studio", href: "https://example.com/studio", exact: true)
        end

        context "when it has no caption" do
          let(:caption) { "" }

          it "still names the link" do
            expect(rendered_message).to have_link("Image", href: "https://example.com/studio", exact: true)
          end
        end
      end
    end
  end
end
