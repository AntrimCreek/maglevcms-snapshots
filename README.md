# maglevcms-snapshots

Back up and restore the content of a [Maglev CMS](https://www.maglev.dev) site, short of a full
database dump: the site, its pages and their paths, and the published sections, drafts included.
Handy for a staging copy of production, or a safety net before a big edit.

A snapshot is one JSON file (gzipped if its name ends in `.gz`). Asked to, it also takes the
image library, files included: it's then a `.tar.gz` archive (see [Images](#images)).

## Installation

```ruby
gem "maglevcms-snapshots"
```

No migration: snapshots are files, in `storage/maglev_snapshots` by default.

## Usage

```sh
# Save the content (FILE is optional: storage/maglev_snapshots/maglev-<time>.json by default)
bin/rails maglev_snapshots:export FILE=prod.json.gz

# ...with the images (a .tar.gz)
bin/rails maglev_snapshots:export IMAGES=1 FILE=prod.tar.gz

# What's in a snapshot, and can this app import it?
bin/rails maglev_snapshots:check FILE=prod.json.gz

# Replace this app's content with the snapshot's
bin/rails maglev_snapshots:import FILE=prod.json.gz REWRITE="https://www.example.com=>https://staging.example.com"

bin/rails maglev_snapshots:list
```

An import **replaces** the content: Maglev's tables are emptied and refilled with the snapshot's
rows, ids included (so links between pages keep working), in one transaction. Before that it:

- refuses a snapshot whose content uses sections the theme doesn't have (`FORCE=1` to import anyway),
  and warns about another theme, another Maglev version or columns this app doesn't have
- saves the current content to `storage/maglev_snapshots/pre-import-<time>.json` (`BACKUP=0` to skip),
  keeping the last 10 of these backups (`config.keep_backups`)
- in production, asks for `CONFIRM=1`

`REWRITE="old=>new,old2=>new2"` replaces text in every string of the content, e.g. the production
host in absolute link URLs.

### Images

Image settings point at Maglev's image library by id (`/maglev/assets/12-hero.jpg`), so content
restored without its images shows whatever image has that id on the other site, if any. A
snapshot saved with `IMAGES=1` (or **Save with images** in the editor) brings the library along:

- the `maglev_assets` rows, and each file, streamed into a `.tar.gz` (`snapshot.json` first, then
  `files/...`; plain `tar` opens it)
- on import, each file is uploaded to this app's Active Storage service (or reused, if a file with
  the same checksum is already there), then the restored images are attached to them, with their
  ids, so the pages' image URLs work. A missing or damaged file stops the import before anything
  changes
- files are never deleted: the ones the import detaches stay in storage, unattached
  (`ActiveStorage::Blob.unattached` finds them)
- the automatic backup before such an import takes the images too

A snapshot without images leaves the site's image library as it is. Images need Maglev's Active
Storage uploader (`config.uploader = :active_storage`, the default).

### In the editor

A **Snapshots** link in the Maglev editor's sidebar lists the snapshots in the snapshots directory,
whoever made them (the editor, the rake tasks, or an import's automatic backup). From there editors:

- **save** a snapshot of the content as it is now, with or without images, **download** or **delete** one
- **upload** a snapshot file (`config.max_upload_size`, 50 MB by default: big image libraries are
  a job for the rake tasks). Nothing changes yet: the editor goes on to the restore preview
- **restore** one: the preview shows where the snapshot comes from, its row counts next to the
  site's, and any warnings or problems, with an optional "replace text" pair (`REWRITE`). Restoring
  needs a confirmation tick, and always saves the current content first

The screens use Maglev's editor authentication (`Maglev.config.is_authenticated`). To leave
restoring to the rake task, keep the rest:

```ruby
MaglevSnapshots.configure { |config| config.restore_from_editor = false }
```

The snapshots directory must be shared by the app's servers and survive deploys (a Kamal volume
for `storage/`, for instance) for the list to be useful.

### A staging copy of production

```sh
# on production
bin/rails maglev_snapshots:export IMAGES=1 FILE=tmp/prod.tar.gz
# copy tmp/prod.tar.gz over to staging, then on staging
bin/rails maglev_snapshots:import FILE=tmp/prod.tar.gz CONFIRM=1 REWRITE="https://www.example.com=>https://staging.example.com"
```

### From Ruby

```ruby
MaglevSnapshots.export.write("site.json")
MaglevSnapshots.export(images: true).write("site.tar.gz")

snapshot = MaglevSnapshots::Snapshot.read("site.json")
importer = MaglevSnapshots::Importer.new(snapshot, rewrite: { "https://www.example.com" => "https://staging.example.com" })
importer.problems # => [] when it fits this app
importer.warnings
importer.call     # => Result with counts, warnings and backup_path
```

## Configuration

```ruby
# config/initializers/maglev_snapshots.rb
MaglevSnapshots.configure do |config|
  config.directory = Rails.root.join("storage", "maglev_snapshots")
  config.backup_before_import = true # rake and Ruby imports; the editor always backs up
  config.restore_from_editor = true
  config.max_upload_size = 50.megabytes
  config.keep_backups = 10 # automatic pre-import backups; nil keeps them all
end
```

### Plugins' tables

Other gems (or the app) add their own tables to snapshots. Models are listed in insert order and
constantized on use:

```ruby
# in an initializer (so it runs whatever order the gems load in)
MaglevSnapshots.register(:redirects, models: %w[MaglevRedirects::Redirect],
                                     after_import: -> { MaglevRedirects::Redirect.clear_cache }) if defined?(MaglevSnapshots)
```

An import restores each component the snapshot has, and leaves the others alone. It writes the
rows directly, skipping the models' callbacks, so `after_import` (called once the import is
committed) is the place to clear a cache.

A component whose models have an Active Storage `has_one_attached` passes its name as
`attachment: :file`: like the image library, it's then only saved with images, files included.

[maglevcms-redirects](https://github.com/AntrimCreek/maglevcms-redirects) registers its redirects
this way (not its 404 log).

## Development

```sh
bin/rails test
DATABASE_URL=postgres:///maglev_snapshots_test bin/rails test   # on PostgreSQL
bin/rubocop
```

## License

MIT
