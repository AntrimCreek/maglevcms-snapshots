require "test_helper"

class TasksTest < ActiveSupport::TestCase
  setup do
    create_maglev_site
    @io = StringIO.new
  end

  test "export keeps a timestamped snapshot in the snapshots directory" do
    file = MaglevSnapshots::Tasks.export(io: @io)

    assert_equal @snapshots_dir, file.path.dirname
    assert_match(/\Amaglev-\d{8}-\d{6}\.json\z/, file.name)
    assert_match "Saved #{file.name} to #{@snapshots_dir}", @io.string
    assert_match "maglev: 1 maglev_sites, 2 maglev_pages", @io.string
  end

  test "export writes to FILE" do
    path = MaglevSnapshots::Tasks.export(file: @snapshots_dir.join("prod.json.gz").to_s, io: @io)
    assert_equal "prod.json.gz", path.basename.to_s
    assert MaglevSnapshots::Snapshot.read(path)
  end

  test "check describes the snapshot and reports problems" do
    path = MaglevSnapshots::Tasks.export(io: StringIO.new).path
    assert MaglevSnapshots::Tasks.check(file: path.to_s, io: @io)
    assert_match "theme theme", @io.string

    data = JSON.parse(path.read)
    data["components"]["maglev"]["maglev_pages"][0]["sections_translations"] = { "en" => [ { "type" => "gallery" } ] }
    path.write(JSON.generate(data))
    assert_not MaglevSnapshots::Tasks.check(file: path.to_s, io: @io)
    assert_match "Problem: The theme (theme) has no gallery section", @io.string
  end

  test "import replaces the content and reports the backup" do
    original = maglev_content
    path = MaglevSnapshots::Tasks.export(io: StringIO.new).path
    Maglev::Site.first.update!(name: "Changed")

    result = MaglevSnapshots::Tasks.import(file: path.to_s, io: @io)
    assert_equal original, maglev_content
    assert_match "Saved the previous content as #{result.backup.name} (#{@snapshots_dir})", @io.string
    assert_match "Imported:", @io.string
  end

  test "check and import take a kept snapshot by its NAME" do
    file = MaglevSnapshots::Tasks.export(io: StringIO.new)
    Maglev::Site.first.update!(name: "Changed")

    assert MaglevSnapshots::Tasks.check(name: file.name, io: @io)
    MaglevSnapshots::Tasks.import(name: file.name, io: @io)
    assert_equal "Default", Maglev::Site.first.name
  end

  test "import asks for confirmation in production" do
    file = MaglevSnapshots::Tasks.export(io: StringIO.new)
    Maglev::Site.first.update!(name: "Changed")
    production = { name: file.name, require_confirmation: true, io: @io }

    error = assert_raises(MaglevSnapshots::Error) { MaglevSnapshots::Tasks.import(**production) }
    assert_match "CONFIRM=1", error.message
    assert_equal "Changed", Maglev::Site.first.name

    MaglevSnapshots::Tasks.import(**production, confirmed: true)
    assert_equal "Default", Maglev::Site.first.name
  end

  test "complains about a missing NAME or FILE" do
    assert_raises(MaglevSnapshots::Error, match: /NAME=.*FILE=/) { MaglevSnapshots::Tasks.import(file: nil, io: @io) }
    assert_raises(MaglevSnapshots::Error, match: /No such file/) { MaglevSnapshots::Tasks.check(file: "nope.json", io: @io) }
    assert_raises(MaglevSnapshots::Error, match: /No snapshot named "nope.json"/) { MaglevSnapshots::Tasks.check(name: "nope.json", io: @io) }
    assert_raises(MaglevSnapshots::Error, match: /not both/) { MaglevSnapshots::Tasks.check(name: "a.json", file: "a.json", io: @io) }
  end

  test "lists snapshots, newest first" do
    older = MaglevSnapshots::Tasks.export(file: @snapshots_dir.join("a.json").to_s, io: StringIO.new)
    MaglevSnapshots::Tasks.export(file: @snapshots_dir.join("b.json.gz").to_s, io: StringIO.new)
    File.utime(1.hour.ago.to_time, 1.hour.ago.to_time, older)

    assert_equal %w[b.json.gz a.json], MaglevSnapshots::Tasks.list(io: @io).map(&:name)
    assert_match(/b\.json\.gz .* UTC/, @io.string)
  end

  test "parses REWRITE" do
    assert_equal({ "https://a.com" => "https://b.com", "http://a.com" => "https://b.com" },
                 MaglevSnapshots::Tasks.parse_rewrite("https://a.com=>https://b.com, http://a.com => https://b.com"))
    assert_equal({}, MaglevSnapshots::Tasks.parse_rewrite(nil))
    assert_raises(MaglevSnapshots::Error) { MaglevSnapshots::Tasks.parse_rewrite("https://a.com") }
  end

  test "the engine adds the rake tasks to the app" do
    rake_files = MaglevSnapshots::Engine.paths["lib/tasks"].existent
    assert_includes rake_files.map { |file| File.basename(file) }, "maglev_snapshots.rake"

    previous, Rake.application = Rake.application, Rake::Application.new
    rake_files.each { |file| load file }
    %w[export check import list].each { |name| assert Rake::Task.task_defined?("maglev_snapshots:#{name}") }
  ensure
    Rake.application = previous
  end
end
