# frozen_string_literal: true

# A seller's own look for the checkout page, in place of the store theme. Stored as a hash in the
# seller's json_data. Every value ends up in a stylesheet, so each one must be on a list or be a hex
# color; there is no raw CSS. A font, color or corner style of nil follows the store theme.
class CheckoutDesign
  include ActiveModel::Model
  include ActiveModel::Attributes

  FEATURE = :checkout_design
  # Tailwind's --spacing, which every gap on the checkout page is a multiple of. Literal lengths,
  # because Stripe's Appearance API cannot read CSS variables.
  SPACING_CHOICES = { "compact" => "0.22rem", "standard" => "0.25rem", "spacious" => "0.28rem" }.freeze
  THEME_ATTRIBUTES = %w[font background_color highlight_color border_radius].freeze

  attribute :enabled, :boolean, default: false
  attribute :font, :string
  attribute :background_color, :string
  attribute :highlight_color, :string
  attribute :border_radius, :string
  attribute :spacing, :string, default: "standard"

  validates :font, inclusion: { in: SellerProfile::FONT_CHOICES, message: "Choose another font for your checkout design." }, allow_nil: true
  validates :background_color, hex_color: { message: "Choose another background color for your checkout design." }, allow_nil: true
  validates :highlight_color, hex_color: { message: "Choose another highlight color for your checkout design." }, allow_nil: true
  validates :border_radius, inclusion: { in: SellerProfile::BORDER_RADIUS_CHOICES.keys, message: "Choose another corner style for your checkout design." }, allow_nil: true
  validates :spacing, inclusion: { in: SPACING_CHOICES.keys, message: "Choose another spacing for your checkout design." }

  def self.released_to?(seller)
    Feature.active?(FEATURE, seller)
  end

  def self.for_editing(seller)
    new(stored(seller))
  end

  # The design that applies at checkout, or nil when checkout follows the store theme.
  def self.applied_to(seller)
    return unless released_to?(seller)

    design = for_editing(seller)
    design if design.enabled && design.valid?
  end

  def self.stored(seller)
    (seller.checkout_design || {}).slice(*attribute_names)
  end
  private_class_method :stored

  def background_color=(value)
    super(HexColorValidator.normalize(value))
  end

  def highlight_color=(value)
    super(HexColorValidator.normalize(value))
  end

  # Only what differs from the store theme.
  def theme_attributes
    attributes.slice(*THEME_ATTRIBUTES).compact
  end

  def spacing_css
    SPACING_CHOICES.fetch(spacing)
  end
end
