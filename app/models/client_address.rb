# A patient's saved delivery address. The `client_addresses` table is owned by the Node API; the admin
# panel only reads it. Deleted addresses keep their row with `deleted_at` set.
class ClientAddress < ApplicationRecord
  belongs_to :client

  scope :kept, -> { where(deleted_at: nil) }

  # "Nasr City, 10 Abbas St, bldg 5, floor 3, apt 12" — only the parts that are filled in.
  def one_line
    [
      area.presence,
      street.presence,
      (building.present? ? "bldg #{building}" : nil),
      (floor.present? ? "floor #{floor}" : nil),
      (apartment.present? ? "apt #{apartment}" : nil)
    ].compact.join(", ").presence || "—"
  end

  def map_url
    "https://www.google.com/maps?q=#{latitude},#{longitude}"
  end
end
