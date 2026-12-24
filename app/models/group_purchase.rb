# A group booking (Node migration 0135): one buyer booked 2-5 people into the same sessions. Read by Rails.
class GroupPurchase < ApplicationRecord
  belongs_to :buyer, class_name: "Client", foreign_key: :buyer_client_id
  belongs_to :provider_package, optional: true
  has_many :people, -> { order(:position) }, class_name: "GroupPurchasePerson", foreign_key: :group_purchase_id
end
