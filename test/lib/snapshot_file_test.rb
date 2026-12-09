require "test_helper"

class SnapshotFileTest < ActiveSupport::TestCase
  SnapshotFile = MaglevSnapshots::SnapshotFile

  setup do
    create_maglev_site
    @snapshot = MaglevSnapshots.export
  end

  test "lists the directory's snapshots, newest first, with their kind" do
    old = @snapshot.write(@snapshots_dir.join("maglev-20260101-000000.json"))
    File.utime(1.day.ago.to_time, 1.day.ago.to_time, old)
    @snapshot.write(@snapshots_dir.join("pre-import-20260102-000000.json"))
    @snapshot.write(@snapshots_dir.join("uploaded-20260103-000000-prod.json.gz"))
    @snapshots_dir.join("notes.txt").write("not a snapshot")
    @snapshots_dir.join(".hidden.json").write("{}")

    files = SnapshotFile.all
    assert_equal "maglev-20260101-000000.json", files.last.name
    assert_equal [ :backup, :upload, :snapshot ].sort, files.map(&:kind).sort
    assert_equal 3, files.size
  end

  test "lists nothing before the directory exists" do
    MaglevSnapshots.config.directory = @snapshots_dir.join("not-yet")
    assert_equal [], SnapshotFile.all
  end

  test "finds a snapshot by its name only" do
    @snapshot.write(@snapshots_dir.join("site.json"))
    assert_equal "site.json", SnapshotFile.find("site.json").name

    [ "../site.json", "/etc/passwd", "sub/site.json", ".site.json", "site.txt", "missing.json", "", nil ].each do |name|
      assert_raises(ActiveRecord::RecordNotFound, name.inspect) { SnapshotFile.find(name) }
    end
  end

  test "reads its snapshot, or says why it can't" do
    @snapshot.write(@snapshots_dir.join("good.json"))
    @snapshots_dir.join("bad.json").write("nope")

    assert SnapshotFile.find("good.json").readable?
    assert_equal @snapshot.counts, SnapshotFile.find("good.json").snapshot.counts
    bad = SnapshotFile.find("bad.json")
    assert_not bad.readable?
    assert_match "invalid JSON", bad.error
  end

  test "new names don't overwrite existing snapshots" do
    travel_to Time.utc(2026, 11, 17, 12, 0, 0) do
      first = SnapshotFile.save(@snapshot, "maglev")
      second = SnapshotFile.save(@snapshot, "maglev")

      assert_equal "maglev-20261117-120000.json", first.name
      assert_equal "maglev-20261117-120000-2.json", second.name
      assert_equal [ first.name, second.name ].sort, @snapshots_dir.children.map { |path| path.basename.to_s }.sort
    end
  end

  test "prunes the oldest automatic backups, and nothing else" do
    backups = (1..4).map do |day|
      @snapshot.write(@snapshots_dir.join("pre-import-2026110#{day}-000000.json")).tap do |path|
        File.utime(Time.utc(2026, 11, day), Time.utc(2026, 11, day), path)
      end
    end
    old_snapshot = @snapshot.write(@snapshots_dir.join("maglev-20260101-000000.json"))
    old_upload = @snapshot.write(@snapshots_dir.join("uploaded-20260101-000000.json"))
    [ old_snapshot, old_upload ].each { |path| File.utime(Time.utc(2026, 1, 1), Time.utc(2026, 1, 1), path) }

    deleted = SnapshotFile.prune_backups(keep: 2)
    assert_equal backups.first(2).map { |path| path.basename.to_s }.sort, deleted.map(&:name).sort
    assert (backups.last(2) + [ old_snapshot, old_upload ]).all?(&:exist?), "the newest backups and other snapshots stay"
    assert_not backups.first(2).any?(&:exist?)

    assert_equal [], SnapshotFile.prune_backups(keep: nil)
    assert_equal 2, SnapshotFile.prune_backups(keep: 0).size
  end

  test "stores an upload once it's checked, named after the uploaded file" do
    file = SnapshotFile.store_upload(upload(Zlib.gzip(JSON.generate(@snapshot.as_json)), "Prod site (copy).json.gz"))

    assert_match(/\Auploaded-\d{8}-\d{6}-Prod-site-copy\.json\.gz\z/, file.name)
    assert_equal :upload, file.kind
    assert_equal @snapshot.counts, file.snapshot.counts
  end

  test "refuses uploads that aren't snapshots, or are too big" do
    assert_raises(MaglevSnapshots::InvalidSnapshot, match: /Choose/) { SnapshotFile.store_upload(nil) }
    assert_raises(MaglevSnapshots::InvalidSnapshot, match: /invalid JSON/) { SnapshotFile.store_upload(upload("nope", "x.json")) }

    with_config(max_upload_size: 100) do
      assert_raises(MaglevSnapshots::InvalidSnapshot, match: /too big \(/) { SnapshotFile.store_upload(upload("x" * 101, "x.json")) }
      # 100 bytes of gzip unzipping past 10 times the limit
      bomb = Zlib.gzip(" " * 5_000)
      assert_operator bomb.bytesize, :<=, 100
      assert_raises(MaglevSnapshots::InvalidSnapshot, match: /too big to be a snapshot/) { SnapshotFile.store_upload(upload(bomb, "x.json.gz")) }
    end
    assert_equal [], SnapshotFile.all
  end

  private

  def upload(content, filename)
    Rack::Test::UploadedFile.new(StringIO.new(content), "application/octet-stream", original_filename: filename)
  end
end
