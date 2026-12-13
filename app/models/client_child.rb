# The `client_children` table is owned by the Node API: a parent's children, who have no login. Rails reads it
# to show who a session is for and to check the provider's ages. Left writable so tests can create rows.
class ClientChild < ApplicationRecord
  belongs_to :client

  def self.today = Time.current.in_time_zone("Africa/Cairo").to_date

  def age(today = self.class.today)
    had_birthday = [ today.month, today.day ] <=> [ date_of_birth.month, date_of_birth.day ]
    today.year - date_of_birth.year - (had_birthday.negative? ? 1 : 0)
  end
end
