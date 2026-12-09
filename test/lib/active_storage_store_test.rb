require "test_helper"

# Snapshots kept in Active Storage (config.store = :active_storage), for hosts like Heroku
class ActiveStorageStoreTest < ActiveSupport::TestCase
  SnapshotFile = MaglevSnapshots::SnapshotFile
  StoredSnapshot = MaglevSnapshots::StoredSnapshot

  keep_snapshots_in_active_storage

  setup do
    create_maglev_site
    @snapshot = MaglevSnapshots.export
  end

  test "saves a snapshot as a row with its file attached, nothing on disk" do
    file = SnapshotFile.save(@snapshot, "maglev")

    assert_match(/\Amaglev-\d{8}-\d{6}\.json\z/, file.name)
    record = StoredSnapshot.find_by!(name: file.name)
    assert record.file.attached?
    assert_equal "application/json", record.file.content_type
    assert_equal file.name, record.file.filename.to_s
    assert_equal @snapshot.counts, file.snapshot.counts
    assert_nil file.path
    assert_empty @snapshots_dir.children
    assert_equal "Active Storage (test)", SnapshotFile.location
  end

  test "lists the kept snapshots, newest first, with their size and kind" do
    old = travel_to(1.day.ago) { SnapshotFile.save(@snapshot, "maglev") }
    backup = SnapshotFile.save(@snapshot, "pre-import")

    files = SnapshotFile.all
    assert_equal [ backup.name, old.name ], files.map(&:name)
    assert_equal [ :backup, :snapshot ], files.map(&:kind)
    assert_equal old.local_path.size, files.last.size
  end

  test "finds a snapshot by its name only" do
    file = SnapshotFile.save(@snapshot, "maglev")
    assert_equal file, SnapshotFile.find(file.name)

    [ "../#{file.name}", "missing.json", "", nil ].each do |name|
      assert_raises(ActiveRecord::RecordNotFound, name.inspect) { SnapshotFile.find(name) }
    end
  end

  test "new names don't take an existing snapshot's" do
    travel_to Time.utc(2026, 12, 9, 12, 0, 0) do
      assert_equal "maglev-20261209-120000.json", SnapshotFile.save(@snapshot, "maglev").name
      assert_equal "maglev-20261209-120000-2.json", SnapshotFile.save(@snapshot, "maglev").name
    end
  end

  test "keeps snapshots with images as archives, readable through a local copy" do
    create_asset("red.png")
    file = SnapshotFile.save(MaglevSnapshots.export(images: true), "maglev")

    assert file.images?
    assert_equal "application/gzip", StoredSnapshot.find_by!(name: file.name).file.content_type
    assert_equal 1, file.snapshot.files.size
    assert_equal [ file_fixture("red.png").binread ], file.snapshot.each_file.map { |_entry, io| io.read.b }

    copy = file.local_path
    file.close
    assert_not copy.exist?, "the local copy is deleted"
  end

  test "deleting a snapshot purges its file" do
    file = SnapshotFile.save(@snapshot, "maglev")
    blob = StoredSnapshot.find_by!(name: file.name).file.blob

    file.destroy
    assert_empty SnapshotFile.all
    assert_not ActiveStorage::Blob.exists?(blob.id)
    assert_not blob.service.exist?(blob.key)
  end

  test "an import's backup is kept there too, and old backups are pruned with their files" do
    with_config(keep_backups: 1) do
      first = MaglevSnapshots.import(@snapshot).backup
      blob = StoredSnapshot.find_by!(name: first.name).file.blob
      second = travel(1.second) { MaglevSnapshots.import(@snapshot).backup }

      assert_equal [ second.name ], SnapshotFile.all.map(&:name)
      assert_equal :backup, second.kind
      assert_nil MaglevSnapshots.import(@snapshot).backup_path, "no path: it isn't on disk"
      assert_not blob.service.exist?(blob.key)
    end
  end

  test "stores an upload once it's checked" do
    upload = Rack::Test::UploadedFile.new(StringIO.new(Zlib.gzip(JSON.generate(@snapshot.as_json))), "application/gzip",
                                          original_filename: "prod.json.gz")
    file = SnapshotFile.store_upload(upload)

    assert_match(/\Auploaded-\d{8}-\d{6}-prod\.json\.gz\z/, file.name)
    assert_equal @snapshot.counts, SnapshotFile.find(file.name).snapshot.counts

    bad = Rack::Test::UploadedFile.new(StringIO.new("nope"), "application/json", original_filename: "x.json")
    assert_raises(MaglevSnapshots::InvalidSnapshot) { SnapshotFile.store_upload(bad) }
    assert_equal [ file.name ], SnapshotFile.all.map(&:name)
  end

  test "uses config.service when given" do
    with_config(service: :test_snapshots) do
      file = SnapshotFile.save(@snapshot, "maglev")

      assert_equal "test_snapshots", StoredSnapshot.find_by!(name: file.name).file.blob.service_name
      assert_equal "Active Storage (test_snapshots)", SnapshotFile.location
      assert_equal @snapshot.counts, SnapshotFile.find(file.name).snapshot.counts
      file.destroy
    end
  end

  test "the rake tasks export to, list and import from the store" do
    io = StringIO.new
    file = MaglevSnapshots::Tasks.export(io:)
    assert_match "Saved #{file.name} to Active Storage (test)", io.string

    assert_equal [ file.name ], MaglevSnapshots::Tasks.list(io:).map(&:name)
    Maglev::Site.first.update!(name: "Changed")
    result = MaglevSnapshots::Tasks.import(name: file.name, io:)
    assert_equal "Default", Maglev::Site.first.name
    assert_match "Saved the previous content as #{result.backup.name} (Active Storage (test))", io.string

    path = MaglevSnapshots::Tasks.export(file: @snapshots_dir.join("local.json").to_s, io:)
    assert path.exist?, "FILE= still writes a local file"
    assert_equal 2, StoredSnapshot.count, "...and doesn't keep it in the store"
  end
end
