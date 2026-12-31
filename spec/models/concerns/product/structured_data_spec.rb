# frozen_string_literal: true

require "spec_helper"

describe Product::StructuredData do
  let(:user) { create(:user, name: "John Doe") }
  let(:product) { create(:product, user:, name: "My Great Book") }

  describe "#structured_data" do
    context "when product is not an ebook" do
      before do
        product.update!(native_type: "digital")
      end

      context "without reviews" do
        it "returns a Product schema with an Offer but no aggregateRating" do
          data = product.structured_data

          expect(data["@context"]).to eq("https://schema.org")
          expect(data["@type"]).to eq("Product")
          expect(data["name"]).to eq("My Great Book")
          expect(data["url"]).to eq(product.long_url)
          expect(data).not_to have_key("aggregateRating")

          offer = data["offers"]
          expect(offer["@type"]).to eq("Offer")
          expect(offer["priceCurrency"]).to eq("USD")
          expect(offer["price"]).to eq(product.price_cents / 100.0)
          expect(offer["availability"]).to eq(Product::StructuredData::AVAILABILITY_IN_STOCK)
          expect(offer["url"]).to eq(product.long_url)
        end

        it "includes the sku as the unique permalink" do
          expect(product.structured_data["sku"]).to eq(product.unique_permalink)
        end

        it "includes the seller name as the brand" do
          expect(product.structured_data["brand"]).to eq({ "@type" => "Brand", "name" => "John Doe" })
        end

        context "when the seller has no name" do
          let(:user) { create(:user, name: nil) }

          it "omits brand" do
            expect(product.structured_data).not_to have_key("brand")
          end
        end

        context "when the product has a cover image" do
          before do
            allow(product).to receive(:social_share_image).and_return("https://static-2.gumroad.com/res/gumroad/assets/cover.jpg")
          end

          it "includes the image" do
            expect(product.structured_data["image"]).to eq("https://static-2.gumroad.com/res/gumroad/assets/cover.jpg")
          end
        end

        context "when the product has no cover image" do
          it "omits image" do
            expect(product.structured_data).not_to have_key("image")
          end
        end

        context "when the product has no live price" do
          before do
            product.prices.alive.each(&:mark_deleted!)
            product.reload
          end

          it "omits price but keeps the rest of the offer" do
            offer = product.structured_data["offers"]

            expect(offer).not_to have_key("price")
            expect(offer["priceCurrency"]).to eq("USD")
            expect(offer["availability"]).to eq(Product::StructuredData::AVAILABILITY_IN_STOCK)
          end
        end

        context "when the product has a NULL price_currency_type" do
          before do
            # update_column bypasses the setter, matching a legacy NULL row.
            # A NULL currency also matches no Price row, so price_cents is nil.
            product.update_column(:price_currency_type, nil)
            product.reload
          end

          it "renders the offer without priceCurrency and without price" do
            offer = product.structured_data["offers"]

            expect(offer).not_to have_key("priceCurrency")
            expect(offer).not_to have_key("price")
            expect(offer["availability"]).to eq(Product::StructuredData::AVAILABILITY_IN_STOCK)
          end

          context "when the product is a subscription with stale price rows" do
            let(:product) { create(:subscription_product, user:, name: "My Great Book", price_cents: 500) }

            it "omits the stale amount together with priceCurrency" do
              # The offer's amount comes from minimum_offer_price_cents, which
              # reads prices.alive.is_buy without a currency filter for
              # recurring products, so an amount survives the NULL currency.
              expect(product.reload.send(:minimum_offer_price_cents)).to eq(500)

              offer = product.structured_data["offers"]

              expect(offer).not_to have_key("priceCurrency")
              expect(offer).not_to have_key("price")
            end
          end
        end
      end

      context "with reviews disabled" do
        before do
          product.display_product_reviews = false
          product.save!
          create(:product_review_stat, link: product, reviews_count: 5, average_rating: 4.5,
                                       ratings_of_five_count: 4, ratings_of_four_count: 1)
        end

        it "returns a Product schema without aggregateRating" do
          data = product.structured_data

          expect(data["@type"]).to eq("Product")
          expect(data["offers"]["@type"]).to eq("Offer")
          expect(data).not_to have_key("aggregateRating")
        end
      end

      context "with reviews enabled and reviews present" do
        before do
          product.display_product_reviews = true
          product.save!
          create(:product_review_stat, link: product, reviews_count: 12, average_rating: 4.8,
                                       ratings_of_five_count: 10, ratings_of_four_count: 2)
        end

        it "returns a Product schema" do
          data = product.structured_data

          expect(data["@context"]).to eq("https://schema.org")
          expect(data["@type"]).to eq("Product")
        end

        it "includes the product name" do
          expect(product.structured_data["name"]).to eq("My Great Book")
        end

        it "includes the product URL" do
          expect(product.structured_data["url"]).to eq(product.long_url)
        end

        it "includes aggregateRating" do
          rating = product.structured_data["aggregateRating"]

          expect(rating["@type"]).to eq("AggregateRating")
          expect(rating["ratingValue"]).to eq(4.8)
          expect(rating["reviewCount"]).to eq(12)
          expect(rating["bestRating"]).to eq(5)
          expect(rating["worstRating"]).to eq(1)
        end

        it "includes an offer with price" do
          offer = product.structured_data["offers"]

          expect(offer["@type"]).to eq("Offer")
          expect(offer["priceCurrency"]).to eq("USD")
          expect(offer["price"]).to eq(product.price_cents / 100.0)
          expect(offer["availability"]).to eq(Product::StructuredData::AVAILABILITY_IN_STOCK)
          expect(offer["url"]).to eq(product.long_url)
        end

        context "when the product is priced in a non-USD currency" do
          before do
            product.update!(price_currency_type: "eur", price_cents: 2600)
            # cached_rate only reads the warm cache (no live fetch on render), so seed it
            # the way UpdateCurrenciesWorker does.
            Redis::Namespace.new(:currencies, redis: $redis).set("EUR", "0.81127")
          end

          it "converts the offer price to USD, matching the Merchant Center feed's price" do
            offer = product.structured_data["offers"]

            # 26.00 EUR at the test-fixture rate (0.81127 EUR/USD) — same conversion
            # MerchantCenterFeedService performs so a crawler sees the same figure.
            expect(offer["priceCurrency"]).to eq("USD")
            expect(offer["price"]).to eq(32.05)
          end

          it "falls back to the native price and currency when no conversion rate is available" do
            allow_any_instance_of(described_class).to receive(:cached_rate).and_return(nil)

            offer = product.structured_data["offers"]

            expect(offer["priceCurrency"]).to eq("EUR")
            expect(offer["price"]).to eq(26.0)
          end

          it "never performs a live exchange-rate fetch on a cache miss" do
            Redis::Namespace.new(:currencies, redis: $redis).del("EUR")
            expect(product).not_to receive(:query_rate)

            offer = product.structured_data["offers"]

            expect(offer["priceCurrency"]).to eq("EUR")
            expect(offer["price"]).to eq(26.0)
          end
        end

        context "when the product is priced in a zero-decimal currency" do
          before do
            product.update!(price_currency_type: "jpy", price_cents: 14_800)
          end

          it "divides the converted price by the USD scaling factor, not the product currency's" do
            Redis::Namespace.new(:currencies, redis: $redis).set("JPY", "148.0")

            offer = product.structured_data["offers"]

            # ¥14,800 at 148 JPY/USD is 10,000 USD cents. Dividing by the product
            # currency's factor (1 for JPY) instead of USD's would publish 10000.0.
            expect(offer["priceCurrency"]).to eq("USD")
            expect(offer["price"]).to eq(100.0)
          end

          it "falls back to the native major-unit price when no conversion rate is available" do
            allow_any_instance_of(described_class).to receive(:cached_rate).and_return(nil)

            offer = product.structured_data["offers"]

            expect(offer["priceCurrency"]).to eq("JPY")
            expect(offer["price"]).to eq(14_800.0)
          end
        end

        context "when the product is pay-what-you-want with no minimum" do
          before do
            product.price_cents = 0
            product.customizable_price = true
            product.save!
          end

          it "includes price as 0 in the offer" do
            offer = product.structured_data["offers"]

            expect(offer["price"]).to eq(0.0)
          end
        end

        context "when the product is buy-and-rent" do
          before do
            product.update!(price_cents: 500, purchase_type: :buy_and_rent, rental_price_cents: 300)
          end

          it "uses the lower rental price in the offer" do
            offer = product.structured_data["offers"]

            expect(offer["price"]).to eq(3.0)
          end
        end

        context "when the product is a subscription with multiple recurrences" do
          let(:product) { create(:subscription_product, user:, name: "My Great Book", price_cents: 500) }

          before do
            create(:price, link: product, recurrence: BasePrice::Recurrence::YEARLY, price_cents: 4000)
            product.reload
          end

          it "uses the lowest recurrence price in the offer" do
            offer = product.structured_data["offers"]

            expect(offer["price"]).to eq(5.0)
          end
        end

        context "when the product has a sales limit with remaining stock" do
          before do
            product.update!(max_purchase_count: 10)
          end

          it "sets availability to LimitedAvailability" do
            expect(product.structured_data["offers"]["availability"]).to eq(Product::StructuredData::AVAILABILITY_LIMITED)
          end
        end

        context "when the product is sold out" do
          before do
            product.update!(max_purchase_count: 10)
            allow(product).to receive(:remaining_for_sale_count).and_return(0)
          end

          it "sets availability to SoldOut" do
            expect(product.structured_data["offers"]["availability"]).to eq(Product::StructuredData::AVAILABILITY_SOLD_OUT)
          end
        end

        context "when the product isn't sold on its own" do
          before do
            Feature.activate_user(:add_on_only_products, user)
            product.update!(add_on_only: true)
          end

          it "omits the offer, because the page doesn't sell the product" do
            data = product.structured_data

            expect(data["name"]).to eq("My Great Book")
            expect(data).not_to have_key("offers")
          end
        end
      end
    end

    context "when product is an ebook" do
      before do
        product.update!(native_type: Link::NATIVE_TYPE_EBOOK)
      end

      it "returns structured data with correct schema.org format" do
        data = product.structured_data

        expect(data["@context"]).to eq("https://schema.org")
        expect(data["@type"]).to eq("Book")
      end

      it "includes the product name" do
        data = product.structured_data

        expect(data["name"]).to eq("My Great Book")
      end

      it "includes an offer" do
        offer = product.structured_data["offers"]

        expect(offer["@type"]).to eq("Offer")
        expect(offer["priceCurrency"]).to eq("USD")
        expect(offer["price"]).to eq(product.price_cents / 100.0)
        expect(offer["availability"]).to eq(Product::StructuredData::AVAILABILITY_IN_STOCK)
        expect(offer["url"]).to eq(product.long_url)
      end

      it "includes the author information" do
        data = product.structured_data

        expect(data["author"]).to eq({
                                       "@type" => "Person",
                                       "name" => "John Doe"
                                     })
      end

      it "includes the product URL" do
        data = product.structured_data

        expect(data["url"]).to eq(product.long_url)
      end

      context "with description" do
        context "when custom_summary is present" do
          let(:custom_summary_text) { "This is a custom summary for the book" }

          before do
            product.save_custom_summary(custom_summary_text)
            product.update!(description: "This is the regular description")
          end

          it "uses custom_summary for description" do
            data = product.structured_data

            expect(data["description"]).to eq(custom_summary_text)
          end
        end

        context "when custom_summary is not present" do
          before do
            product.update!(description: "This is the regular description")
          end

          it "uses sanitized html_safe_description" do
            data = product.structured_data

            expect(data["description"]).to eq("This is the regular description")
          end
        end

        context "when description is blank" do
          before do
            product.update!(description: "")
          end

          it "returns nil for description" do
            data = product.structured_data

            expect(data["description"]).to be_nil
          end
        end

        context "when description exceeds 160 characters" do
          let(:long_description) { "a" * 200 }

          before do
            product.update!(description: long_description)
          end

          it "truncates description to 160 characters" do
            data = product.structured_data

            expect(data["description"].length).to be <= 160
            expect(data["description"]).to end_with("...")
          end
        end

        context "when a multi-word description exceeds 160 characters" do
          let(:long_description) { (1..40).map { |i| "word#{i}" }.join(" ") }

          before do
            product.update!(description: long_description)
          end

          it "truncates on a word boundary" do
            description = product.structured_data["description"]
            prefix = description.delete_suffix("...")

            expect(description.length).to be <= 160
            expect(long_description).to start_with(prefix)
            expect(long_description[prefix.length]).to eq(" ")
          end
        end

        context "when the cut lands on sentence punctuation" do
          # 153 characters, then a period and a space: the word-boundary cut stops right after
          # the period, so the JSON-LD snippet used to read "…day to day....".
          let(:long_description) { ("a" * 153) + ". And then a lot more words to push past the cap." }

          before do
            product.update!(description: long_description)
          end

          it "replaces the punctuation with the omission instead of doubling it" do
            expect(product.structured_data["description"]).to eq(("a" * 153) + "...")
          end
        end

        context "when words in a long description are separated by newlines" do
          let(:long_description) { (1..40).map { |i| "word#{i}" }.join("\n") }

          before do
            product.update!(description: long_description)
          end

          it "truncates on a word boundary" do
            description = product.structured_data["description"]
            prefix = description.delete_suffix("...")

            expect(description.length).to be <= 160
            expect(long_description.squish).to start_with(prefix)
            expect(long_description.squish[prefix.length]).to eq(" ")
          end
        end

        context "when description contains HTML tags" do
          before do
            product.update!(description: "<p>This is <strong>bold</strong> text</p>")
          end

          it "strips HTML tags from description" do
            data = product.structured_data

            expect(data["description"]).to eq("This is bold text")
          end
        end
      end

      context "with reviews enabled and reviews present" do
        before do
          product.display_product_reviews = true
          product.save!
          create(:product_review_stat, link: product, reviews_count: 8, average_rating: 4.3,
                                       ratings_of_five_count: 5, ratings_of_four_count: 3)
        end

        it "includes aggregateRating in the Book schema" do
          rating = product.structured_data["aggregateRating"]

          expect(rating["@type"]).to eq("AggregateRating")
          expect(rating["ratingValue"]).to eq(4.3)
          expect(rating["reviewCount"]).to eq(8)
        end

        it "keeps the Book type" do
          expect(product.structured_data["@type"]).to eq("Book")
        end
      end

      context "with reviews disabled" do
        before do
          product.display_product_reviews = false
          product.save!
          create(:product_review_stat, link: product, reviews_count: 8, average_rating: 4.3,
                                       ratings_of_five_count: 5, ratings_of_four_count: 3)
        end

        it "does not include aggregateRating" do
          expect(product.structured_data).not_to have_key("aggregateRating")
        end
      end

      context "with product files" do
        context "when there are no product files" do
          it "does not include workExample" do
            data = product.structured_data

            expect(data).not_to have_key("workExample")
          end
        end

        context "when there are product files that support ISBN" do
          context "with PDF file" do
            let!(:pdf_file) do
              create(:readable_document, link: product, filetype: "pdf")
            end

            it "includes workExample for the PDF" do
              data = product.structured_data

              expect(data["workExample"]).to be_an(Array)
              expect(data["workExample"].length).to eq(1)
              expect(data["workExample"].first).to include(
                "@type" => "Book",
                "bookFormat" => "EBook",
                "name" => "My Great Book (PDF)"
              )
            end

            context "when PDF has ISBN" do
              before do
                pdf_file.update!(isbn: "978-3-16-148410-0")
              end

              it "includes the ISBN in workExample" do
                data = product.structured_data

                expect(data["workExample"].first["isbn"]).to eq("978-3-16-148410-0")
              end
            end

            context "when PDF does not have ISBN" do
              before do
                pdf_file.update!(isbn: nil)
              end

              it "does not include ISBN in workExample" do
                data = product.structured_data

                expect(data["workExample"].first).not_to have_key("isbn")
              end
            end
          end

          context "with EPUB file" do
            let!(:epub_file) do
              create(:epub_product_file, link: product)
            end

            it "includes workExample for the EPUB" do
              data = product.structured_data

              expect(data["workExample"]).to be_an(Array)
              expect(data["workExample"].length).to eq(1)
              expect(data["workExample"].first).to include(
                "@type" => "Book",
                "bookFormat" => "EBook",
                "name" => "My Great Book (EPUB)"
              )
            end

            context "when EPUB has ISBN" do
              before do
                epub_file.update!(isbn: "978-0-306-40615-7")
              end

              it "includes the ISBN in workExample" do
                data = product.structured_data

                expect(data["workExample"].first["isbn"]).to eq("978-0-306-40615-7")
              end
            end
          end

          context "with MOBI file" do
            let!(:mobi_file) do
              create(:product_file, link: product, filetype: "mobi", url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/test.mobi")
            end

            it "includes workExample for the MOBI" do
              data = product.structured_data

              expect(data["workExample"]).to be_an(Array)
              expect(data["workExample"].length).to eq(1)
              expect(data["workExample"].first).to include(
                "@type" => "Book",
                "bookFormat" => "EBook",
                "name" => "My Great Book (MOBI)"
              )
            end
          end

          context "with multiple book files" do
            let!(:pdf_file) do
              create(:readable_document, link: product, filetype: "pdf", isbn: "978-3-16-148410-0")
            end
            let!(:epub_file) do
              create(:epub_product_file, link: product, isbn: "978-0-306-40615-7")
            end

            it "includes workExample for all book files" do
              data = product.structured_data

              expect(data["workExample"]).to be_an(Array)
              expect(data["workExample"].length).to eq(2)

              pdf_example = data["workExample"].find { |ex| ex["name"].include?("PDF") }
              epub_example = data["workExample"].find { |ex| ex["name"].include?("EPUB") }

              expect(pdf_example["isbn"]).to eq("978-3-16-148410-0")
              expect(epub_example["isbn"]).to eq("978-0-306-40615-7")
            end
          end
        end

        context "when there are product files that do not support ISBN" do
          let!(:video_file) do
            create(:streamable_video, link: product)
          end

          it "does not include workExample" do
            data = product.structured_data

            expect(data).not_to have_key("workExample")
          end
        end

        context "with mixed file types" do
          let!(:pdf_file) do
            create(:readable_document, link: product, filetype: "pdf", isbn: "978-3-16-148410-0")
          end
          let!(:video_file) do
            create(:streamable_video, link: product)
          end

          it "only includes workExample for files that support ISBN" do
            data = product.structured_data

            expect(data["workExample"]).to be_an(Array)
            expect(data["workExample"].length).to eq(1)
            expect(data["workExample"].first["name"]).to include("PDF")
          end
        end

        context "with deleted product files" do
          let!(:pdf_file) do
            create(:readable_document, link: product, filetype: "pdf", isbn: "978-3-16-148410-0")
          end

          before do
            pdf_file.update!(deleted_at: Time.current)
          end

          it "does not include deleted files in workExample" do
            data = product.structured_data

            expect(data).not_to have_key("workExample")
          end
        end
      end
    end
  end
end
