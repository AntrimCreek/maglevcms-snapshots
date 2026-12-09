module MaglevSnapshots
  # Loads the rake tasks (lib/tasks) into the host app, and adds the Snapshots screens to the
  # Maglev editor
  class Engine < ::Rails::Engine
    engine_name "maglev_snapshots" # so: bin/rails maglev_snapshots:install:migrations
    initializer "maglev_snapshots.assets" do |app|
      if defined?(Sprockets) && app.config.respond_to?(:assets)
        app.config.assets.precompile += %w[maglev_snapshots/editor.css]
      end
    end

    # Inside Maglev's editor routes, so the screens keep its locale/page context. Snapshot
    # names have dots in them (site.json.gz), so they aren't taken for formats.
    initializer "maglev_snapshots.routes" do
      Maglev::Engine.routes.append do
        namespace :editor do
          scope ":locale/:page_id", as: :maglev_snapshots do
            resources :snapshots, controller: "/maglev_snapshots/editor/snapshots", param: :name,
                                  only: %i[index create destroy], constraints: { name: %r{[^/]+} }, format: false do
              member do
                get :download
                get :restore, action: :restore_form
                post :restore
              end
              collection do
                get :upload, action: :upload_form
                post :upload
              end
            end
          end
        end
      end
    end

    # Adds the Snapshots link to the editor's sidebar. to_prepare, so it's applied again to
    # the freshly loaded component class after each code reload in development.
    config.to_prepare do
      require "maglev_snapshots/sidebar_link"
      sidebar = Maglev::Uikit::AppLayout::SidebarComponent
      sidebar.prepend(MaglevSnapshots::SidebarLink) unless sidebar < MaglevSnapshots::SidebarLink
    end
  end
end
