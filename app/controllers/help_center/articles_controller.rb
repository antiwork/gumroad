# frozen_string_literal: true

class HelpCenter::ArticlesController < HelpCenter::BaseController
  include MarkdownTwin

  before_action :redirect_legacy_articles, only: :show
  before_action :prefer_markdown, only: [:index, :show]

  def index
    title = "Gumroad Help Center"
    description = "Common questions and support documentation"
    canonical_url = help_center_root_url
    return render_markdown(index_markdown(title), canonical_url:) if request.format.md?

    set_meta_tag(title:)
    set_meta_tag(tag_name: "link", rel: "canonical", href: canonical_url, head_key: "canonical")
    set_meta_tag(name: "description", content: description)

    set_meta_tag(property: "og:title", content: title)
    set_meta_tag(property: "og:description", content: description)
    set_meta_tag(property: "og:url", content: canonical_url)

    set_meta_tag(name: "twitter:title", content: title)
    set_meta_tag(name: "twitter:description", content: description)
    link_markdown_twin(help_center_markdown_url)

    props = help_center_presenter.index_props
    @seo_links_fallback = {
      heading: title,
      description:,
      sections: props[:categories].map do |category|
        {
          heading: category[:title],
          href: category[:url],
          links: category[:articles].map { |article| { label: article[:title], href: article[:url] } },
        }
      end,
    }

    render inertia: "HelpCenter/Articles/Index", props:
  end

  def show
    article = HelpCenter::Article.find_by!(slug: params[:slug])

    title = "#{article.title} - Gumroad Help Center"
    description = article.description
    canonical_url = help_center_article_url(article)
    return render_markdown(HelpCenter::ArticleText.markdown(article, seller: current_seller), canonical_url:) if request.format.md?

    set_meta_tag(title:)
    set_meta_tag(tag_name: "link", rel: "canonical", href: canonical_url, head_key: "canonical")
    set_meta_tag(name: "description", content: description)

    set_meta_tag(property: "og:title", content: title)
    set_meta_tag(property: "og:description", content: description)
    set_meta_tag(property: "og:url", content: canonical_url)

    set_meta_tag(name: "twitter:title", content: title)
    set_meta_tag(name: "twitter:description", content: description)
    link_markdown_twin(help_center_article_url(article, format: :md))

    props = help_center_presenter.article_props(article, seller: current_seller)
    @seo_article_fallback = { title: article.title, html: props[:article][:content] }

    render inertia: "HelpCenter/Articles/Show", props:
  end

  private
    LEGACY_ARTICLE_REDIRECTS = {
      "284-jobs-at-gumroad" => "/about#jobs"
    }

    def redirect_legacy_articles
      return unless LEGACY_ARTICLE_REDIRECTS.key?(params[:slug])

      redirect_to LEGACY_ARTICLE_REDIRECTS[params[:slug]], status: :moved_permanently
    end

    def index_markdown(title)
      sections = HelpCenter::Category.all.map do |category|
        links = category.articles.map { |article| "- [#{article.title}](#{help_center_article_url(article, format: :md)}): #{article.description}" }
        "## #{category.title}\n\n#{links.join("\n")}\n"
      end
      ["# #{title}\n", *sections].join("\n")
    end
end
