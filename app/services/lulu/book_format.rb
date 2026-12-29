# frozen_string_literal: true

# What a seller can choose for a printed book. Lulu names each combination with a pod_package_id.
Lulu::BookFormat = Data.define(:size, :ink, :binding) do
  def self.parse(pod_package_id)
    size, ink, _quality, binding = pod_package_id.split(".")
    new(size:, ink:, binding:)
  end

  def valid? = self.class::SIZES.key?(size) && self.class::INKS.key?(ink) && self.class::BINDINGS.key?(binding)

  # Standard quality, 60 lb white paper and a matte cover, which Lulu offers for every size, ink and binding here.
  def pod_package_id = "#{size}.#{ink}.STD.#{binding}.060UW444.MXX"
end

class Lulu::BookFormat
  SIZES = {
    "0500X0800" => "5 x 8 in",
    "0550X0850" => "5.5 x 8.5 in",
    "0583X0827" => "A5 (5.83 x 8.27 in)",
    "0600X0900" => "6 x 9 in",
    "0850X0850" => "8.5 x 8.5 in",
    "0850X1100" => "8.5 x 11 in",
  }.freeze
  INKS = { "BW" => "Black and white", "FC" => "Color" }.freeze
  BINDINGS = { "PB" => "Paperback", "CW" => "Hardcover" }.freeze
  DEFAULT = new(size: "0600X0900", ink: "BW", binding: "PB")
end
