# frozen_string_literal: true

require "test_helper"

class MediaEmbeds::ProvidersTest < ActiveSupport::TestCase
  PLAYERS = {
    "https://www.youtube.com/watch?v=Qku-fDzi3Os&t=1m30s" => ["YouTube", "https://www.youtube-nocookie.com/embed/Qku-fDzi3Os?start=90"],
    "https://youtu.be/Qku-fDzi3Os?list=PLx0sYbCqOb8" => ["YouTube", "https://www.youtube-nocookie.com/embed/Qku-fDzi3Os?list=PLx0sYbCqOb8"],
    "https://www.youtube.com/playlist?list=PLx0sYbCqOb8" => ["YouTube", "https://www.youtube-nocookie.com/embed/videoseries?list=PLx0sYbCqOb8"],
    "https://www.youtube.com/shorts/Qku-fDzi3Os" => ["YouTube", "https://www.youtube-nocookie.com/embed/Qku-fDzi3Os"],
    "https://youtu.be/Qku-fDzi3Os." => ["YouTube", "https://www.youtube-nocookie.com/embed/Qku-fDzi3Os"],
    "https://youtu.be/Qku-fDzi3Os%E2%80%94launch" => ["YouTube", "https://www.youtube-nocookie.com/embed/Qku-fDzi3Os"],
    "https://www.youtube.com/watch?v=Qku-fDzi3Os%20How%20we%20launched" => ["YouTube", "https://www.youtube-nocookie.com/embed/Qku-fDzi3Os"],
    "https://vimeo.com/76979871" => ["Vimeo", "https://player.vimeo.com/video/76979871"],
    "https://vimeo.com/76979871/abc123" => ["Vimeo", "https://player.vimeo.com/video/76979871?h=abc123"],
    "https://vimeo.com/showcase/123" => ["Vimeo", "https://vimeo.com/showcase/123/embed"],
    "https://www.loom.com/share/my-video-0123456789abcdef0123456789abcdef" => ["Loom", "https://www.loom.com/embed/0123456789abcdef0123456789abcdef"],
    "https://gumroad.wistia.com/medias/abc123xyz" => ["Wistia, Inc.", "https://fast.wistia.net/embed/iframe/abc123xyz"],
    "https://customer-f33zs165nr7gyfy4.cloudflarestream.com/6b9e68b07dfee8cc2d116e4c51d6a957/watch" => ["Cloudflare Stream", "https://customer-f33zs165nr7gyfy4.cloudflarestream.com/6b9e68b07dfee8cc2d116e4c51d6a957/iframe"],
    "https://customer-f33zs165nr7gyfy4.cloudflarestream.com/6b9e68b07dfee8cc2d116e4c51d6a957/iframe?loop=true&autoplay=true&muted=true&controls=false&ref=feed" => ["Cloudflare Stream", "https://customer-f33zs165nr7gyfy4.cloudflarestream.com/6b9e68b07dfee8cc2d116e4c51d6a957/iframe?autoplay=true&controls=false&loop=true&muted=true"],
    "https://customer-f33zs165nr7gyfy4.cloudflarestream.com/6b9e68b07dfee8cc2d116e4c51d6a957" => ["Cloudflare Stream", "https://customer-f33zs165nr7gyfy4.cloudflarestream.com/6b9e68b07dfee8cc2d116e4c51d6a957/iframe"],
    "https://dai.ly/x8abc12" => ["Dailymotion", "https://geo.dailymotion.com/player.html?video=x8abc12"],
    "https://open.spotify.com/intl-de/album/4uLU6hMCjMI75M1A2tKUQC" => ["Spotify", "https://open.spotify.com/embed/album/4uLU6hMCjMI75M1A2tKUQC"],
    "https://soundcloud.com/forss/flickermood" => ["SoundCloud", "https://w.soundcloud.com/player/?show_artwork=true&url=https%3A%2F%2Fsoundcloud.com%2Fforss%2Fflickermood&visual=true"],
    "https://twitter.com/i/web/status/1380521414818557955" => ["X", "https://platform.twitter.com/embed/Tweet.html?dnt=true&id=1380521414818557955"],
    "https://www.instagram.com/reels/C1abcDEF/" => ["Instagram", "https://www.instagram.com/reel/C1abcDEF/embed/captioned/"],
    "https://www.tiktok.com/@scout2015/video/6718335390845095173" => ["TikTok", "https://www.tiktok.com/player/v1/6718335390845095173"],
    "https://tally.so/r/w4Qxyz" => ["Tally Forms", "https://tally.so/embed/w4Qxyz"],
    "https://heyzine.com/flip-book/abc123.html" => ["Heyzine", "https://heyzine.com/flip-book/abc123.html"],
    "https://heyzine.com/shelf/abc" => ["Heyzine", "https://heyzine.com/shelf/abc"],
    "https://acme.typeform.com/to/abcDEF" => ["Typeform", "https://form.typeform.com/to/abcDEF"],
    "https://docs.google.com/document/d/1AbC_dEf/edit" => ["Google Docs", "https://docs.google.com/document/d/1AbC_dEf/preview"],
    "https://docs.google.com/presentation/d/e/2PACX-1v/pub" => ["Google Slides", "https://docs.google.com/presentation/d/e/2PACX-1v/embed"],
    "https://docs.google.com/spreadsheets/d/1AbC/edit#gid=0" => ["Google Sheets", "https://docs.google.com/spreadsheets/d/1AbC/preview"],
    "https://docs.google.com/forms/d/e/1FAIpQL/viewform" => ["Google Forms", "https://docs.google.com/forms/d/e/1FAIpQL/viewform?embedded=true"],
    "https://drive.google.com/file/d/1AbC/view?usp=sharing" => ["Google Drive", "https://drive.google.com/file/d/1AbC/preview"],
    "https://www.canva.com/design/DAF123/abcKEY/view" => ["Canva", "https://www.canva.com/design/DAF123/abcKEY/view?embed"],
    "https://www.figma.com/design/abcKEY/My-File?node-id=1-2" => ["Figma", "https://www.figma.com/embed?embed_host=gumroad&url=https%3A%2F%2Fwww.figma.com%2Fdesign%2FabcKEY%2FMy-File%3Fnode-id%3D1-2"],
    "https://calendly.com/example/30min" => ["Calendly", "https://calendly.com/example/30min?embed_domain=gumroad.com&embed_type=Inline"],
    "https://codepen.io/example/pen/gfdDu" => ["CodePen", "https://codepen.io/example/embed/gfdDu?default-tab=result"],
    "https://music.apple.com/us/album/1989/1440935467?i=1440935808" => ["Apple Music", "https://embed.music.apple.com/us/album/1989/1440935467?i=1440935808"],
    "https://podcasts.apple.com/us/podcast/the-daily/id1200361736" => ["Apple Podcasts", "https://embed.podcasts.apple.com/us/podcast/the-daily/id1200361736"],
  }.freeze

  test "maps a link to a provider's page to the player it serves" do
    PLAYERS.each do |url, (name, src)|
      embed = MediaEmbeds::Providers.for_page(URI.parse(url))

      assert_equal [name, src], [embed&.provider&.name, embed&.src], url
    end
  end

  test "lets through every player it maps to and reads each back as the same embed" do
    PLAYERS.each_value do |name, src|
      assert MediaEmbeds::Providers.frame?(src), src
      assert_equal [name, src], [MediaEmbeds::Providers.for_frame(src).provider.name, MediaEmbeds::Providers.for_frame(src).src], src
    end
  end

  test "sizes a player by what the link points at" do
    sizes = %w[
      https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC
      https://open.spotify.com/album/4uLU6hMCjMI75M1A2tKUQC
      https://soundcloud.com/forss/sets/soulhack
      https://music.apple.com/us/album/1989/1440935467?i=1440935808
      https://vimeo.com/76979871
    ].map { |url| MediaEmbeds::Providers.for_page(URI.parse(url)).size }

    assert_equal [{ height: 152 }, { height: 352 }, { height: 450 }, { height: 175, max_width: "660px" }, { ratio: 56.25 }], sizes
  end

  test "maps no player for a page a provider cannot embed or a host it does not serve" do
    %w[
      https://www.youtube.com/@gumroad
      https://www.youtube.com/watch?v=Qku-fDzi3Osx
      https://docs.google.com/forms/d/1FAIpQL/edit
      https://calendly.com/app/login
      https://customer-f33zs165nr7gyfy4.cloudflarestream.com/6b9e68b07dfee8cc2d116e4c51d6a957/manifest/video.m3u8
      https://customer-f33zs165nr7gyfy4.cloudflarestream.com/not-a-video/watch
      https://dash.cloudflarestream.com/6b9e68b07dfee8cc2d116e4c51d6a957/watch
      https://customer-f33zs165nr7gyfy4.cloudflarestream.com.example.com/6b9e68b07dfee8cc2d116e4c51d6a957/watch
      https://youtube.com.example.com/watch?v=Qku-fDzi3Os
      https://notyoutube.com/watch?v=Qku-fDzi3Os
      https://example.com/video
    ].each { |url| assert_nil MediaEmbeds::Providers.for_page(URI.parse(url)), url }
  end

  test "lets through no frame outside the players it maps to" do
    unknown = [
      "https://www.youtube-nocookie.com.example.com/embed/Qku-fDzi3Os",
      %(https://www.youtube-nocookie.com/embed/Qku-fDzi3Os" onload="alert(1)),
      "//www.youtube-nocookie.com/embed/Qku-fDzi3Os",
      "https://customer-f33zs165nr7gyfy4.cloudflarestream.com.example.com/6b9e68b07dfee8cc2d116e4c51d6a957/iframe",
      %(https://customer-f33zs165nr7gyfy4.cloudflarestream.com/6b9e68b07dfee8cc2d116e4c51d6a957/iframe" onload="alert(1)),
      "javascript:alert(1)",
      "https://example.com/embed/Qku-fDzi3Os",
      nil,
    ]
    unknown.each { |src| assert_nil MediaEmbeds::Providers.for_frame(src), src.inspect }

    [*unknown, "http://www.youtube-nocookie.com/embed/Qku-fDzi3Os"].each do |src|
      assert_not MediaEmbeds::Providers.frame?(src), src.inspect
    end
  end

  test "reads a player served over http as its https player" do
    assert_equal "https://www.youtube-nocookie.com/embed/Qku-fDzi3Os", MediaEmbeds::Providers.for_frame("http://www.youtube-nocookie.com/embed/Qku-fDzi3Os").src
  end
end
