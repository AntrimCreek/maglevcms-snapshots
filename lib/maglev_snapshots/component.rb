module MaglevSnapshots
  # A named set of tables saved and restored together: Maglev's own content, or a plugin's
  # tables. Models are listed in insert order, and are deleted in reverse. after_import is
  # called once the import is committed (e.g. to clear a cache: an import skips callbacks).
  #
  # attachment names an Active Storage has_one_attached the models have: such a component
  # carries files, so it's only in snapshots made with images (see Exporter).
  class Component
    attr_reader :name, :model_names, :after_import, :attachment

    def initialize(name, models:, after_import: nil, attachment: nil)
      @name = name.to_s
      @model_names = Array(models).map(&:to_s)
      @after_import = after_import
      @attachment = attachment&.to_s
    end

    def attachment?
      attachment.present?
    end

    def models
      model_names.map(&:constantize)
    end

    def model_for_table(table_name)
      models.find { |model| model.table_name == table_name }
    end
  end
end
