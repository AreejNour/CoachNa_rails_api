# The sports of a place (`provider_sports`) or of an academy coach (`coach_sports`), for Provider and GymUser.
# Keys and ids come in the sports' position order. With the link rows and their sports preloaded
# (`includes(coach_sports: :sport)`) they are read from memory; otherwise one query.
module HasSports
  extend ActiveSupport::Concern

  class_methods do
    # `link`: the has_many of the join rows; `owner_key`: their column pointing back here.
    def has_sports(link, owner_key)
      has_many link # the database deletes them with their owner (ON DELETE CASCADE)
      define_method(:sports_link) { link }
      define_method(:sports_owner_key) { owner_key }
      private :sports_link, :sports_owner_key
    end
  end

  def sport_ids = linked_sports(:id)
  def sport_keys = linked_sports(:key)
  # "Swimming", "Padel": the English names, for the admin panel.
  def sport_names = linked_sports(:name_en)

  # Replaces the sports with these ids (no NULLs, no duplicates): one delete of the sports no longer in the list and one insert of the
  # new ones (rows still in the list stay as they are, with provider_sports' saved documents mark: A3), and the owner's row is touched,
  # so a save that compares its version (xmin) sees the change, as it did when sports were a column of that row
  # (SessionChangeWriter's last look at the new coach). Touching the owner's row: approved 2026-12-22.
  def sport_ids=(ids)
    raise ArgumentError, "save the record first" unless persisted?

    rows = association(sports_link)
    now = Time.current
    transaction do
      rows.klass.where(sports_owner_key => id).where.not(sport_id: ids).delete_all
      rows.klass.insert_all(ids.uniq.map { |sport_id| { sports_owner_key => id, sport_id: sport_id, created_at: now } }, unique_by: [ sports_owner_key, :sport_id ]) if ids.any?
      touch(time: now)
    end
    rows.reset
  end

  private

  def linked_sports(column)
    rows = association(sports_link)
    if rows.loaded? && rows.target.all? { |row| row.association(:sport).loaded? }
      rows.target.map(&:sport).sort_by(&:position).map(&column)
    else
      Sport.where(id: rows.klass.where(sports_owner_key => id).select(:sport_id)).ordered.pluck(column)
    end
  end
end
