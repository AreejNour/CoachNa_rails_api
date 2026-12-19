require "test_helper"
require "support/session_list"

# Which sessions have a booking: the same answers as asking about all bookings at once, without reading them all.
class SessionSlotBookingsTest < ActiveSupport::TestCase
  include SessionListData

  setup do
    make_academy
    @all = %w[booked pending_payment cancelled].map { |status| session.tap { book(_1, status: status) } } + [ session, session(booked_count: 1) ]
    book(@all.first, name: "Second", status: "cancelled")
  end

  def ids(scope) = scope.where(provider_id: @academy.id).pluck(:id).sort

  test "held, with a booking, ever and never booked" do
    booked, paying, cancelled, empty, counted = @all.map(&:id)
    assert_equal [ booked, paying, counted ].sort, ids(SessionSlot.held)
    assert_equal [ booked ], ids(SessionSlot.with_booking("booked"))
    assert_equal [ booked, paying ].sort, ids(SessionSlot.with_booking("booked", "pending_payment"))
    assert_equal [ booked, paying, cancelled ].sort, ids(SessionSlot.ever_booked)
    assert_equal [ empty, counted ].sort, ids(SessionSlot.never_booked)
  end

  test "no table is read in full" do
    make_others
    mine = SessionSlot.where(provider_id: @academy.id)
    assert_empty full_scans { [ mine.held, mine.with_booking("booked"), mine.ever_booked, mine.never_booked ].each(&:to_a) }
    assert_empty full_scans { mine.never_booked.delete_all }
    assert_includes full_scans { mine.where.not(id: Booking.select(:slot_id)).to_a }, "bookings" # the old way, so the check works
  end
end
