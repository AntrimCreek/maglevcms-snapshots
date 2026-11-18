require "test_helper"

module MaglevSnapshots
  class EditorSnapshotsControllerTest < ActionDispatch::IntegrationTest
    setup do
      @content = create_maglev_site
      @context = { locale: "en", page_id: @content[:home].id }
      @snapshot = MaglevSnapshots.export
    end

    def save(name, snapshot = @snapshot) = snapshot.write(@snapshots_dir.join(name))

    test "lists the snapshots, with the Snapshots link added to Maglev's sidebar" do
      save("maglev-20261101-000000.json")
      save("pre-import-20261102-000000.json")
      save("uploaded-20261103-000000-prod.json.gz")

      get maglev.editor_maglev_snapshots_snapshots_path(**@context)
      assert_response :success
      assert_select "#app-layout-sidebar a[href=?][aria-current=page]", maglev.editor_maglev_snapshots_snapshots_path(**@context)
      assert_select "#app-layout-sidebar a[href=?]", maglev.editor_pages_path(**@context)
      %w[maglev-20261101-000000.json pre-import-20261102-000000.json uploaded-20261103-000000-prod.json.gz].each do |name|
        assert_select "[data-maglev-snapshots-list] a[href=?]", maglev.restore_editor_maglev_snapshots_snapshot_path(name, **@context)
      end
      assert_select "[data-maglev-snapshots-list]", text: /Automatic backup before a restore/
      assert_select "[data-maglev-snapshots-list]", text: /Uploaded/
    end

    test "Maglev's own editor screens get the Snapshots link too, not active" do
      get maglev.editor_pages_path(**@context)
      assert_select "#app-layout-sidebar a[href=?]:not([aria-current])", maglev.editor_maglev_snapshots_snapshots_path(**@context)
    end

    test "says when there are no snapshots" do
      get maglev.editor_maglev_snapshots_snapshots_path(**@context)
      assert_select "[data-maglev-snapshots-list]", text: /No snapshots yet/
    end

    test "saves a snapshot of the content as it is now" do
      post maglev.editor_maglev_snapshots_snapshots_path(**@context)

      assert_redirected_to maglev.editor_maglev_snapshots_snapshots_path(**@context)
      file = SnapshotFile.all.sole
      assert_match(/\Amaglev-\d{8}-\d{6}\.json\z/, file.name)
      assert_equal @snapshot.counts, file.snapshot.counts
      follow_redirect!
      assert_match "Saved the snapshot #{file.name}", response.body
    end

    test "saves a snapshot with images" do
      create_asset("red.png")

      post maglev.editor_maglev_snapshots_snapshots_path(**@context), params: { images: "1" }
      file = SnapshotFile.all.sole
      assert file.images?
      assert_equal 1, file.snapshot.files.size

      get maglev.editor_maglev_snapshots_snapshots_path(**@context)
      assert_select "[data-maglev-snapshots-list]", text: /Snapshot with images/
      get maglev.restore_editor_maglev_snapshots_snapshot_path(file, **@context)
      assert_select "[data-maglev-snapshots-counts] tr", text: /Images\s*1\s*1/
      assert_select "[data-maglev-snapshots-counts] tr", text: /Image files\s*1 \(478 Bytes\)/
    end

    test "restored images are served at the URLs the pages use" do
      red = create_asset("red.png")
      use_asset_in_home_page(red)
      MaglevSnapshots.export(images: true).write(@snapshots_dir.join("site.tar.gz"))
      Maglev::Asset.find_each(&:destroy!)
      ActiveStorage::Blob.find_each(&:purge)
      blue = create_asset("blue.png")
      assert_equal blue.id, red.id + 1

      post maglev.restore_editor_maglev_snapshots_snapshot_path("site.tar.gz", **@context), params: { confirm: "1" }
      assert_response :see_other

      get "/maglev/assets/#{red.to_param}"
      assert_response :success
      assert_equal file_fixture("red.png").binread, response.body.b
      get "/maglev/assets/#{blue.to_param}"
      assert_response :not_found
    end

    test "downloads a snapshot" do
      path = save("site.json.gz")

      get maglev.download_editor_maglev_snapshots_snapshot_path("site.json.gz", **@context)
      assert_response :success
      assert_equal "application/gzip", response.media_type
      assert_match 'filename="site.json.gz"', response.headers["Content-Disposition"]
      assert_equal path.binread, response.body.b
    end

    test "only serves snapshots from the snapshots directory" do
      secret = @snapshots_dir.dirname.join("secret-#{SecureRandom.hex(4)}.json")
      secret.write("{}")

      get "/maglev/editor/en/#{@context[:page_id]}/snapshots/..%2F#{secret.basename}/download"
      assert_response :not_found
      get maglev.download_editor_maglev_snapshots_snapshot_path("missing.json", **@context)
      assert_response :not_found
    ensure
      secret&.delete
    end

    test "uploads a snapshot, then shows what restoring it would do" do
      post maglev.upload_editor_maglev_snapshots_snapshots_path(**@context), params: { file: upload(JSON.generate(@snapshot.as_json), "prod.json") }

      file = SnapshotFile.all.sole
      assert_match(/\Auploaded-.*-prod\.json\z/, file.name)
      assert_redirected_to maglev.restore_editor_maglev_snapshots_snapshot_path(file, **@context)
      assert_equal @content[:site].name, Maglev::Site.first.name, "nothing restored yet"
    end

    test "refuses an upload that isn't a snapshot" do
      get maglev.upload_editor_maglev_snapshots_snapshots_path(**@context)
      assert_response :success

      post maglev.upload_editor_maglev_snapshots_snapshots_path(**@context), params: { file: upload("not json", "notes.json") }
      assert_response :unprocessable_content
      assert_select "[role=alert]", text: /invalid JSON/
      assert_empty SnapshotFile.all
    end

    test "previews a restore: the manifest, counts against the site now, and no problems" do
      save("site.json")
      Maglev::Page.create!(title: "Extra", path: "extra")

      get maglev.restore_editor_maglev_snapshots_snapshot_path("site.json", **@context)
      assert_response :success
      assert_select "[data-maglev-snapshots-manifest]", text: /development|test/
      assert_select "[data-maglev-snapshots-counts] tr", text: /Pages\s*2\s*3/
      assert_select "[data-maglev-snapshots-problems]", count: 0
      assert_select "input[name=force]", count: 0
      assert_select "input[type=checkbox][name=confirm]"
    end

    test "restores only once the editor confirms" do
      save("site.json")
      Maglev::Site.first.update!(name: "Changed")

      post maglev.restore_editor_maglev_snapshots_snapshot_path("site.json", **@context), params: { confirm: "0" }
      assert_response :unprocessable_content
      assert_select "[data-maglev-snapshots-error]", text: /Tick "Replace the site's content"/
      assert_equal "Changed", Maglev::Site.first.name
      assert_equal [ "site.json" ], SnapshotFile.all.map(&:name), "no backup for a restore that didn't happen"
    end

    test "restores a snapshot, saving the current content first, and lands on the restored home page" do
      original = maglev_content
      save("site.json")
      extra = Maglev::Page.create!(title: "Extra", path: "extra")
      Maglev::Site.first.update!(name: "Changed")

      # editing the Extra page, which the snapshot doesn't have
      post maglev.restore_editor_maglev_snapshots_snapshot_path("site.json", locale: "en", page_id: extra.id), params: { confirm: "1" }

      assert_redirected_to maglev.editor_maglev_snapshots_snapshots_path(locale: "en", page_id: @content[:home].id)
      assert_equal original, maglev_content
      backup = SnapshotFile.all.find { |file| file.kind == :backup }
      assert_equal "Changed", backup.snapshot.rows(:maglev, "maglev_sites").first["name"]
      follow_redirect!
      assert_match "Restored site.json. The previous content is in #{backup.name}", response.body
    end

    test "rewrites text while restoring" do
      save("site.json")

      post maglev.restore_editor_maglev_snapshots_snapshot_path("site.json", **@context),
           params: { confirm: "1", rewrite_from: "https://www.example.com", rewrite_to: "https://staging.example.com" }
      image = Maglev::Page.home.first.sections.first["settings"].find { |setting| setting["id"] == "image" }["value"]
      assert_equal "https://staging.example.com/rails/active_storage/blobs/hero.jpg", image["url"]
    end

    test "won't restore a snapshot that doesn't fit the theme unless told to" do
      @snapshot.rows(:maglev, "maglev_pages").first["sections_translations"] = { "en" => [ section("gallery", "s-gallery") ] }
      save("odd.json")
      Maglev::Site.first.update!(name: "Changed")

      get maglev.restore_editor_maglev_snapshots_snapshot_path("odd.json", **@context)
      assert_select "[data-maglev-snapshots-problems]", text: /has no gallery section/
      assert_select "input[type=checkbox][name=force]"

      post maglev.restore_editor_maglev_snapshots_snapshot_path("odd.json", **@context), params: { confirm: "1" }
      assert_response :unprocessable_content
      assert_select "[data-maglev-snapshots-error]", text: /Restore anyway/
      assert_equal "Changed", Maglev::Site.first.name

      post maglev.restore_editor_maglev_snapshots_snapshot_path("odd.json", **@context), params: { confirm: "1", force: "1" }
      assert_response :see_other
      assert_equal "Default", Maglev::Site.first.name
    end

    test "sends unreadable snapshots back to the list" do
      @snapshots_dir.join("broken.json").write("{")

      get maglev.restore_editor_maglev_snapshots_snapshot_path("broken.json", **@context)
      assert_redirected_to maglev.editor_maglev_snapshots_snapshots_path(**@context)
      assert_match "can't be read as a snapshot", flash[:alert]
    end

    test "deletes a snapshot" do
      save("site.json")

      delete maglev.editor_maglev_snapshots_snapshot_path("site.json", **@context)
      assert_redirected_to maglev.editor_maglev_snapshots_snapshots_path(**@context)
      assert_empty SnapshotFile.all
    end

    test "with restore_from_editor off, editors can save, upload and download, but not restore" do
      save("site.json")
      with_config(restore_from_editor: false) do
        get maglev.editor_maglev_snapshots_snapshots_path(**@context)
        assert_select "[data-maglev-snapshots-list] a[href*='/restore']", count: 0
        assert_select ".maglev-snapshots-notice", text: /turned off/

        get maglev.restore_editor_maglev_snapshots_snapshot_path("site.json", **@context)
        assert_response :not_found
        post maglev.restore_editor_maglev_snapshots_snapshot_path("site.json", **@context), params: { confirm: "1" }
        assert_response :not_found

        post maglev.upload_editor_maglev_snapshots_snapshots_path(**@context), params: { file: upload(JSON.generate(@snapshot.as_json), "x.json") }
        assert_redirected_to maglev.editor_maglev_snapshots_snapshots_path(**@context)
      end
    end

    private

    def upload(content, filename)
      Rack::Test::UploadedFile.new(StringIO.new(content), "application/json", original_filename: filename)
    end
  end
end
