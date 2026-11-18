require "test_helper"

class ImporterTest < ActiveSupport::TestCase
  test "restores the content exactly: ids, drafts, published sections, paths and timestamps" do
    create_maglev_site
    original = maglev_content
    snapshot = MaglevSnapshots::Snapshot.read(MaglevSnapshots.export.write(@snapshots_dir.join("site.json")))

    mess_up_the_site
    assert_not_equal original, maglev_content

    MaglevSnapshots.import(snapshot, backup: false)
    assert_equal original, maglev_content
  end

  test "the restored site keeps working: links, publishing state, rendering" do
    content = create_maglev_site
    snapshot = MaglevSnapshots.export
    mess_up_the_site

    MaglevSnapshots.import(snapshot, backup: false)
    home = Maglev::Page.home.first
    about = Maglev::Page.by_path("about").first

    assert_equal content[:home].id, home.id
    assert_equal about.id, home.sections.first["settings"].find { |setting| setting["id"] == "cta" }.dig("value", "link_id")
    assert home.need_to_be_published?, "the draft change survives"
    published = home.sections_content_stores.published.first.sections_translations
    assert_equal "Welcome", published.dig("en", 0, "settings", 0, "value")
  end

  test "new rows get fresh ids after a restore" do
    create_maglev_site
    snapshot = MaglevSnapshots.export
    Maglev::Page.create!(title: "Gone soon", path: "gone-soon")
    MaglevSnapshots.import(snapshot, backup: false)

    page = Maglev::Page.create!(title: "Contact", path: "contact")
    assert_operator page.id, :>, snapshot.rows(:maglev, "maglev_pages").pluck("id").max
  end

  test "imports into an empty app" do
    create_maglev_site
    original = maglev_content
    snapshot = MaglevSnapshots.export
    [ Maglev::SectionsContentStore, Maglev::PagePath, Maglev::Page, Maglev::Site ].each(&:delete_all)

    MaglevSnapshots.import(snapshot, backup: false)
    assert_equal original, maglev_content
  end

  test "saves the current content before replacing it" do
    create_maglev_site
    snapshot = MaglevSnapshots.export
    Maglev::Site.first.update!(name: "Before the import")

    result = MaglevSnapshots.import(snapshot)
    assert result.backup_path.exist?
    assert_equal @snapshots_dir, result.backup_path.dirname
    backup = MaglevSnapshots::Snapshot.read(result.backup_path)
    assert_equal "Before the import", backup.rows(:maglev, "maglev_sites").first["name"]
  end

  test "keeps only config.keep_backups automatic backups" do
    create_maglev_site
    snapshot = MaglevSnapshots.export

    with_config(keep_backups: 2) do
      3.times { MaglevSnapshots.import(snapshot) }
    end
    assert_equal 2, MaglevSnapshots::SnapshotFile.all.count { |file| file.kind == :backup }
  end

  test "rewrites text in the content, e.g. the production host in image URLs" do
    create_maglev_site
    snapshot = MaglevSnapshots.export

    MaglevSnapshots.import(snapshot, backup: false, rewrite: { "https://www.example.com" => "https://staging.example.com" })
    image = Maglev::Page.home.first.sections.first["settings"].find { |setting| setting["id"] == "image" }["value"]
    assert_equal "https://staging.example.com/rails/active_storage/blobs/hero.jpg", image["url"]
  end

  test "refuses a snapshot using sections the theme doesn't have, unless forced" do
    create_maglev_site
    snapshot = MaglevSnapshots.export
    snapshot.rows(:maglev, "maglev_pages").first["sections_translations"] = { "en" => [ section("gallery", "s-gallery") ] }
    Maglev::Site.first.update!(name: "Untouched")

    error = assert_raises(MaglevSnapshots::IncompatibleSnapshot) { MaglevSnapshots.import(snapshot) }
    assert_match "has no gallery section", error.message
    assert_equal "Untouched", Maglev::Site.first.name
    assert_empty @snapshots_dir.children, "no backup for an import that didn't happen"

    MaglevSnapshots.import(snapshot, force: true, backup: false)
    assert_equal "Default", Maglev::Site.first.name
  end

  test "rolls everything back when an insert fails" do
    create_maglev_site
    original = maglev_content
    snapshot = MaglevSnapshots.export
    paths = snapshot.rows(:maglev, "maglev_page_paths")
    paths << paths.first.dup # same id twice

    assert_raises(ActiveRecord::RecordNotUnique) { MaglevSnapshots.import(snapshot, backup: false) }
    assert_equal original, maglev_content
  end

  test "warns about other themes, Maglev versions and columns this app doesn't have" do
    create_maglev_site
    snapshot = MaglevSnapshots.export
    snapshot.manifest.merge!("theme_id" => "fancy", "maglev_version" => "2.9.0")
    snapshot.rows(:maglev, "maglev_sites").first["color"] = "blue"

    warnings = MaglevSnapshots::Importer.new(snapshot).warnings
    assert_includes warnings, "The snapshot was made with the fancy theme, this app has theme"
    assert_includes warnings, "The snapshot was made with Maglev 2.9.0, this app has #{Maglev::VERSION}"
    assert_includes warnings, "Dropping maglev_sites columns this app doesn't have: color"
    assert_nothing_raised { MaglevSnapshots.import(snapshot, backup: false) }
  end

  test "imports the tables plugins register, and leaves the ones a snapshot lacks alone" do
    create_maglev_site
    # Just the row, no file: Maglev's ActiveStorage callbacks would want one
    Maglev::Asset.insert!({ filename: "logo.png", content_type: "image/png", byte_size: 10 })
    asset = Maglev::Asset.last
    plugin = MaglevSnapshots::Component.new(:assets_plugin, models: %w[Maglev::Asset])
    components = MaglevSnapshots.components + [ plugin ]
    snapshot = MaglevSnapshots.export(components:)
    assert_equal 1, snapshot.counts["assets_plugin"]["maglev_assets"]

    asset.update_columns(filename: "changed.png")
    MaglevSnapshots.import(snapshot, components:, backup: false)
    assert_equal "logo.png", asset.reload.filename

    core_only = MaglevSnapshots.export
    asset.update_columns(filename: "kept.png")
    importer = MaglevSnapshots::Importer.new(core_only, components:, backup: false)
    assert_includes importer.warnings, "The snapshot has no assets_plugin content, so this app's is left as is"
    importer.call
    assert_equal "kept.png", asset.reload.filename

    assert_includes MaglevSnapshots::Importer.new(snapshot).warnings,
                    "Skipping the snapshot's assets_plugin content: nothing in this app registers it"
  end

  test "calls the components' after_import once the import is committed, for the ones imported" do
    create_maglev_site
    calls = []
    imported = MaglevSnapshots::Component.new(:imported, models: [], after_import: -> { calls << [ :imported, Maglev::Site.first.name ] })
    absent = MaglevSnapshots::Component.new(:absent, models: [], after_import: -> { calls << :absent })
    snapshot = MaglevSnapshots.export(components: MaglevSnapshots.components + [ imported ])
    Maglev::Site.first.update!(name: "Changed")

    MaglevSnapshots.import(snapshot, components: MaglevSnapshots.components + [ imported, absent ], backup: false)
    assert_equal [ [ :imported, "Default" ] ], calls
  end

  private

  def mess_up_the_site
    Maglev::Site.first.update!(name: "Messed up", sections_translations: {})
    Maglev::Page.by_path("about").first.destroy!
    Maglev::Page.create!(title: "Extra", path: "extra")
    Maglev::Page.home.first.update!(title: "New home")
  end
end
