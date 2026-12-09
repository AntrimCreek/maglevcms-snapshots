module MaglevSnapshots
  # A snapshot kept by the gem: saved by the rake tasks or the editor, uploaded in the editor,
  # or an automatic backup made before an import. Where they're kept is config.store: files in
  # config.directory (DiskStore), or in Active Storage (ActiveStorageStore), each store's
  # snapshots being a subclass of this one. Snapshots are only ever looked up by a plain name,
  # never by a path.
  class SnapshotFile
    NAME_FORMAT = /\A[\w-][\w.-]*\.(json|json\.gz|tar\.gz)\z/
    KINDS = { "pre-import-" => :backup, "uploaded-" => :upload }.freeze
    # A gzipped upload may unzip to this many times config.max_upload_size
    MAX_UNZIP_RATIO = 10

    class << self
      # The configured store (a new one each time, so it follows config changes)
      def store
        config = MaglevSnapshots.config
        config.store == :active_storage ? ActiveStorageStore.new(service: config.service) : DiskStore.new(config.directory)
      end

      def directory
        MaglevSnapshots.config.directory
      end

      # Where the snapshots are, for messages: a directory, or Active Storage and its service
      def location
        store.location
      end

      # Newest first
      def all
        store.all.sort_by { |file| [ -file.mtime.to_f, file.name ] }
      end

      def find(name)
        name = name.to_s
        file = store.find(name) if valid_name?(name)
        raise ActiveRecord::RecordNotFound, "No snapshot named #{name.inspect}" unless file

        file
      end

      def valid_name?(name)
        NAME_FORMAT.match?(name)
      end

      # A name for a new snapshot: "<prefix>-<UTC time>[-<label>].json", with a counter added
      # if a snapshot already has that name
      def new_name(prefix, label: nil, extension: ".json", store: self.store)
        base = [ prefix, Time.now.utc.strftime("%Y%m%d-%H%M%S"), label.presence ].compact.join("-")
        name = "#{base}#{extension}"
        counter = 1
        name = "#{base}-#{counter += 1}#{extension}" while store.exist?(name)
        name
      end

      # Keeps a snapshot under a new name ("<prefix>-<time>[-<label>]", .tar.gz if it has
      # files) and returns it
      def save(snapshot, prefix, label: nil)
        store = self.store
        name = new_name(prefix, label:, extension: snapshot.files? ? ".tar.gz" : ".json", store:)
        store.create(name) { |path| snapshot.write(path) }
      end

      # Keeps an uploaded file (an ActionDispatch::Http::UploadedFile, or any IO with a size
      # and an original_filename), once it's checked to be a snapshot (an archive is read
      # through, to check it has all its files)
      def store_upload(upload)
        raise InvalidSnapshot, "Choose a snapshot file" if upload.blank?

        max_size = MaglevSnapshots.config.max_upload_size
        if upload.size > max_size
          raise InvalidSnapshot, "The file is too big (#{human_size(upload.size)}, at most #{human_size(max_size)})"
        end

        Tempfile.create("maglev-snapshot-upload", binmode: true) do |incoming|
          IO.copy_stream(upload, incoming)
          incoming.close
          Snapshot.read(incoming.path, max_size: max_size * MAX_UNZIP_RATIO, source: "The file")

          store = self.store
          name = new_name("uploaded", label: upload_label(upload), extension: extension_of(incoming.path), store:)
          store.create(name) { |path| FileUtils.cp(incoming.path, path) }
        end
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

    attr_reader :name

    def initialize(name)
      @name = name
    end

    alias_method :to_param, :name

    # :snapshot, :upload or :backup (made before an import)
    def kind
      KINDS.find { |prefix, _| name.start_with?(prefix) }&.last || :snapshot
    end

    def human_size
      self.class.human_size(size)
    end

    # The file on disk, or nil when it's kept elsewhere (#local_path gives a copy)
    def path
      nil
    end

    def content_type
      name.end_with?(".gz") ? "application/gzip" : "application/json"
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

    # Each store's snapshots also have: size (in bytes), mtime (when it was saved), local_path
    # (a path to read it at: the file, or a local copy) and destroy

    private

    def load_snapshot
      return if defined?(@snapshot)

      @snapshot = Snapshot.read(local_path, source: path || name)
      @error = nil
    rescue InvalidSnapshot => e
      @snapshot = nil
      @error = e.message
    end
  end
end
