namespace :maglev_snapshots do
  run = lambda do |&block|
    require "maglev_snapshots/tasks"
    block.call
  rescue MaglevSnapshots::Error => e
    abort e.message
  end

  desc "Saves the Maglev site's content to a snapshot (FILE=path, default storage/maglev_snapshots/maglev-<time>.json; " \
       ".gz to compress; IMAGES=1 to add the image library, files included, as a .tar.gz)"
  task export: :environment do
    run.call { MaglevSnapshots::Tasks.export(file: ENV["FILE"], images: ENV["IMAGES"] == "1") }
  end

  desc "Shows what a snapshot holds and whether this app can import it (FILE=path)"
  task check: :environment do
    run.call { exit(1) unless MaglevSnapshots::Tasks.check(file: ENV["FILE"]) }
  end

  desc "Replaces the Maglev site's content with a snapshot's (FILE=path [REWRITE='old=>new,...'] [FORCE=1] [BACKUP=0]; CONFIRM=1 in production)"
  task import: :environment do
    run.call do
      MaglevSnapshots::Tasks.import(
        file: ENV["FILE"],
        rewrite: MaglevSnapshots::Tasks.parse_rewrite(ENV["REWRITE"]),
        force: ENV["FORCE"] == "1",
        backup: ENV.key?("BACKUP") ? ENV["BACKUP"] != "0" : MaglevSnapshots.config.backup_before_import,
        confirmed: ENV["CONFIRM"] == "1"
      )
    end
  end

  desc "Lists the snapshots in storage/maglev_snapshots (config.directory)"
  task list: :environment do
    run.call { MaglevSnapshots::Tasks.list }
  end
end
