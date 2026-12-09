module MaglevSnapshots
  module Editor
    # The Snapshots screens, inside the Maglev editor: its layout, authentication
    # (Maglev.config.is_authenticated) and current locale/page context come with the parent.
    # Snapshots are those the gem keeps (config.store), whoever made them (these screens, the rake
    # tasks, or an import's automatic backup).
    class SnapshotsController < ::Maglev::Editor::BaseController
      before_action :set_snapshot_file, only: %i[download restore_form restore destroy]
      before_action :require_restore_from_editor, only: %i[restore_form restore]
      before_action :require_readable_snapshot, only: %i[restore_form restore]
      before_action :maglev_disable_turbo_cache, only: %i[upload_form upload restore_form restore]

      helper_method :restore_from_editor?

      def index
        @snapshot_files = SnapshotFile.all
      end

      # POST [images=1]: saves the content as it is now, with the image library if asked
      def create
        file = SnapshotFile.save(MaglevSnapshots.export(images: params[:images] == "1"), "maglev")
        redirect_to index_path, notice: flash_t(:created, name: file.name), status: :see_other
      rescue MaglevSnapshots::Error => e
        redirect_to index_path, alert: e.message, status: :see_other
      end

      # A file on disk is sent as is; one in Active Storage is streamed through, so it's only
      # ever served to editors
      def download
        file = @snapshot_file
        return send_file(file.path, filename: file.name, type: file.content_type) if file.path

        headers["Content-Type"] = file.content_type
        headers["Content-Disposition"] = ActionDispatch::Http::ContentDisposition.format(disposition: "attachment", filename: file.name)
        headers["Content-Length"] = file.size.to_s
        blob = file.blob
        self.response_body = Enumerator.new { |body| blob.download { |chunk| body << chunk } }
      end

      def upload_form
      end

      # POST: stores the file if it's a snapshot, then shows what restoring it would do
      def upload
        file = SnapshotFile.store_upload(params[:file])
        target = restore_from_editor? ? restore_path(file) : index_path
        redirect_to target, notice: flash_t(:uploaded, name: file.name), status: :see_other
      rescue InvalidSnapshot => e
        @error = e.message
        render :upload_form, status: :unprocessable_content
      end

      # GET: what the snapshot holds, what it would replace, and whether it fits this app
      def restore_form
        @importer = build_importer
      end

      # POST ?confirm=1[&force=1][&rewrite_from=...&rewrite_to=...]
      def restore
        @importer = build_importer(rewrite: rewrite_param, force: params[:force] == "1")
        unless params[:confirm] == "1"
          @error = t("maglev_snapshots.editor.restore.confirm_required")
          return render :restore_form, status: :unprocessable_content
        end

        result = @importer.call
        notice = flash_t(:restored, name: @snapshot_file.name, backup: result.backup.name)
        redirect_to restored_site_index_path, notice:, status: :see_other
      rescue IncompatibleSnapshot
        @error = t("maglev_snapshots.editor.restore.incompatible")
        render :restore_form, status: :unprocessable_content
      rescue InvalidSnapshot => e # e.g. a damaged image file, found before anything changed
        @error = e.message
        render :restore_form, status: :unprocessable_content
      end

      def destroy
        @snapshot_file.destroy
        redirect_to index_path, notice: flash_t(:destroyed, name: @snapshot_file.name), status: :see_other
      end

      private

      def set_snapshot_file
        @snapshot_file = SnapshotFile.find(params[:name])
      end

      def restore_from_editor?
        MaglevSnapshots.config.restore_from_editor
      end

      def require_restore_from_editor
        raise ActionController::RoutingError, "Restoring from the editor is turned off" unless restore_from_editor?
      end

      def require_readable_snapshot
        return if @snapshot_file.readable?

        redirect_to index_path, alert: flash_t(:unreadable, name: @snapshot_file.name, error: @snapshot_file.error),
                                status: :see_other
      end

      # The editor always saves the current content first
      def build_importer(**options)
        Importer.new(@snapshot_file.snapshot, **options, backup: true)
      end

      def rewrite_param
        from = params[:rewrite_from].to_s.strip
        from.empty? ? {} : { from => params[:rewrite_to].to_s.strip }
      end

      def index_path
        editor_maglev_snapshots_snapshots_path(**maglev_editing_route_context)
      end

      def restore_path(file)
        restore_editor_maglev_snapshots_snapshot_path(file, **maglev_editing_route_context)
      end

      # The page and locale in the editor's URL may be gone after a restore: back to the list,
      # on the restored site's home page, in its default locale
      def restored_site_index_path
        site = Maglev::Site.first
        locale = site&.default_locale_prefix || Maglev::I18n.current_locale
        page = Maglev::Page.home(locale).first || Maglev::Page.first
        return editor_root_path unless page

        editor_maglev_snapshots_snapshots_path(locale:, page_id: page.id)
      end

      def flash_t(key, **options)
        t("maglev_snapshots.editor.flash.#{key}", **options)
      end
    end
  end
end
