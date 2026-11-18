require "json"
require "zlib"
require "rubygems/package"

module MaglevSnapshots
  # The content of a site at one moment: a manifest describing where it came from, the rows of
  # each component's tables and, for a snapshot with images, the list of their files.
  #
  #   {
  #     "manifest": { "format": "maglev-snapshot", "format_version": 1, "created_at": ..., ... },
  #     "components": { "maglev": { "maglev_sites": [ { "id": 1, ... } ], "maglev_pages": [ ... ] } },
  #     "files": [ { "path": "files/12-hero.jpg", "record_type": "Maglev::Asset", "record_id": 12, ... } ]
  #   }
  #
  # A snapshot without files is that JSON (gzipped when the file name ends in .gz). One with
  # files is a .tar.gz archive: snapshot.json first, then the files, which are streamed in and
  # out rather than held in memory.
  class Snapshot
    FORMAT = "maglev-snapshot".freeze
    # 2: snapshots with files (archives). Snapshots without files are still written as 1.
    FORMAT_VERSION = 2
    GZIP_MAGIC = "\x1F\x8B".b.freeze
    JSON_ENTRY = "snapshot.json".freeze
    CHUNK_SIZE = 1024 * 1024
    FILE_KEYS = %w[path record_type record_id name filename content_type byte_size checksum].freeze

    attr_reader :manifest, :components, :files

    # max_size caps the unzipped size, all files included (for uploads: a small gzip file can
    # unzip to gigabytes). It also makes sure an archive has every file it lists.
    def self.read(path, max_size: nil, source: path)
      if archive?(path)
        read_archive(path, max_size:, source:)
      else
        load(File.binread(path), max_size:, source:)
      end
    rescue Zlib::Error, Gem::Package::Error => e
      raise InvalidSnapshot, "#{source} isn't a readable snapshot file (#{e.message})"
    end

    # A snapshot from a JSON file's bytes, gzipped or not
    def self.load(raw, max_size: nil, source: "The file")
      raw = gunzip(raw, max_size) if raw.b.start_with?(GZIP_MAGIC)
      raise InvalidSnapshot, "#{source} is too big to be a snapshot" if max_size && raw.bytesize > max_size

      parse(raw)
    rescue Zlib::Error => e
      raise InvalidSnapshot, "#{source} isn't a readable gzip file (#{e.message})"
    end

    def self.parse(json, archive_path: nil)
      data = JSON.parse(json)
      raise InvalidSnapshot, "Not a Maglev snapshot" unless data.is_a?(Hash) && data["manifest"].is_a?(Hash)

      new(manifest: data["manifest"], components: data["components"] || {}, files: data["files"] || [], archive_path:)
    rescue JSON::ParserError => e
      raise InvalidSnapshot, "Not a Maglev snapshot: invalid JSON (#{e.message.lines.first&.strip})"
    end

    # Whether the file is a .tar.gz archive (a snapshot with files), whatever its name
    def self.archive?(path)
      File.open(path, "rb") do |io|
        return false unless io.read(2) == GZIP_MAGIC

        io.rewind
        header = Zlib::GzipReader.new(io).read(512).to_s
        header.byteslice(257, 5) == "ustar"
      end
    rescue Zlib::Error
      false
    end

    def self.read_archive(path, max_size:, source:)
      json = nil
      total = 0
      names = []
      each_archive_entry(path) do |entry|
        if entry.full_name == JSON_ENTRY && json.nil?
          json = entry.read(max_size ? max_size + 1 : nil).to_s
          total += json.bytesize
        elsif max_size
          names << entry.full_name
          while (chunk = entry.read(CHUNK_SIZE))
            total += chunk.bytesize
            raise InvalidSnapshot, "#{source} is too big to be a snapshot" if total > max_size
          end
        end
        raise InvalidSnapshot, "#{source} is too big to be a snapshot" if max_size && total > max_size
        break unless max_size # the JSON comes first: only a full check reads on
      end
      raise InvalidSnapshot, "#{source} has no #{JSON_ENTRY}: not a Maglev snapshot" if json.nil?

      parse(json, archive_path: path).tap do |snapshot|
        snapshot.send(:check_files_present!, names) if max_size
      end
    end
    private_class_method :read_archive

    def self.each_archive_entry(path, &)
      File.open(path, "rb") do |file|
        gzip = Zlib::GzipReader.new(file)
        Gem::Package::TarReader.new(gzip).each(&)
      ensure
        gzip&.finish
      end
    end
    private_class_method :each_archive_entry

    def self.gunzip(raw, max_size)
      reader = Zlib::GzipReader.new(StringIO.new(raw))
      max_size ? reader.read(max_size + 1).to_s : reader.read
    ensure
      reader&.close
    end
    private_class_method :gunzip

    # file_source: for a new snapshot with files, called with a file's entry and an IO to write
    # its bytes to (see Exporter). archive_path: the archive a snapshot was read from.
    def initialize(manifest:, components:, files: [], file_source: nil, archive_path: nil)
      @manifest = manifest
      @components = components
      @files = files
      @file_source = file_source
      @archive_path = archive_path
      validate!
    end

    def files?
      files.any?
    end

    # The files' total size, in bytes
    def files_size
      files.sum { |file| file["byte_size"] }
    end

    # Yields each file's entry and an IO to read its bytes from, in the archive's order.
    # Raises InvalidSnapshot, once the archive is read, if a file is missing from it.
    def each_file
      return enum_for(:each_file) unless block_given?
      return if files.empty?
      raise Error, "This snapshot's files aren't in an archive" unless @archive_path

      by_path = files.index_by { |file| file["path"] }
      seen = []
      self.class.send(:each_archive_entry, @archive_path) do |entry|
        file = by_path[entry.full_name]
        next unless file && !seen.include?(file["path"])

        seen << file["path"]
        yield file, entry
      end
      check_files_present!(seen)
    end

    # Writes the snapshot (a .tar.gz archive if it has files) through a temporary file, so a
    # half-written snapshot never shows up
    def write(path)
      path = Pathname(path)
      if files? && !path.to_s.end_with?(".tar.gz")
        raise Error, "A snapshot with images is a .tar.gz archive: #{path.basename} needs that extension"
      end

      path.dirname.mkpath
      partial = Pathname("#{path}.partial")
      if files?
        write_archive(partial)
      else
        json = JSON.pretty_generate(as_json)
        path.extname == ".gz" ? partial.binwrite(Zlib.gzip(json)) : partial.write(json)
      end
      partial.rename(path)
      path
    ensure
      partial.delete if partial&.exist?
    end

    def as_json(*)
      data = { "manifest" => manifest, "components" => components }
      data["files"] = files if files?
      data
    end

    def created_at
      Time.iso8601(manifest["created_at"]) if manifest["created_at"]
    end

    def rows(component_name, table_name)
      components.dig(component_name.to_s, table_name) || []
    end

    # { "maglev" => { "maglev_pages" => 3, ... }, ... }
    def counts
      components.transform_values { |tables| tables.transform_values(&:size) }
    end

    # Every section type the content uses (in any table with sections_translations)
    def section_types
      components.values.flat_map(&:values).flatten.flat_map do |row|
        Array(row["sections_translations"]&.values).flatten.filter_map { |section| section["type"] if section.is_a?(Hash) }
      end.uniq.sort
    end

    private

    def write_archive(path)
      File.open(path, "wb") do |file|
        gzip = Zlib::GzipWriter.new(file)
        Gem::Package::TarWriter.new(gzip) do |tar|
          json = JSON.pretty_generate(as_json)
          tar.add_file_simple(JSON_ENTRY, 0o644, json.bytesize) { |io| io.write(json) }
          if @file_source
            files.each { |entry| add_file(tar, entry) { |io| @file_source.call(entry, io) } }
          else
            each_file { |entry, source| add_file(tar, entry) { |io| IO.copy_stream(source, io) } }
          end
        end
      ensure
        gzip&.finish
      end
    end

    # TarWriter pads a file written short with zeros: a short file is an error here
    def add_file(tar, entry)
      written = nil
      tar.add_file_simple(entry["path"], 0o644, entry["byte_size"]) do |io|
        yield io
        written = io.written
      end
      return if written == entry["byte_size"]

      raise Error, "#{entry['path']} has #{written} bytes, #{entry['byte_size']} expected"
    end

    def check_files_present!(names)
      missing = files.map { |file| file["path"] } - names
      return if missing.empty?

      raise InvalidSnapshot, "The snapshot is missing #{missing.size} of its files (#{missing.first(3).join(', ')})"
    end

    def validate!
      raise InvalidSnapshot, "Not a Maglev snapshot" unless manifest["format"] == FORMAT

      version = manifest["format_version"]
      unless version.is_a?(Integer) && version.between?(1, FORMAT_VERSION)
        raise InvalidSnapshot, "Snapshot format version #{version.inspect} is not supported " \
                               "(this is maglevcms-snapshots #{VERSION}, which reads up to version #{FORMAT_VERSION})"
      end

      valid = components.is_a?(Hash) && components.values.all? do |tables|
        tables.is_a?(Hash) && tables.values.all? { |rows| rows.is_a?(Array) && rows.all?(Hash) }
      end
      raise InvalidSnapshot, "The snapshot's components are malformed" unless valid

      valid = files.is_a?(Array) && files.all? do |file|
        file.is_a?(Hash) && (FILE_KEYS - file.keys).empty? && file["byte_size"].is_a?(Integer) &&
          file["path"].is_a?(String) && file["path"].start_with?("files/")
      end
      raise InvalidSnapshot, "The snapshot's file list is malformed" unless valid
      raise InvalidSnapshot, "A snapshot with files needs format version 2" if files? && version < 2
    end
  end
end
