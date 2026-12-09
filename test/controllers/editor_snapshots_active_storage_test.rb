require "test_helper"

module MaglevSnapshots
  # The Snapshots screens with the snapshots kept in Active Storage (config.store)
  class EditorSnapshotsActiveStorageTest < ActionDispatch::IntegrationTest
    keep_snapshots_in_active_storage

    setup do
      @content = create_maglev_site
      @context = { locale: "en", page_id: @content[:home].id }
      @snapshot = MaglevSnapshots.export
    end

    test "saves and lists snapshots" do
      post maglev.editor_maglev_snapshots_snapshots_path(**@context)
      file = SnapshotFile.all.sole

      get maglev.editor_maglev_snapshots_snapshots_path(**@context)
      assert_select "[data-maglev-snapshots-list] a[href=?]", maglev.restore_editor_maglev_snapshots_snapshot_path(file, **@context)
      assert_empty @snapshots_dir.children
    end

    test "downloads a snapshot, streamed from storage" do
      create_asset("red.png")
      file = SnapshotFile.save(MaglevSnapshots.export(images: true), "maglev")

      get maglev.download_editor_maglev_snapshots_snapshot_path(file, **@context)
      assert_response :success
      assert_equal "application/gzip", response.media_type
      assert_match "attachment", response.headers["Content-Disposition"]
      assert_match %(filename="#{file.name}"), response.headers["Content-Disposition"]
      assert_equal file.local_path.binread, response.body.b
    end

    test "uploads, restores (keeping a backup there) and deletes" do
      Maglev::Site.first.update!(name: "Changed")
      post maglev.upload_editor_maglev_snapshots_snapshots_path(**@context),
           params: { file: Rack::Test::UploadedFile.new(StringIO.new(JSON.generate(@snapshot.as_json)), "application/json",
                                                        original_filename: "prod.json") }
      upload = SnapshotFile.all.sole
      assert_redirected_to maglev.restore_editor_maglev_snapshots_snapshot_path(upload, **@context)

      post maglev.restore_editor_maglev_snapshots_snapshot_path(upload, **@context), params: { confirm: "1" }
      assert_response :see_other
      assert_equal "Default", Maglev::Site.first.name
      backup = SnapshotFile.all.find { |file| file.kind == :backup }
      assert_equal "Changed", backup.snapshot.rows(:maglev, "maglev_sites").first["name"]
      follow_redirect!
      assert_match "The previous content is in #{backup.name}", response.body

      delete maglev.editor_maglev_snapshots_snapshot_path(upload, **@context)
      assert_equal [ backup.name ], SnapshotFile.all.map(&:name)
    end

    test "a missing snapshot is not found" do
      get maglev.download_editor_maglev_snapshots_snapshot_path("missing.json", **@context)
      assert_response :not_found
    end
  end
end
