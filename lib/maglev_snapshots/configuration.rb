module MaglevSnapshots
  class Configuration
    CORE_MODELS = %w[Maglev::Site Maglev::Page Maglev::PagePath Maglev::SectionsContentStore].freeze

    # Where the rake tasks write snapshots, the automatic pre-import backups included
    # (default: storage/maglev_snapshots, which survives deploys on most setups)
    attr_writer :directory

    # Whether an import first saves the content it's about to replace
    attr_accessor :backup_before_import

    attr_reader :components

    def initialize
      @backup_before_import = true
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
