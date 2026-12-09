# frozen_string_literal: true

# The video player is the browser's own <video>. The browser draws its controls out of Capybara's
# reach, so specs drive the element and read its state instead. Starting it muted needs no gesture,
# so the browser's autoplay policy cannot hold it back.
module VideoPlayerHelpers
  def start_video
    video_element.execute_script("this.muted = true; this.play().catch(() => {});")
  end

  def pause_video
    video_element.execute_script("this.pause();")
  end

  # Plays the current item from just before its end, so that the player moves on to the next one.
  # The check and the seek run in one script: a seek before the item's metadata loads is lost, and
  # the previous item stays ended until the player swaps in the next source.
  def finish_video
    page.document.synchronize do
      seeked = video_element.evaluate_script(<<~JS)
        (() => {
          if (this.ended || this.readyState < 1 || !(this.duration > 0)) return false;
          this.muted = true;
          this.play().catch(() => {});
          this.currentTime = this.duration - 0.2;
          return true;
        })()
      JS
      raise Capybara::ElementNotFound, "The video has not loaded its metadata, or has already ended" unless seeked
    end
  end

  def wait_for_video(condition)
    page.document.synchronize do
      raise Capybara::ElementNotFound, "Expected the video to match: #{condition}" unless video_property("!!(#{condition})")
    end
  end

  def video_property(expression)
    video_element.evaluate_script("(video => #{expression})(this)")
  end

  private
    def video_element
      find(".video-player video")
    end
end
