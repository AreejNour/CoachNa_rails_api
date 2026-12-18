require "support/trips"

# An academy with an owner and two coaches, sessions and bookings, for the sessions list.
module SessionListData
  include Trips

  def make_academy
    @academy = Provider.create!(name: "Swim Academy", kind: "academy", status: "approved", sports: %w[swimming])
    @branch, @zayed = %w[Main Zayed].map { Branch.create!(provider: @academy, name: _1, status: "active") }
    @owner, @sara, @omar = %w[Owner Sara Omar].map.with_index do |name, i|
      GymUser.create!(provider: @academy, name: name, phone: "+20101236000#{i}", password_hash: "x", is_owner: i.zero?, status: "active")
    end
  end

  def session(coach: nil, at: 1.day.from_now, **attrs)
    SessionSlot.create!({ provider: @academy, branch: @branch, coach_id: coach&.id, kind: "private", starts_at: at, ends_at: at + 1.hour, capacity: 4 }.merge(attrs))
  end

  def book(slot, name: "Nour Ali", status: "booked", **attrs)
    client = Client.create!(phone: format("+2010999%05d", @client_number = @client_number.to_i + 1), password_hash: "x", full_name: name)
    Booking.create!(client: client, slot: slot, provider: slot.provider, subscription_id: SecureRandom.uuid, party_size: 1, status: status, **attrs)
  end

  def leave(booking, by: "client", **attrs) = booking.tap { _1.update!(status: "cancelled", cancelled_by: by, cancelled_at: Time.current, **attrs) }

  def ask_new_time(booking, created_at:, status:)
    SessionReplacementRequest.create!(booking: booking, provider: booking.provider, client: booking.client, requested_by_type: "client", requested_by_id: booking.client_id,
                                      starts_at: 3.days.from_now, ends_at: 3.days.from_now + 1.hour, status: status, early: true, cancel_kind: "client", created_at: created_at)
  end

  def load_list(provider: @academy, window: 7.days.ago..60.days.from_now, **) = ProviderApp::SessionListContext.load(provider_id: provider.id, window: window, **)
  def listed(**) = load_list(**).sessions.map(&:id)
end
