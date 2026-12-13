module ProviderApp
  # Who a booking is for, as the provider sees them: the client, or the child the client booked for.
  module Attendee
    module_function

    def first_name(booking)
      (booking.child&.first_name || booking.client.full_name.to_s.split.first).to_s
    end

    # What the coach needs to keep a child safe, and whose child it is. nil for an adult. A question the
    # parent has not answered stays nil ("not told"), which is not the same as [] ("none").
    def child_json(booking)
      child = booking.child
      return nil unless child

      { firstName: child.first_name, age: child.age, gender: child.gender,
        parentFirstName: booking.client.full_name.to_s.split.first || "",
        allergies: child.allergies, healthConditions: child.health_conditions, note: child.coach_note,
        peopleOfDetermination: child.people_of_determination }
    end
  end
end
