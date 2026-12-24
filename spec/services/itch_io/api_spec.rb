# frozen_string_literal: true

require "spec_helper"

describe ItchIo::Api do
  subject(:api) { described_class.new(" itch-key ") }

  it "reads the profile, the projects and the files of a project" do
    stub_itch_io_account(games: [itch_io_game(1)])
    stub_itch_io("/games/1/uploads", { uploads: [{ id: 9 }] })

    expect(api.profile["id"]).to eq(55)
    expect(api.games.sole["title"]).to eq("Project 1")
    expect(api.uploads(1)).to eq([{ "id" => 9 }])
  end

  it "takes an empty object as an empty list" do
    stub_itch_io("/profile/games", { games: {} })

    expect(api.games).to eq([])
  end

  it "returns the link that a download redirects to, without following it" do
    stub_itch_io_download(9, "https://storage.example.com/signed")

    expect(api.download_url(described_class.file_url(9))).to eq("https://storage.example.com/signed")
    expect(a_request(:get, "https://storage.example.com/signed")).not_to have_been_made
  end

  it "does not read a file that comes back in place of a link" do
    stub_itch_io("/uploads/9/download", "bytes")

    expect { api.download_url(described_class.file_url(9)) }.to raise_error(described_class::Error, /no download link/)
  end

  it "sends the key to no other address" do
    ["https://example.com/uploads/9/download", "#{described_class::BASE_URL}/uploads/9/download?x=1", "#{described_class::BASE_URL}/profile"].each do |url|
      expect { api.download_url(url) }.to raise_error(described_class::Error, "Not an itch.io file.")
    end
  end

  it "rejects a key with a line break without a request" do
    expect { described_class.new("qa\r\nX-QA: 1").profile }.to raise_error(described_class::InvalidKey, described_class::INVALID_KEY_MESSAGE)
    expect { described_class.new("qa\nAccept: text/html").profile }.to raise_error(described_class::InvalidKey, described_class::INVALID_KEY_MESSAGE)
  end

  it "tells a rejected key from an item that the key cannot open" do
    stub_itch_io("/profile", { errors: ["invalid key"] }, status: 403)
    stub_itch_io("/games/1/uploads", { errors: ["invalid game"] }, status: 403)

    expect { api.profile }.to raise_error(described_class::InvalidKey)
    expect { api.uploads(1) }.to raise_error(an_instance_of(described_class::Error))
    expect { described_class.new("").profile }.to raise_error(described_class::InvalidKey)
  end

  it "raises an error that a retry can fix for a server error, a rate limit and a blocked connection" do
    [[503, ""], [429, { errors: ["slow down"] }], [403, "<html>Just a moment</html>"]].each do |status, body|
      stub_itch_io("/profile", body, status:)
      expect { api.profile }.to raise_error(described_class::TemporaryError)
    end
  end

  it "waits for a rate limit only in the background" do
    patient = described_class.new("itch-key", patient: true)
    allow(patient).to receive(:sleep)
    stub_itch_io("/profile", "", status: 429, headers: { "Retry-After" => "5" }).then.to_return(body: { user: { id: 55 } }.to_json)

    expect(patient.profile).to eq("id" => 55)
    expect(patient).to have_received(:sleep).with(5)
  end

  it "stops after a few rate limits" do
    patient = described_class.new("itch-key", patient: true)
    allow(patient).to receive(:sleep)
    stub_itch_io("/profile", "", status: 429)

    expect { patient.profile }.to raise_error(described_class::TemporaryError)
    expect(a_request(:get, "#{described_class::BASE_URL}/profile")).to have_been_made.times(described_class::MAX_RATE_LIMIT_WAITS + 1)
  end

  it "rejects a response that is not the expected JSON" do
    ["<html>", [1].to_json, { user: "x" }.to_json].each do |body|
      stub_itch_io("/profile", body)
      expect { api.profile }.to raise_error(described_class::Error, described_class::UNREADABLE_MESSAGE)
    end
  end
end
