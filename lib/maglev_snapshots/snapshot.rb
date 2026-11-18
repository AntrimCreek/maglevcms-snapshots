require "json"
require "zlib"

module MaglevSnapshots
  # The content of a site at one moment: a manifest describing where it came from, and the
  # rows of each component's tables.
  #
  #   {
  #     "manifest": { "format": "maglev-snapshot", "format_version": 1, "created_at": ..., ... },
  #     "components": { "maglev": { "maglev_sites": [ { "id": 1, ... } ], "maglev_pages": [ ... ] } }
  #   }
  #
  # Files ending in .gz are gzipped.
  class Snapshot
    FORMAT = "maglev-snapshot".freeze
    FORMAT_VERSION = 1
    GZIP_MAGIC = "\x1F\x8B".b.freeze

    attr_reader :manifest, :components

    def self.read(path)
      load(File.binread(path), source: path)
    end

    # A snapshot from a file's bytes, gzipped or not. max_size caps the unzipped size
    # (for uploads: a small gzip file can unzip to gigabytes).
    def self.load(raw, max_size: nil, source: "The file")
      raw = gunzip(raw, max_size) if raw.b.start_with?(GZIP_MAGIC)
      raise InvalidSnapshot, "#{source} is too big to be a snapshot" if max_size && raw.bytesize > max_size

      parse(raw)
    rescue Zlib::Error => e
      raise InvalidSnapshot, "#{source} isn't a readable gzip file (#{e.message})"
    end

    def self.gunzip(raw, max_size)
      reader = Zlib::GzipReader.new(StringIO.new(raw))
      max_size ? reader.read(max_size + 1).to_s : reader.read
    ensure
      reader&.close
    end
    private_class_method :gunzip

    def self.parse(json)
      data = JSON.parse(json)
      raise InvalidSnapshot, "Not a Maglev snapshot" unless data.is_a?(Hash) && data["manifest"].is_a?(Hash)

      new(manifest: data["manifest"], components: data["components"] || {})
    rescue JSON::ParserError => e
      raise InvalidSnapshot, "Not a Maglev snapshot: invalid JSON (#{e.message.lines.first&.strip})"
    end

    def initialize(manifest:, components:)
      @manifest = manifest
      @components = components
      validate!
    end

    def write(path)
      path = Pathname(path)
      path.dirname.mkpath
      json = JSON.pretty_generate(as_json)
      path.extname == ".gz" ? path.binwrite(Zlib.gzip(json)) : path.write(json)
      path
    end

    def as_json(*)
      { "manifest" => manifest, "components" => components }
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
    end
  end
end
