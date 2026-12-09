module MaglevSnapshots
  # Snapshots as files in a directory (config.store = :disk, the default)
  class DiskStore
    class File < SnapshotFile
      attr_reader :path

      def initialize(path)
        @path = Pathname(path)
        super(@path.basename.to_s)
      end

      def size
        path.size
      end

      def mtime
        path.mtime
      end

      def local_path
        path
      end

      def destroy
        path.delete
      end

      def ==(other)
        other.is_a?(File) && other.path == path
      end
    end

    attr_reader :directory

    def initialize(directory)
      @directory = Pathname(directory)
    end

    def location
      directory.to_s
    end

    def all
      return [] unless directory.directory?

      directory.children.select { |path| path.file? && SnapshotFile.valid_name?(path.basename.to_s) }
               .map { |path| File.new(path) }
    end

    def find(name)
      path = directory.join(name)
      File.new(path) if path.file?
    end

    def exist?(name)
      directory.join(name).exist?
    end

    # Yields the path to write the new snapshot to (in a hidden directory, which the list
    # skips), then moves it into place, so a half-written snapshot never shows up
    def create(name)
      directory.mkpath
      partial = directory.join(".partial-#{SecureRandom.hex(8)}")
      partial.mkdir
      yield partial.join(name)

      path = directory.join(name)
      partial.join(name).rename(path)
      File.new(path)
    ensure
      FileUtils.rm_rf(partial) if partial
    end
  end
end
