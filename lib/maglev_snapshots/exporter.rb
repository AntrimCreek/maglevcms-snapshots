module MaglevSnapshots
  # Reads the registered components' tables into a Snapshot. Rows are saved column by column,
  # as stored, so a restore is exact (ids, lock versions and timestamps included). JSON columns
  # are saved as JSON (not as strings), whatever the database keeps them as.
  class Exporter
    def initialize(components: MaglevSnapshots.components)
      @components = components
    end

    def call
      data = @components.to_h { |component| [ component.name, export_component(component) ] }
      Snapshot.new(manifest: manifest, components: data)
    end

    private

    def export_component(component)
      component.models.to_h { |model| [ model.table_name, export_rows(model) ] }
    end

    def export_rows(model)
      types = model.column_names.index_with { |column| model.type_for_attribute(column) }
      model.unscoped.order(model.primary_key).find_each.map do |record|
        types.to_h { |column, type| [ column, serialize(type, record.read_attribute(column)) ] }
      end
    end

    # Times keep their microseconds: Maglev compares published_at and updated_at
    # to tell whether a page has unpublished changes
    def serialize(type, value)
      value = type.serialize(value)
      case value
      when ActiveSupport::TimeWithZone, Time, DateTime then value.utc.iso8601(6)
      when String then type.is_a?(ActiveRecord::Type::Json) ? JSON.parse(value) : value
      else value.as_json
      end
    end

    def manifest
      site = Maglev::Site.first
      {
        "format" => Snapshot::FORMAT,
        "format_version" => Snapshot::FORMAT_VERSION,
        "created_at" => Time.now.utc.iso8601,
        "generator" => "maglevcms-snapshots #{VERSION}",
        "maglev_version" => Maglev::VERSION,
        "rails_env" => Rails.env.to_s,
        "database_adapter" => ActiveRecord::Base.connection_db_config.adapter,
        "theme_id" => Maglev.local_themes&.first&.id,
        "site_name" => site&.name,
        "locales" => site&.locale_prefixes&.map(&:to_s)
      }
    end
  end
end
