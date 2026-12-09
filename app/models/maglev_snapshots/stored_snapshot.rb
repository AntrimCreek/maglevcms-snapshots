module MaglevSnapshots
  # A snapshot kept in Active Storage (config.store = :active_storage): the row gives it its
  # name, so the snapshots can be listed (Active Storage services can't list their files) and
  # its file is never an unattached blob, which apps may purge.
  class StoredSnapshot < ActiveRecord::Base
    self.table_name = "maglev_snapshots"

    # Attached as an uploaded blob, on config.service (see ActiveStorageStore#create)
    has_one_attached :file, dependent: false

    validates :name, presence: true, uniqueness: true

    # Deletes the row and its file (now, not in a job: the file is the snapshot)
    def destroy_with_file
      transaction do
        destroy!
        file.purge if file.attached?
      end
    end
  end
end
