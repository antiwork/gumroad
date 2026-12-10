# frozen_string_literal: true

namespace :relaunch do
  desc "Print the Relaunch v1 intent-to-treat read-out (30/90/180-day net GMV per assigned " \
       "seller). RELAUNCH_LIVE_FROM=2026-12-09T21:47:59Z adds the pre-launch exposure line."
  task itt_readout: :environment do
    live_from = ENV["RELAUNCH_LIVE_FROM"].presence&.then { Time.zone.parse(_1) }
    puts RelaunchIttReadoutService.new(treatment_live_from: live_from).to_text
  end
end
