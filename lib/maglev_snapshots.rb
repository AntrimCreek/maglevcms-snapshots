require "maglev"
require "maglev_snapshots/version"
require "maglev_snapshots/errors"
require "maglev_snapshots/component"
require "maglev_snapshots/configuration"
require "maglev_snapshots/snapshot"
require "maglev_snapshots/snapshot_file"
require "maglev_snapshots/stores/disk_store"
require "maglev_snapshots/stores/active_storage_store"
require "maglev_snapshots/exporter"
require "maglev_snapshots/importer"
require "maglev_snapshots/engine"

# Back up and restore the content of a Maglev site as a portable JSON snapshot.
#
#   snapshot = MaglevSnapshots.export
#   snapshot.write("site.json")
#
#   MaglevSnapshots.import(MaglevSnapshots::Snapshot.read("site.json"))
#
# Other gems add their own tables to snapshots:
#
#   MaglevSnapshots.register(:redirects, models: %w[MaglevRedirects::Redirect], after_import: -> { ... })
module MaglevSnapshots
  # Controllers in this namespace live inside the Maglev editor, so they use Maglev's routes,
  # not the host app's: Rails binds a controller's url helpers to the first namespace module
  # answering this (see AbstractController::Railties::RoutesHelpers).
  def self.railtie_routes_url_helpers(include_path_helpers = true)
    Maglev.railtie_routes_url_helpers(include_path_helpers)
  end

  class << self
    def config
      @config ||= Configuration.new
    end

    def configure
      yield config
      config
    end

    # Adds a set of tables to every snapshot. models are class names, in insert order
    # (a model before the ones that reference it); they're constantized on use, so they
    # can be given before the classes load. after_import is called once an import that
    # restored these tables is committed: an import skips the models' callbacks, so it's
    # the place to clear a cache.
    def register(name, models:, after_import: nil, attachment: nil)
      config.register(name, models:, after_import:, attachment:)
    end

    def components
      config.components.values
    end

    def export(**)
      Exporter.new(**).call
    end

    def import(snapshot, **)
      Importer.new(snapshot, **).call
    end
  end
end
