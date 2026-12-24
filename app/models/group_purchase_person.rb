# One person of a group booking (Node migration 0135). Read by the admin; Rails writes only the refund flag of a share.
class GroupPurchasePerson < ApplicationRecord
  self.table_name = "group_purchase_people"
  belongs_to :subscription, optional: true
end
