module MaglevSnapshots
  # Reads the registered components' tables into a Snapshot. Rows are saved column by column,
  # as stored, so a restore is exact (ids, lock versions and timestamps included). JSON columns
  # are saved as JSON (not as strings), whatever the database keeps them as.
  #
  # images: also saves the components with files (the image library), and their files, which
  # are read from Active Storage as the snapshot is written (see Snapshot#write).
  class Exporter
    def initialize(components: MaglevSnapshots.components, images: false)
      @images = images
      @components = images ? components : components.reject(&:attachment?)
    end

    def call
      check_uploader! if @images
      data = @components.to_h { |component| [ component.name, export_component(component) ] }
      blobs = {}
      files = @components.select(&:attachment?).flat_map { |component| export_files(component, blobs) }
      file_source = ->(file, io) { blobs.fetch(file["path"]).download { |chunk| io.write(chunk) } }

      Snapshot.new(manifest: manifest(files:), components: data, files:, file_source:)
    end

    private

    def check_uploader!
      return if Maglev.config.uploader == :active_storage

      raise Error, "Images can only be saved with Maglev's Active Storage uploader (config.uploader is " \
                   "#{Maglev.config.uploader.inspect})"
    end

    # One entry per attached file; blobs collects each one's blob by its path in the archive
    def export_files(component, blobs)
      component.models.flat_map do |model|
        scope = model.unscoped.includes("#{component.attachment}_attachment": :blob).order(model.primary_key)
        scope.find_each.filter_map do |record|
          attached = record.public_send(component.attachment)
          next unless attached.attached?

          blob = attached.blob
          path = archive_path(record, blob)
          blobs[path] = blob
          {
            "path" => path, "record_type" => model.polymorphic_name, "record_id" => record.id,
            "name" => component.attachment, "filename" => blob.filename.to_s, "content_type" => blob.content_type,
            "byte_size" => blob.byte_size, "checksum" => blob.checksum, "metadata" => blob.metadata.as_json
          }
        end
      end
    end

    # "files/maglev-asset-12-hero-image.jpg": unique, readable, and short enough for a tar entry
    def archive_path(record, blob)
      extension = blob.filename.extension_with_delimiter.first(10)
      base = blob.filename.base.parameterize.first(50)
      "files/#{record.model_name.param_key.dasherize}-#{record.id}-#{base}#{extension}"
    end

    def export_component(component)
      component.models.to_h { |model| [ model.table_name, export_rows(model) ] }
    end

    def export_rows(model)
      types = model.column_names.index_with { |column| model.type_for_attribute(column) }
      model.unscoped.order(model.primary_key).find_each.map do |record|
        types.to_h { |column, type| [ column, serialize(type, record.read_attribute(column)) ] }
      end
    end

    # Times keep their microseconds: Maglev compares published_at and updated_at
    # to tell whether a page has unpublished changes
    def serialize(type, value)
      value = type.serialize(value)
      case value
      when ActiveSupport::TimeWithZone, Time, DateTime then value.utc.iso8601(6)
      when String then type.is_a?(ActiveRecord::Type::Json) ? JSON.parse(value) : value
      else value.as_json
      end
    end

    def manifest(files:)
      site = Maglev::Site.first
      {
        "format" => Snapshot::FORMAT,
        "format_version" => files.any? ? 2 : 1,
        "created_at" => Time.now.utc.iso8601,
        "generator" => "maglevcms-snapshots #{VERSION}",
        "maglev_version" => Maglev::VERSION,
        "rails_env" => Rails.env.to_s,
        "database_adapter" => ActiveRecord::Base.connection_db_config.adapter,
        "theme_id" => Maglev.local_themes&.first&.id,
        "site_name" => site&.name,
        "locales" => site&.locale_prefixes&.map(&:to_s)
      }
    end
  end
end
