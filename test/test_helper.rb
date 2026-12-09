# Configure Rails Environment
ENV["RAILS_ENV"] = "test"

require_relative "../test/dummy/config/environment"
ActiveRecord::Migrator.migrations_paths = [ File.expand_path("../test/dummy/db/migrate", __dir__) ]
require "rails/test_help"
require "maglev_snapshots/tasks"

class ActiveSupport::TestCase
  self.file_fixture_path = File.expand_path("fixtures/files", __dir__)

  # Snapshots (the pre-import backups included) go to a fresh directory for each test
  setup do
    @snapshots_dir = Pathname(Dir.mktmpdir("maglev_snapshots"))
    @previous_snapshots_dir = MaglevSnapshots.config.instance_variable_get(:@directory)
    @previous_store = MaglevSnapshots.config.store
    @previous_service = MaglevSnapshots.config.service
    MaglevSnapshots.config.directory = @snapshots_dir
  end

  teardown do
    MaglevSnapshots.config.directory = @previous_snapshots_dir
    MaglevSnapshots.config.store = @previous_store
    MaglevSnapshots.config.service = @previous_service
    FileUtils.rm_rf(@snapshots_dir)
  end

  # For a test class whose snapshots are kept in Active Storage (config.store)
  def self.keep_snapshots_in_active_storage
    setup { MaglevSnapshots.config.store = :active_storage }
  end

  private

  # Changes MaglevSnapshots.config settings for the block
  def with_config(**settings)
    config = MaglevSnapshots.config
    previous = settings.keys.index_with { |name| config.public_send(name) }
    settings.each { |name, value| config.public_send("#{name}=", value) }
    yield
  ensure
    previous&.each { |name, value| config.public_send("#{name}=", value) }
  end

  # The site and its home page, as `bin/rails maglev:create_site` makes them, plus an About page.
  # The home page has a hero linking to About, the site a footer; both are published, then the
  # home page gets an unpublished draft change.
  def create_maglev_site
    site = Maglev::GenerateSite.call(theme: Maglev.local_themes.first)
    home = Maglev::Page.home.first
    about = Maglev::Page.create!(title: "About", path: "about")

    site.update!(sections_translations: { "en" => [ section("footer", "s-footer", copyright: "(c) Prod") ] })
    home.update!(sections_translations: { "en" => [ hero("s-hero", "Welcome", link_to: about) ] })
    publish(site, home)
    publish(site, about)

    # Maglev dates a publication 0.2s ahead, so a draft edit must come later than that
    # (travel drops the microseconds, so 1 second ahead isn't always enough)
    travel 2.seconds
    home.reload.update!(sections_translations: { "en" => [ hero("s-hero", "Welcome (draft)", link_to: about) ] })
    { site: site.reload, home: home.reload, about: about.reload }
  end

  def publish(site, page)
    Maglev.services(context: nil).publish.call(site:, page:)
  end

  def section(type, id, **settings)
    {
      "id" => id, "type" => type, "blocks" => [],
      "settings" => settings.map { |setting_id, value| { "id" => setting_id.to_s, "value" => value } }
    }
  end

  def hero(id, title, link_to:)
    section("hero", id,
            title: title,
            image: { "url" => "https://www.example.com/rails/active_storage/blobs/hero.jpg" },
            cta: { "link_type" => "page", "link_id" => link_to.id, "text" => "About us" })
      .merge("blocks" => [ { "id" => "b-1", "type" => "item", "settings" => [ { "id" => "text", "value" => "One" } ] } ])
  end

  # An image in Maglev's library, with its file (red.png or blue.png from test/fixtures/files).
  # The file is uploaded first: in a test's transaction, Maglev's after_commit (which reads the
  # file's metadata) would run before Active Storage uploads an attached IO.
  def create_asset(fixture, filename: fixture)
    blob = ActiveStorage::Blob.create_and_upload!(io: file_fixture(fixture).open, filename:, content_type: "image/png")
    Maglev::Asset.create!(file: blob).reload
  end

  # The site's home page uses the asset in its hero, by its URL (as the image picker saves it)
  def use_asset_in_home_page(asset)
    page = Maglev::Page.home.first
    sections = page.sections_translations.deep_dup
    image = sections["en"][0]["settings"].find { |setting| setting["id"] == "image" }
    image["value"] = { "id" => asset.id, "url" => "/maglev/assets/#{asset.to_param}", "filename" => asset.filename }
    page.update!(sections_translations: sections)
  end

  # Every row of Maglev's content tables, as stored
  def maglev_content
    MaglevSnapshots::Configuration::CORE_MODELS.map(&:constantize).to_h do |model|
      [ model.table_name, model.unscoped.order(:id).map(&:attributes_before_type_cast) ]
    end
  end
end
