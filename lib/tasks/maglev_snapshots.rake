namespace :maglev_snapshots do
  run = lambda do |&block|
    require "maglev_snapshots/tasks"
    block.call
  rescue MaglevSnapshots::Error => e
    abort e.message
  end

  desc "Saves the Maglev site's content as a snapshot, kept with the others (config.store), or to FILE=path " \
       "(.gz to compress); IMAGES=1 to add the image library, files included, as a .tar.gz"
  task export: :environment do
    run.call { MaglevSnapshots::Tasks.export(file: ENV["FILE"], images: ENV["IMAGES"] == "1") }
  end

  desc "Shows what a snapshot holds and whether this app can import it (NAME=kept snapshot, or FILE=path)"
  task check: :environment do
    run.call { exit(1) unless MaglevSnapshots::Tasks.check(file: ENV["FILE"], name: ENV["NAME"]) }
  end

  desc "Replaces the Maglev site's content with a snapshot's (NAME=kept snapshot or FILE=path [REWRITE='old=>new,...'] [FORCE=1] [BACKUP=0]; CONFIRM=1 in production)"
  task import: :environment do
    run.call do
      MaglevSnapshots::Tasks.import(
        file: ENV["FILE"],
        name: ENV["NAME"],
        rewrite: MaglevSnapshots::Tasks.parse_rewrite(ENV["REWRITE"]),
        force: ENV["FORCE"] == "1",
        backup: ENV.key?("BACKUP") ? ENV["BACKUP"] != "0" : MaglevSnapshots.config.backup_before_import,
        confirmed: ENV["CONFIRM"] == "1"
      )
    end
  end

  desc "Lists the kept snapshots (in storage/maglev_snapshots, or Active Storage: config.store)"
  task list: :environment do
    run.call { MaglevSnapshots::Tasks.list }
  end
end
