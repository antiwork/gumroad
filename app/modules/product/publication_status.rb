# frozen_string_literal: true

# The one "what does this listing read as" answer, shared by the dashboard row and the
# mobile list so the two surfaces cannot drift apart.
module Product::PublicationStatus
  def publication_status
    if draft? || purchase_disabled_at?
      "unpublished"
    elsif is_in_preorder_state?
      "preorder"
    else
      "published"
    end
  end
end
