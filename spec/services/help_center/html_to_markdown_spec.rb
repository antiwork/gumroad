# frozen_string_literal: true

require "spec_helper"

describe HelpCenter::HtmlToMarkdown do
  def markdown(html)
    described_class.call(html, base_url: "https://gumroad.com/help/article/66-gumroads-fees")
  end

  it "keeps headings and paragraphs as separate blocks" do
    expect(markdown("<div><h3 id='fees'><span>Our</span> fees </h3>\n  <p>We charge\n  10%.</p><p>No monthly fee.</p></div>"))
      .to eq("### Our fees\n\nWe charge 10%.\n\nNo monthly fee.")
  end

  it "makes links absolute and keeps only the text of a link inside the page" do
    expect(markdown(<<~HTML)).to eq("[Payouts](https://gumroad.com/help/article/13-getting-paid#daily), [Settings](https://gumroad.com/settings) and Refunds")
      <p><a href="13-getting-paid#daily">Payouts</a>, <a href="/settings">Settings</a> and <a href="#refunds">Refunds</a></p>
    HTML
  end

  it "encodes parentheses in an address, because one would end the link" do
    expect(markdown("<p><a href='https://example.com/tax-(gst)'>GST</a></p>")).to eq("[GST](https://example.com/tax-%28gst%29)")
  end

  it "moves spaces outside the marks" do
    expect(markdown("<p>See<a href='/pricing'> pricing</a> <strong>Note: </strong>it is <em>fixed</em><b> </b></p>"))
      .to eq("See [pricing](https://gumroad.com/pricing) **Note:** it is *fixed*")
  end

  it "nests lists under the item they belong to" do
    expect(markdown("<ol><li>Open <b>Payouts</b><ul><li>Bank</li><li>PayPal</li></ul></li><li><p>Save</p><p>Done</p></li></ol>"))
      .to eq("1. Open **Payouts**\n   - Bank\n   - PayPal\n\n2. Save\n\n   Done")
    expect(markdown("<ul><li>Schedule</li><ul><li>Daily</li></ul><li>Limits</li></ul>")).to eq("- Schedule\n  - Daily\n- Limits")
  end

  it "escapes a placeholder that looks like a tag, except in code" do
    expect(markdown("<p>Add &lt;id&gt; if 1 < 2, or <code>&lt;head&gt;</code></p>")).to eq("Add \\<id> if 1 < 2, or `<head>`")
  end

  it "turns a table into rows, with the first row as the header" do
    expect(markdown(<<~HTML)).to eq("| Rate | Use |\n| --- | --- |\n| 10% | a \\| b |")
      <table><tbody>
        <tr><td><p>Rate</p></td><td><p>Use</p></td></tr>
        <tr><td>10%</td><td>a | b</td></tr>
      </tbody></table>
    HTML
  end

  it "keeps the lines of a code block" do
    expect(markdown("<p>Run <code>curl</code>:</p><pre><p>curl \\</p><p>  -d a=1</p></pre>")).to eq("Run `curl`:\n\n```\ncurl \\\n  -d a=1\n```")
  end

  it "drops images and embedded players" do
    expect(markdown("<p>Before</p><figure><img src='a.png'><figcaption>A</figcaption></figure><div><iframe src='b'></iframe></div><p>After</p>"))
      .to eq("Before\n\nAfter")
  end
end
