module Admin
  # An admin marks (or changes) a client's attendance at a session that has started. The client's own mark
  # is replaced; the booking is flagged so the client can no longer change it. No notification is sent.
  module AttendanceMark
    VALUES = %w[attended missed].freeze

    def self.call(slot:, booking:, attendance:)
      raise ApiError.new(400, "invalid attendance") unless VALUES.include?(attendance)

      Booking.transaction do
        slot.lock!
        booking.lock!
        raise ApiError.new(409, "session not started") if slot.starts_at > Time.current
        raise ApiError.new(409, "session cancelled") if slot.status == "cancelled"
        raise ApiError.new(409, "booking not booked") unless booking.slot_id == slot.id && booking.status == "booked"

        booking.update!(attendance: attendance, attendance_marked_at: Time.current, attendance_marked_by_admin: true)
      end
      booking
    end
  end
end
