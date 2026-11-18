module MaglevSnapshots
  # A snapshot file in the snapshots directory (config.directory): saved by the rake tasks or
  # the editor, uploaded in the editor, or an automatic backup made before an import.
  # Files are only ever looked up by a plain name inside the directory, never by a path.
  class SnapshotFile
    NAME_FORMAT = /\A[\w-][\w.-]*\.(json|json\.gz|tar\.gz)\z/
    KINDS = { "pre-import-" => :backup, "uploaded-" => :upload }.freeze
    # A gzipped upload may unzip to this many times config.max_upload_size
    MAX_UNZIP_RATIO = 10

    attr_reader :path

    class << self
      def directory
        MaglevSnapshots.config.directory
      end

      # Newest first
      def all
        return [] unless directory.directory?

        directory.children.select { |path| path.file? && valid_name?(path.basename.to_s) }
                 .map { |path| new(path) }
                 .sort_by { |file| [ -file.mtime.to_f, file.name ] }
      end

      def find(name)
        name = name.to_s
        path = directory.join(name) if valid_name?(name)
        raise ActiveRecord::RecordNotFound, "No snapshot named #{name.inspect}" unless path&.file?

        new(path)
      end

      def valid_name?(name)
        NAME_FORMAT.match?(name)
      end

      # A path for a new snapshot: "<prefix>-<UTC time>[-<label>].json", with a counter added
      # if a snapshot already has that name
      def new_path(prefix, label: nil, extension: ".json")
        base = [ prefix, Time.now.utc.strftime("%Y%m%d-%H%M%S"), label.presence ].compact.join("-")
        path = directory.join("#{base}#{extension}")
        counter = 1
        path = directory.join("#{base}-#{counter += 1}#{extension}") while path.exist?
        path
      end

      # Saves an uploaded file (an ActionDispatch::Http::UploadedFile, or any IO with a
      # size and an original_filename), once it's checked to be a snapshot (an archive is
      # read through, to check it has all its files). It's copied to a hidden file first, which
      # the list skips.
      def store_upload(upload)
        raise InvalidSnapshot, "Choose a snapshot file" if upload.blank?

        max_size = MaglevSnapshots.config.max_upload_size
        if upload.size > max_size
          raise InvalidSnapshot, "The file is too big (#{human_size(upload.size)}, at most #{human_size(max_size)})"
        end

        directory.mkpath
        incoming = directory.join(".upload-#{SecureRandom.hex(8)}")
        IO.copy_stream(upload, incoming.to_s)
        Snapshot.read(incoming, max_size: max_size * MAX_UNZIP_RATIO, source: "The file")

        path = new_path("uploaded", label: upload_label(upload), extension: extension_of(incoming))
        incoming.rename(path)
        new(path)
      ensure
        incoming&.delete if incoming&.exist?
      end

      # Deletes the oldest automatic backups past keep (config.keep_backups; nil keeps them all).
      # Returns the deleted files.
      def prune_backups(keep: MaglevSnapshots.config.keep_backups)
        return [] if keep.nil?

        all.select { |file| file.kind == :backup }.drop([ keep, 0 ].max).each(&:destroy)
      end

      def human_size(bytes)
        ActiveSupport::NumberHelper.number_to_human_size(bytes)
      end

      private

      def extension_of(path)
        return ".tar.gz" if Snapshot.archive?(path)

        File.binread(path, 2) == Snapshot::GZIP_MAGIC ? ".json.gz" : ".json"
      end

      # The uploaded file's own name, reduced to safe characters: "prod site.json.gz" is "prod-site"
      def upload_label(upload)
        name = upload.respond_to?(:original_filename) ? upload.original_filename.to_s : ""
        File.basename(name).sub(/\.(json|json\.gz|tar\.gz)\z/i, "").gsub(/[^\w-]+/, "-").gsub(/\A-+|-+\z/, "").first(40)
      end
    end

    def initialize(path)
      @path = Pathname(path)
    end

    def name
      path.basename.to_s
    end

    alias_method :to_param, :name

    # :snapshot, :upload or :backup (made before an import)
    def kind
      KINDS.find { |prefix, _| name.start_with?(prefix) }&.last || :snapshot
    end

    def size
      path.size
    end

    def human_size
      self.class.human_size(size)
    end

    def mtime
      path.mtime
    end

    # The snapshot, or nil if the file can't be read as one (see #error)
    def snapshot
      load_snapshot
      @snapshot
    end

    def error
      load_snapshot
      @error
    end

    def readable?
      snapshot.present?
    end

    # Whether it's an archive, with images (by its name: no need to open it)
    def images?
      name.end_with?(".tar.gz")
    end

    def destroy
      path.delete
    end

    def ==(other)
      other.is_a?(SnapshotFile) && other.path == path
    end

    private

    def load_snapshot
      return if defined?(@snapshot)

      @snapshot = Snapshot.read(path)
      @error = nil
    rescue InvalidSnapshot => e
      @snapshot = nil
      @error = e.message
    end
  end
end
