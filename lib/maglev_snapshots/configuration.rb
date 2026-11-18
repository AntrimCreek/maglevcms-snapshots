module MaglevSnapshots
  class Configuration
    CORE_MODELS = %w[Maglev::Site Maglev::Page Maglev::PagePath Maglev::SectionsContentStore].freeze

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

    attr_reader :components

    def initialize
      @backup_before_import = true
      @restore_from_editor = true
      @max_upload_size = 50.megabytes
      @components = {}
      register(:maglev, models: CORE_MODELS)
    end

    def directory
      Pathname(@directory || Rails.root.join("storage", "maglev_snapshots"))
    end

    def register(name, models:, after_import: nil)
      component = Component.new(name, models:, after_import:)
      @components[component.name] = component
    end
  end
end
