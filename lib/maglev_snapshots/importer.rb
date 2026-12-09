module MaglevSnapshots
  # Replaces the content of this app's registered components with a snapshot's, in one
  # transaction: each component's tables are emptied, then refilled with the snapshot's rows,
  # ids included. A component the snapshot doesn't have is left as is.
  #
  # A snapshot with images (an archive) also restores the image library's files: each is
  # uploaded to this app's Active Storage service before anything else changes (or reused, if
  # a file with the same checksum is already there), then attached in the transaction. Files
  # are never deleted: the ones the import detaches stay in storage, unattached.
  #
  #   MaglevSnapshots::Importer.new(snapshot, rewrite: { "https://www.example.com" => "https://staging.example.com" }).call
  #
  # rewrite: replaces text in every string value (image and link URLs, mostly)
  # force: imports even when #problems finds the snapshot doesn't fit (e.g. missing section types)
  # backup: exports the current content first (default: config.backup_before_import), see Result#backup
  class Importer
    BATCH_SIZE = 500

    # backup: the SnapshotFile of the content saved before the import, if any
    Result = Struct.new(:counts, :warnings, :backup, keyword_init: true) do
      # The backup's file, when snapshots are kept on disk
      def backup_path
        backup&.path
      end
    end

    def initialize(snapshot, rewrite: {}, force: false, backup: MaglevSnapshots.config.backup_before_import,
                   components: MaglevSnapshots.components)
      @snapshot = snapshot
      @rewrite = rewrite.to_h.reject { |from, _| from.to_s.empty? }
      @force = force
      @backup = backup
      @components = components
    end

    # Reasons the snapshot can't be imported as is
    def problems
      problems = []
      theme = Maglev.local_themes&.first
      if theme.nil?
        problems << "This app has no Maglev theme"
      else
        missing = @snapshot.section_types - theme.sections.map(&:id)
        if missing.any?
          problems << "The theme (#{theme.id}) has no #{missing.to_sentence} section#{'s' if missing.many?}, " \
                      "which the snapshot's content uses"
        end
      end
      if @snapshot.files? && Maglev.config.uploader != :active_storage
        problems << "The snapshot has images, but this app doesn't use Maglev's Active Storage uploader"
      end
      if @snapshot.components.keys.none? { |name| component(name) }
        problems << "The snapshot has none of this app's components (#{@components.map(&:name).join(', ')})"
      end
      problems
    end

    # Things that won't stop an import but are worth knowing
    def warnings
      warnings = []
      manifest = @snapshot.manifest
      theme_id = Maglev.local_themes&.first&.id
      if manifest["theme_id"] && theme_id && manifest["theme_id"] != theme_id
        warnings << "The snapshot was made with the #{manifest['theme_id']} theme, this app has #{theme_id}"
      end
      if manifest["maglev_version"] && minor(manifest["maglev_version"]) != minor(Maglev::VERSION)
        warnings << "The snapshot was made with Maglev #{manifest['maglev_version']}, this app has #{Maglev::VERSION}"
      end
      (@snapshot.components.keys - @components.map(&:name)).each do |name|
        warnings << "Skipping the snapshot's #{name} content: nothing in this app registers it"
      end
      @components.each do |component|
        next if @snapshot.components.key?(component.name)

        warnings << if component.attachment?
          "The snapshot was saved without #{component.name}, so this app's are left as is"
        else
          "The snapshot has no #{component.name} content, so this app's is left as is"
        end
      end
      each_table do |_component, model, rows|
        unknown = rows.flat_map(&:keys).uniq - model.column_names
        next if unknown.empty?

        warnings << "Dropping #{model.table_name} columns this app doesn't have: #{unknown.join(', ')}"
      end
      warnings
    end

    def call
      problems = self.problems
      raise IncompatibleSnapshot, problems if problems.any? && !@force

      backup = write_backup if @backup
      blob_ids = upload_files
      ActiveRecord::Base.transaction do
        tables = []
        each_table { |_component, model, rows| tables << [ model, rows ] }
        tables.reverse_each { |model, _| model.unscoped.delete_all }
        tables.each { |model, rows| insert(model, rows) }
        attach_files(blob_ids)
      end
      reset_primary_key_sequences
      imported_components.each { |component| component.after_import&.call }

      Result.new(counts: current_counts, warnings: warnings, backup:)
    end

    # The row counts of the tables the import replaces, as they are now:
    # { "maglev" => { "maglev_pages" => 3, ... }, ... }
    def current_counts
      counts = {}
      each_table do |component, model, _rows|
        (counts[component.name] ||= {})[model.table_name] = model.unscoped.count
      end
      counts
    end

    private

    def imported_components
      @components.select { |component| @snapshot.components.key?(component.name) }
    end

    def component(name)
      @components.find { |component| component.name == name.to_s }
    end

    # Yields the tables of each component both this app and the snapshot have, in insert order
    def each_table
      imported_components.each do |component|
        component.models.each do |model|
          yield component, model, @snapshot.rows(component.name, model.table_name)
        end
      end
    end

    def insert(model, rows)
      types = model.column_names.index_with { |column| model.type_for_attribute(column) }
      rows.each_slice(BATCH_SIZE) do |batch|
        values = batch.map do |row|
          row.slice(*types.keys).to_h { |column, value| [ column, deserialize(types[column], rewrite(value)) ] }
        end
        model.insert_all!(values, record_timestamps: false)
      end
    end

    # The value as the model holds it, from the snapshot's (see Exporter#serialize)
    def deserialize(type, value)
      return type.cast(value) if value.nil? || !type.is_a?(ActiveRecord::Type::Json)

      type.deserialize(JSON.generate(value))
    end

    def rewrite(value)
      return value if @rewrite.empty?

      case value
      when String then @rewrite.reduce(value) { |string, (from, to)| string.gsub(from.to_s, to.to_s) }
      when Array then value.map { |item| rewrite(item) }
      when Hash then value.transform_values { |item| rewrite(item) }
      else value
      end
    end

    # Rows inserted with their own ids leave PostgreSQL's id sequences behind
    def reset_primary_key_sequences
      each_table do |_component, model, _rows|
        connection = model.connection
        connection.reset_pk_sequence!(model.table_name) if connection.respond_to?(:reset_pk_sequence!)
      end
    end

    # The content about to be replaced: with its images when the snapshot replaces those too
    def write_backup
      images = imported_components.any?(&:attachment?)
      snapshot = Exporter.new(components: @components, images:).call
      backup = SnapshotFile.save(snapshot, "pre-import")
      SnapshotFile.prune_backups
      backup
    end

    # The snapshot's files this import restores (those of the components with an attachment
    # it imports), keyed by record type and attachment name
    def restored_files
      return @restored_files if defined?(@restored_files)

      kinds = imported_components.select(&:attachment?).flat_map do |component|
        component.models.map { |model| [ model.polymorphic_name, component.attachment ] }
      end
      @restored_files = @snapshot.files.select { |file| kinds.include?([ file["record_type"], file["name"] ]) }
    end

    # Uploads the files to this app's storage, before the transaction (an upload can be slow,
    # and a missing or corrupt file stops the import before anything changes).
    # Returns { path in the archive => blob id }.
    def upload_files
      wanted = restored_files.index_by { |file| file["path"] }
      return {} if wanted.empty?

      service_name = ActiveStorage::Blob.service.name
      blob_ids = {}
      @snapshot.each_file do |file, io|
        next unless wanted.key?(file["path"])

        blob = ActiveStorage::Blob.find_by(checksum: file["checksum"], byte_size: file["byte_size"], service_name:)
        blob ||= upload_blob(file, io)
        blob_ids[file["path"]] = blob.id
      end
      blob_ids
    end

    def upload_blob(file, io)
      Tempfile.create([ "maglev-snapshot", File.extname(file["filename"]) ], binmode: true) do |tempfile|
        IO.copy_stream(io, tempfile)
        tempfile.rewind
        blob = ActiveStorage::Blob.create_and_upload!(
          io: tempfile, filename: file["filename"], content_type: file["content_type"],
          metadata: file["metadata"] || {}, identify: false
        )
        next blob if blob.checksum == file["checksum"]

        blob.purge
        raise InvalidSnapshot, "#{file['path']} is damaged: its checksum doesn't match the snapshot's"
      end
    end

    # Points the restored records at their files: their old attachments are removed (the files
    # stay in storage), the snapshot's are added
    def attach_files(blob_ids)
      imported_components.select(&:attachment?).each do |component|
        component.models.each do |model|
          ActiveStorage::Attachment.where(record_type: model.polymorphic_name, name: component.attachment).delete_all
        end
      end
      return if restored_files.empty?

      now = Time.current
      rows = restored_files.map do |file|
        { name: file["name"], record_type: file["record_type"], record_id: file["record_id"],
          blob_id: blob_ids.fetch(file["path"]), created_at: now }
      end
      ActiveStorage::Attachment.insert_all!(rows)
    end

    def minor(version)
      version.to_s.split(".").first(2).join(".")
    end
  end
end
