# frozen_string_literal: true

require "spec_helper"

describe SendsTempfile do
  controller(ApplicationController) do
    include SendsTempfile

    def index
      tempfile = Tempfile.new(["report", ".csv"])
      tempfile.write("a,b,c")
      send_tempfile tempfile, filename: "report.csv", type: "text/csv"
    end
  end

  before { routes.draw { get "index" => "anonymous#index" } }

  it "sends the whole file when Ruby frees memory before the body is read" do
    get :index
    GC.start

    expect(response.body).to eq("a,b,c")
    expect(response.headers["Content-Disposition"]).to include("report.csv")
    expect(response.headers["Content-Type"]).to include("text/csv")
  end

  it "deletes the file once the response is sent" do
    path = nil
    app = Rack::TempfileReaper.new(lambda do |env|
      request.env[Rack::RACK_TEMPFILES] = env[Rack::RACK_TEMPFILES]
      get :index
      path = env[Rack::RACK_TEMPFILES].sole.path
      [200, {}, [response.body]]
    end)

    _, _, body = app.call({})
    expect(File.exist?(path)).to be(true)

    body.close
    expect(File.exist?(path)).to be(false)
  end
end
