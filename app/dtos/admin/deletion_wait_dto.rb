module Admin
  # A private coach or academy owner asked to delete their account, which waits for clients (DeletionDateService): the day it
  # goes and who it waits for, for the provider page. `names`: client id => name; `left`: package id => sessions left.
  class DeletionWaitDto
    # `sessions_left`: nil for a client who only holds a booked session; `until_on`: their package's last day, or that session's.
    Row = Data.define(:client_id, :name, :sessions_left, :until_on)

    attr_reader :date, :rows

    def initialize(plan, seats:, names:, left:)
      @date = plan.date && day(plan.date)
      packages = plan.waiting.map { Row.new(client_id: _1.client_id, name: names[_1.client_id], sessions_left: left[_1.id], until_on: day(_1.ends_at)) }
      booked = seats.reject { |seat| packages.any? { _1.client_id == seat.client_id } }.uniq(&:client_id)
                    .map { Row.new(client_id: _1.client_id, name: names[_1.client_id], sessions_left: nil, until_on: day(_1.session.ends_at)) }
      @rows = (packages + booked).sort_by(&:until_on)
    end

    def clients = rows.map(&:client_id).uniq.size

    private

    def day(time) = time.in_time_zone(ProviderApp::ScheduleTime::ZONE).to_date
  end
end
