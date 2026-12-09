module MaglevSnapshots
  # What the rake tasks do, apart from reading ENV, so it can be tested and scripted
  module Tasks
    extend self

    # Keeps the snapshot with the others (config.store) and returns its SnapshotFile, or, given
    # a file, writes it there and returns the path
    def export(file: nil, images: false, io: $stdout)
      snapshot = MaglevSnapshots.export(images:)
      if file.present?
        saved = snapshot.write(file)
        io.puts "Wrote #{saved}"
      else
        saved = SnapshotFile.save(snapshot, "maglev")
        io.puts "Saved #{saved.name} to #{SnapshotFile.location}"
      end
      print_counts(snapshot, io)
      saved
    end

    # file: a path, or name: a kept snapshot's name (see list)
    def check(file: nil, name: nil, io: $stdout)
      snapshot = read_snapshot(file:, name:)
      importer = Importer.new(snapshot)
      describe(snapshot, io)
      report(importer, io)
      importer.problems.empty?
    end

    def import(file: nil, name: nil, rewrite: {}, force: false, backup: MaglevSnapshots.config.backup_before_import,
               confirmed: false, require_confirmation: Rails.env.production?, io: $stdout)
      snapshot = read_snapshot(file:, name:)
      importer = Importer.new(snapshot, rewrite:, force:, backup:)
      describe(snapshot, io)
      report(importer, io)
      if require_confirmation && !confirmed
        raise Error, "This replaces the #{Rails.env} site's content. Run again with CONFIRM=1 to go ahead."
      end

      result = importer.call
      io.puts "Saved the previous content as #{result.backup.name} (#{SnapshotFile.location})" if result.backup
      io.puts "Imported:"
      print_counts(result.counts, io)
      io.puts "  #{files_line(snapshot)}" if snapshot.files?
      result
    end

    # Newest first
    def list(io: $stdout)
      files = SnapshotFile.all
      io.puts "No snapshots in #{SnapshotFile.location}" if files.empty?
      files.each do |file|
        io.puts format("%-60s %10s  %s", file.name, file.human_size, file.mtime.utc.strftime("%Y-%m-%d %H:%M UTC"))
      end
      files
    end

    # "a=>b,c=>d" to { "a" => "b", "c" => "d" }
    def parse_rewrite(value)
      value.to_s.split(",").to_h do |pair|
        from, to = pair.split("=>", 2).map(&:strip)
        raise Error, "REWRITE pairs look like old=>new, got #{pair.inspect}" if from.blank? || to.nil?

        [ from, to ]
      end
    end

    private

    def read_snapshot(file:, name:)
      if file.present? && name.present?
        raise Error, "Give FILE or NAME, not both"
      elsif name.present?
        stored = SnapshotFile.find(name)
        stored.snapshot || raise(InvalidSnapshot, stored.error)
      elsif file.present?
        raise Error, "No such file: #{file}" unless File.file?(file)

        Snapshot.read(file)
      else
        raise Error, "Give the snapshot: NAME=<a name from maglev_snapshots:list> or FILE=path/to/snapshot.json"
      end
    rescue ActiveRecord::RecordNotFound
      raise Error, "No snapshot named #{name.inspect} in #{SnapshotFile.location} (see bin/rails maglev_snapshots:list)"
    end

    def describe(snapshot, io)
      manifest = snapshot.manifest
      io.puts "Snapshot made #{manifest['created_at']} by #{manifest['generator']}"
      io.puts "  from: #{manifest['rails_env']} (#{manifest['database_adapter']}), Maglev #{manifest['maglev_version']}, " \
              "theme #{manifest['theme_id']}"
      io.puts "  site: #{manifest['site_name']} (#{Array(manifest['locales']).join(', ')})"
      print_counts(snapshot, io)
    end

    def report(importer, io)
      importer.warnings.each { |warning| io.puts "Warning: #{warning}" }
      importer.problems.each { |problem| io.puts "Problem: #{problem}" }
    end

    # counts: a snapshot (whose files are listed too), or a counts hash
    def print_counts(counts, io)
      snapshot = counts if counts.is_a?(Snapshot)
      (snapshot&.counts || counts).each do |component, tables|
        io.puts "  #{component}: " + tables.map { |table, count| "#{count} #{table}" }.join(", ")
      end
      io.puts "  #{files_line(snapshot)}" if snapshot&.files?
    end

    def files_line(snapshot)
      "files: #{snapshot.files.size} (#{SnapshotFile.human_size(snapshot.files_size)})"
    end
  end
end
