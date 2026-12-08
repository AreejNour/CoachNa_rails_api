class Document < ApplicationRecord
  KINDS = %w[id_front id_back certification].freeze
  belongs_to :provider
  validates :kind, inclusion: { in: KINDS }
end
