# A file sent for a sport document (table from Node migration 0111). For one document and sender at most one approved and one
# open (waiting or rejected) file: a new one waits beside the approved one until it is checked.
class SportDocumentFile < ApplicationRecord
  belongs_to :sport_document
  belongs_to :provider
  # Nobody: the academy's or private coach's own.
  belongs_to :gym_user, optional: true

  def pdf? = file_mime == "application/pdf"
end
