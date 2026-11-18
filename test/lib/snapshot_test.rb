require "test_helper"

class SnapshotTest < ActiveSupport::TestCase
  test "writes and reads a snapshot, gzipped when the file ends in .gz" do
    create_maglev_site
    snapshot = MaglevSnapshots.export

    %w[site.json site.json.gz].each do |name|
      path = snapshot.write(@snapshots_dir.join(name))
      read = MaglevSnapshots::Snapshot.read(path)

      assert_equal snapshot.as_json, read.as_json
    end
    assert_equal "\x1F\x8B".b, @snapshots_dir.join("site.json.gz").binread(2)
    assert_nothing_raised { JSON.parse(@snapshots_dir.join("site.json").read) }
  end

  test "describes the export in the manifest" do
    create_maglev_site
    manifest = MaglevSnapshots.export.manifest

    assert_equal "maglev-snapshot", manifest["format"]
    assert_equal 1, manifest["format_version"]
    assert_equal Maglev::VERSION, manifest["maglev_version"]
    assert_equal "theme", manifest["theme_id"]
    assert_equal [ "en" ], manifest["locales"]
    assert_equal "sqlite3", manifest["database_adapter"]
  end

  test "counts rows and lists the section types in use" do
    create_maglev_site
    snapshot = MaglevSnapshots.export

    assert_equal({ "maglev_sites" => 1, "maglev_pages" => 2, "maglev_page_paths" => 2, "maglev_sections_content_stores" => 3 },
                 snapshot.counts["maglev"])
    assert_equal %w[footer hero], snapshot.section_types
  end

  test "keeps JSON columns as JSON and times to the microsecond" do
    content = create_maglev_site
    row = MaglevSnapshots.export.rows(:maglev, "maglev_pages").find { |page| page["id"] == content[:home].id }

    assert_equal({ "en" => "Home page" }, row["title_translations"])
    assert_equal "Welcome (draft)", row.dig("sections_translations", "en", 0, "settings", 0, "value")
    assert_equal content[:home].updated_at.usec, Time.iso8601(row["updated_at"]).usec
  end

  test "rejects files that aren't snapshots" do
    { "not json" => /invalid JSON/, "[]" => /Not a Maglev snapshot/, '{"manifest":{"format":"other"}}' => /Not a Maglev snapshot/,
      '{"manifest":{"format":"maglev-snapshot","format_version":99}}' => /version 99 is not supported/,
      '{"manifest":{"format":"maglev-snapshot","format_version":1},"components":{"maglev":[]}}' => /malformed/ }.each do |json, message|
      error = assert_raises(MaglevSnapshots::InvalidSnapshot) { MaglevSnapshots::Snapshot.parse(json) }
      assert_match message, error.message
    end
  end
end
