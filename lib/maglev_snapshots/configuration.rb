module MaglevSnapshots
  class Configuration
    CORE_MODELS = %w[Maglev::Site Maglev::Page Maglev::PagePath Maglev::SectionsContentStore].freeze
    # The image library: the rows, and their files (Maglev's Active Storage uploader)
    IMAGE_MODELS = %w[Maglev::Asset].freeze

    STORES = %i[disk active_storage].freeze

    # Where snapshots are kept, the automatic pre-import backups included:
    # :disk, files in config.directory (the default), or :active_storage, files in Active
    # Storage with a row each in maglev_snapshots (run bin/rails maglev_snapshots:install:migrations).
    # Active Storage suits hosts whose disk doesn't last or isn't shared, like Heroku.
    attr_reader :store

    # With store :disk: the directory (default: storage/maglev_snapshots, which survives
    # deploys on most setups)
    attr_writer :directory

    # With store :active_storage: the Active Storage service, by its name in
    # config/storage.yml (default: nil, the app's own service)
    attr_accessor :service

    # Whether an import first saves the content it's about to replace (always, in the editor)
    attr_accessor :backup_before_import

    # Whether editors can restore a snapshot from the editor. When false they can still save,
    # upload and download snapshots there; restoring takes bin/rails maglev_snapshots:import.
    attr_accessor :restore_from_editor

    # The largest file editors can upload (unzipped, a gzipped one can be 10 times that)
    attr_accessor :max_upload_size

    # How many automatic pre-import backups to keep: each import deletes the oldest ones past
    # this. nil keeps them all. Other snapshots (saved or uploaded) are never deleted.
    attr_accessor :keep_backups

    attr_reader :components

    def initialize
      @store = :disk
      @backup_before_import = true
      @restore_from_editor = true
      @max_upload_size = 50.megabytes
      @keep_backups = 10
      @components = {}
      register(:maglev, models: CORE_MODELS)
      register(:images, models: IMAGE_MODELS, attachment: :file)
    end

    def directory
      Pathname(@directory || Rails.root.join("storage", "maglev_snapshots"))
    end

    def store=(value)
      value = value.to_sym
      raise ArgumentError, "config.store is :disk or :active_storage, got #{value.inspect}" unless STORES.include?(value)

      @store = value
    end

    def register(name, models:, after_import: nil, attachment: nil)
      component = Component.new(name, models:, after_import:, attachment:)
      @components[component.name] = component
    end
  end
end
