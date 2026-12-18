# frozen_string_literal: true

class TagsController < ApplicationController
  def index
    text = params[:text]
    render json: text.is_a?(String) ? Tag.by_text(text:) : { success: false }
  end
end
