module MaglevSnapshots
  class Configuration
    CORE_MODELS = %w[Maglev::Site Maglev::Page Maglev::PagePath Maglev::SectionsContentStore].freeze
    # The image library: the rows, and their files (Maglev's Active Storage uploader)
    IMAGE_MODELS = %w[Maglev::Asset].freeze

    # Where the rake tasks write snapshots, the automatic pre-import backups included
    # (default: storage/maglev_snapshots, which survives deploys on most setups)
    attr_writer :directory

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

    def register(name, models:, after_import: nil, attachment: nil)
      component = Component.new(name, models:, after_import:, attachment:)
      @components[component.name] = component
    end
  end
end
