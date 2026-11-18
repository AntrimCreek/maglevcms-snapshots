module MaglevSnapshots
  # Prepended into Maglev's editor sidebar (Maglev::Uikit::AppLayout::SidebarComponent) to
  # add the Snapshots link after Maglev's own (and other plugins'). The sidebar's links are
  # slots filled by the layout's block, which ViewComponent only runs when they're first read,
  # so the link is added there (before_render would be too early).
  module SidebarLink
    ICON = "history".freeze

    def links
      result = super
      return result if @maglev_snapshots_link_added

      @maglev_snapshots_link_added = true
      return result unless helpers.respond_to?(:maglev_editing_route_context)

      with_link(
        path: helpers.editor_maglev_snapshots_snapshots_path(helpers.maglev_editing_route_context),
        icon: ICON,
        active: helpers.controller.is_a?(MaglevSnapshots::Editor::SnapshotsController),
        label: helpers.t("maglev_snapshots.editor.sidebar_label"),
        options: { data: { controller: "prevent-same-path" } }
      )
      super
    end
  end
end
