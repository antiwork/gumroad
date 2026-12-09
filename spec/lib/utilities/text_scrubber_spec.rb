# frozen_string_literal: true

require "spec_helper"

describe TextScrubber do
  describe "#format" do
    it "strips HTML tags and retain the spaces between paragraphs." do
      text = "  <h1>Hello world!</h1><p>I'm a \n\n text.<br>More text!</p>  "
      expect(TextScrubber.format(text)).to eq "Hello world!\n\nI'm a \n\n text.\nMore text!"
      expect(TextScrubber.format(text).squish).to eq "Hello world! I'm a text. More text!"
    end
  end

  describe ".plain_text" do
    # strip_tags has always encoded &, < and >. What 8.1.4.1 added is " and ', which an AI prompt
    # or a search query shows literally, so those two are what this undoes.
    it "undoes only the two references Rails 8.1.4.1 started encoding" do
      expect(TextScrubber.plain_text(%(<p>Their -> they're "quoted"</p>)))
        .to eq(%(Their -&gt; they're "quoted"))
    end

    it "drops the tags a seller typed into a plain text field" do
      expect(TextScrubber.plain_text("All sales final<br>no refunds")).to eq "All sales finalno refunds"
    end

    it "leaves the markup-significant references encoded so a caller can still interpolate it into HTML" do
      expect(TextScrubber.plain_text("&lt;script&gt;alert(1)&lt;/script&gt;"))
        .to eq "&lt;script&gt;alert(1)&lt;/script&gt;"
    end

    it "returns an empty string for nil" do
      expect(TextScrubber.plain_text(nil)).to eq ""
    end

    # strip_tags returned an html_safe buffer before 8.1.4.1 as well, so a caller that escapes the
    # result again (the blog noscript fallback escapes it before simple_format) must see no change.
    it "stays html_safe, so escaping it again does not turn an ampersand into &amp;amp;" do
      expect(TextScrubber.plain_text("Tom & Jerry")).to be_html_safe
      expect(ERB::Util.html_escape(TextScrubber.plain_text("Tom & Jerry"))).to eq "Tom &amp; Jerry"
    end
  end
end
