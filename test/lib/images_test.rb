require "test_helper"

# Snapshots with images: the image library's rows and files, as a .tar.gz archive
class ImagesTest < ActiveSupport::TestCase
  setup do
    create_maglev_site
    @red = create_asset("red.png", filename: "Hero Image.png")
    @blue = create_asset("blue.png")
  end

  test "snapshots leave images out unless asked" do
    snapshot = MaglevSnapshots.export

    assert_not snapshot.files?
    assert_not snapshot.components.key?("images")
    assert_equal 1, snapshot.manifest["format_version"]
  end

  test "a snapshot with images is an archive: snapshot.json first, then the files" do
    snapshot = MaglevSnapshots.export(images: true)
    assert_equal 2, snapshot.manifest["format_version"]
    assert_equal 2, snapshot.counts.dig("images", "maglev_assets")
    red = snapshot.files.find { |file| file["record_id"] == @red.id }
    assert_equal({ "path" => "files/asset-#{@red.id}-hero-image.png", "record_type" => "Maglev::Asset",
                   "name" => "file", "filename" => "Hero Image.png", "content_type" => "image/png",
                   "byte_size" => file_fixture("red.png").size, "checksum" => @red.file.blob.checksum },
                 red.except("record_id", "metadata"))

    assert_raises(MaglevSnapshots::Error, match: /\.tar\.gz/) { snapshot.write(@snapshots_dir.join("site.json")) }
    path = snapshot.write(@snapshots_dir.join("site.tar.gz"))

    names = archive_entries(path).keys
    assert_equal [ "snapshot.json", *snapshot.files.map { |file| file["path"] } ], names
    assert_equal file_fixture("red.png").binread, archive_entries(path)[red["path"]]
  end

  test "reads an archive, and streams its files" do
    path = MaglevSnapshots.export(images: true).write(@snapshots_dir.join("site.tar.gz"))
    snapshot = MaglevSnapshots::Snapshot.read(path)

    assert MaglevSnapshots::Snapshot.archive?(path)
    assert_equal 2, snapshot.files.size
    contents = snapshot.each_file.to_h { |file, io| [ file["record_id"], io.read ] }
    assert_equal file_fixture("blue.png").binread, contents[@blue.id]
  end

  test "restores the image library on another site: same ids, same files, URLs that work" do
    use_asset_in_home_page(@red)
    path = MaglevSnapshots.export(images: true).write(@snapshots_dir.join("site.tar.gz"))
    red_id, blue_id = @red.id, @blue.id

    # the other site: no such images, and an asset of its own
    Maglev::Asset.find_each(&:destroy!)
    other = create_asset("blue.png", filename: "other.png")
    other_blob_id = other.file.blob.id

    MaglevSnapshots.import(MaglevSnapshots::Snapshot.read(path), backup: false)

    assert_equal [ red_id, blue_id ].sort, Maglev::Asset.pluck(:id).sort
    assert_equal file_fixture("red.png").binread, Maglev::Asset.find(red_id).file.download
    assert_equal "Hero Image.png", Maglev::Asset.find(red_id).file.filename.to_s
    assert_equal file_fixture("blue.png").binread, Maglev::Asset.find(blue_id).file.download
    assert_equal({ "width" => 4, "height" => 3 }, Maglev::Asset.find(red_id).file.metadata.slice("width", "height"))
    assert_not Maglev::Asset.exists?(other.id)
    assert ActiveStorage::Blob.exists?(other_blob_id), "files are never deleted"
  end

  test "reuses files the site already has" do
    path = MaglevSnapshots.export(images: true).write(@snapshots_dir.join("site.tar.gz"))

    assert_no_difference -> { ActiveStorage::Blob.count } do
      MaglevSnapshots.import(MaglevSnapshots::Snapshot.read(path), backup: false)
    end
    assert_equal file_fixture("red.png").binread, @red.reload.file.download
  end

  test "a damaged or incomplete archive stops the import before anything changes" do
    path = MaglevSnapshots.export(images: true).write(@snapshots_dir.join("site.tar.gz"))
    red_path = MaglevSnapshots::Snapshot.read(path).files.find { |file| file["record_id"] == @red.id }["path"]
    Maglev::Asset.find_each(&:destroy!)
    ActiveStorage::Blob.find_each(&:purge) # so the import has to upload the archive's files
    Maglev::Site.first.update!(name: "Untouched")

    damaged = rewrite_archive(path, @snapshots_dir.join("damaged.tar.gz")) { |name, data| name == red_path ? data.reverse : data }
    error = assert_raises(MaglevSnapshots::InvalidSnapshot) { MaglevSnapshots.import(MaglevSnapshots::Snapshot.read(damaged), backup: false) }
    assert_match "is damaged", error.message

    incomplete = rewrite_archive(path, @snapshots_dir.join("incomplete.tar.gz")) { |name, data| data unless name == red_path }
    error = assert_raises(MaglevSnapshots::InvalidSnapshot) { MaglevSnapshots.import(MaglevSnapshots::Snapshot.read(incomplete), backup: false) }
    assert_match "missing 1 of its files", error.message

    assert_equal "Untouched", Maglev::Site.first.name
    assert_equal 0, Maglev::Asset.count
  end

  test "a snapshot without images leaves the image library alone" do
    snapshot = MaglevSnapshots.export
    importer = MaglevSnapshots::Importer.new(snapshot, backup: false)

    assert_includes importer.warnings, "The snapshot was saved without images, so this app's are left as is"
    importer.call
    assert_equal [ @red.id, @blue.id ].sort, Maglev::Asset.pluck(:id).sort
    assert @red.reload.file.attached?
  end

  test "restoring images backs up the current images too" do
    snapshot = MaglevSnapshots::Snapshot.read(MaglevSnapshots.export(images: true).write(@snapshots_dir.join("site.tar.gz")))

    result = MaglevSnapshots.import(snapshot)
    assert_match(/\Apre-import-.*\.tar\.gz\z/, result.backup_path.basename.to_s)
    assert_equal 2, MaglevSnapshots::Snapshot.read(result.backup_path).files.size
  end

  test "images need Maglev's Active Storage uploader" do
    path = MaglevSnapshots.export(images: true).write(@snapshots_dir.join("site.tar.gz"))
    uploader = Maglev.config.uploader
    Maglev.config.uploader = :file

    assert_raises(MaglevSnapshots::Error, match: /Active Storage uploader/) { MaglevSnapshots.export(images: true) }
    importer = MaglevSnapshots::Importer.new(MaglevSnapshots::Snapshot.read(path))
    assert_includes importer.problems, "The snapshot has images, but this app doesn't use Maglev's Active Storage uploader"
  ensure
    Maglev.config.uploader = uploader
  end

  test "uploads of archives are read through: all files there, not too big" do
    path = MaglevSnapshots.export(images: true).write(@snapshots_dir.join("source.tar.gz"))
    file = MaglevSnapshots::SnapshotFile.store_upload(upload(path.binread, "prod.tar.gz"))
    assert_match(/\Auploaded-.*-prod\.tar\.gz\z/, file.name)
    assert file.images?

    incomplete = rewrite_archive(path, @snapshots_dir.join("x.tar")) { |name, data| data unless name.start_with?("files/") }
    assert_raises(MaglevSnapshots::InvalidSnapshot, match: /missing 2 of its files/) do
      MaglevSnapshots::SnapshotFile.store_upload(upload(incomplete.binread, "x.tar.gz"))
    end
    with_config(max_upload_size: 100) do
      assert_raises(MaglevSnapshots::InvalidSnapshot, match: /too big/) do
        # a small file, as far as its size goes, that unzips past 10 times the limit
        MaglevSnapshots::SnapshotFile.store_upload(upload(path.binread, "x.tar.gz").tap { |io| def io.size = 50 })
      end
    end
    assert_equal [ "source.tar.gz", file.name ].sort, MaglevSnapshots::SnapshotFile.all.map(&:name).sort
    assert_empty @snapshots_dir.children.select { |path| path.basename.to_s.start_with?(".") }, "no leftovers"
  end

  test "the export task saves images when asked" do
    io = StringIO.new
    file = MaglevSnapshots::Tasks.export(images: true, io:)

    assert_match(/\Amaglev-\d{8}-\d{6}\.tar\.gz\z/, file.name)
    assert_match "images: 2 maglev_assets", io.string
    assert_match(/files: 2 \(\d+ Bytes\)/, io.string)
  end

  private

  # { entry name => bytes } of a .tar.gz
  def archive_entries(path)
    entries = {}
    Zlib::GzipReader.open(path) do |gzip|
      Gem::Package::TarReader.new(gzip).each { |entry| entries[entry.full_name] = entry.read.to_s.b }
    end
    entries
  end

  # A copy of an archive, each entry's bytes changed by the block (nil leaves it out)
  def rewrite_archive(source, target)
    entries = archive_entries(source)
    File.open(target, "wb") do |file|
      Zlib::GzipWriter.wrap(file) do |gzip|
        Gem::Package::TarWriter.new(gzip) do |tar|
          entries.each do |name, data|
            data = yield(name, data)
            tar.add_file_simple(name, 0o644, data.bytesize) { |io| io.write(data) } if data
          end
        end
      end
    end
    target
  end

  def upload(content, filename)
    Rack::Test::UploadedFile.new(StringIO.new(content), "application/gzip", original_filename: filename)
  end
end
