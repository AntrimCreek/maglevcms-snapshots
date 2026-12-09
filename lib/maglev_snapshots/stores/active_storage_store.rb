module MaglevSnapshots
  # Snapshots kept in Active Storage (config.store = :active_storage), on config.service or
  # the app's own service: a StoredSnapshot row each, with the file attached. For hosts whose
  # disk is wiped on deploy or not shared between servers, like Heroku.
  class ActiveStorageStore
    class File < SnapshotFile
      attr_reader :record

      def initialize(record)
        @record = record
        super(record.name)
      end

      def blob
        record.file.blob
      end

      def size
        blob.byte_size
      end

      def mtime
        record.created_at
      end

      # A local copy of the file, downloaded on first use. It's deleted by #close, or once
      # this object is garbage collected (a Tempfile).
      def local_path
        @local_copy ||= Tempfile.new([ "maglev-snapshot-", ".#{name.split('.', 2).last}" ], binmode: true).tap do |file|
          blob.download { |chunk| file.write(chunk) }
          file.close
        end
        Pathname(@local_copy.path)
      end

      def close
        @local_copy&.close!
        @local_copy = nil
      end

      def destroy
        close
        record.destroy_with_file
      end

      def ==(other)
        other.is_a?(File) && other.record == record
      end
    end

    attr_reader :service

    def initialize(service: nil)
      @service = service
    end

    def location
      "Active Storage (#{service_name})"
    end

    def all
      StoredSnapshot.joins(:file_attachment).includes(file_attachment: :blob).map { |record| File.new(record) }
    end

    def find(name)
      record = StoredSnapshot.joins(:file_attachment).includes(file_attachment: :blob).find_by(name:)
      File.new(record) if record
    end

    def exist?(name)
      StoredSnapshot.exists?(name:)
    end

    # Yields a local path to write the new snapshot to, then uploads it
    def create(name)
      Dir.mktmpdir("maglev-snapshot-") do |dir|
        path = Pathname(dir).join(name)
        yield path

        # Uploaded first, then attached: an attached IO would only be uploaded once the
        # record's transaction commits, which may be an outer one
        blob = path.open("rb") do |io|
          ::ActiveStorage::Blob.create_and_upload!(io:, filename: name, content_type: content_type(name),
                                                   identify: false, service_name:)
        end
        begin
          File.new(StoredSnapshot.create!(name:, file: blob))
        rescue StandardError
          blob.purge
          raise
        end
      end
    end

    private

    def content_type(name)
      name.end_with?(".gz") ? "application/gzip" : "application/json"
    end

    def service_name
      (service || ::ActiveStorage::Blob.service.name).to_s
    end
  end
end
