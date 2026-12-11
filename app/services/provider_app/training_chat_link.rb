module ProviderApp
  # The "link line" of a client in the staff chat list: how they are tied to this provider.
  #  - package: an active session package (left / total sessions, bookingType group|private), plus the next session;
  #    also used for a client whose package already ended (counts from that package).
  #  - single:  no package, their next/last booked session was paid as a single session.
  #  - session: booked sessions left over from a package that is no longer active (or none at all).
  module TrainingChatLink
    def self.build(provider, client_ids, now, coach_id: nil)
      subs = Subscription.where(partner_type: "training", provider_id: provider.id, client_id: client_ids, status: %w[active ended])
                         .where.not(provider_package_id: nil).order(:ends_at).to_a.group_by(&:client_id)
      packages = ProviderPackage.where(id: subs.values.flatten.map(&:provider_package_id)).index_by(&:id)
      bookings = ProviderApp::TrainingChat.live_bookings(provider).where(client_id: client_ids)
                   .includes(:slot).to_a.group_by(&:client_id)
      single_sub_ids = Subscription.where(id: bookings.values.flatten.map(&:subscription_id), provider_package_id: nil).pluck(:id).to_set

      client_ids.to_h do |id|
        mine = bookings[id] || []
        upcoming = mine.select { |b| b.slot.starts_at > now }.min_by { |b| b.slot.starts_at }
        # An academy coach sees their own next session with the client, not the academy's.
        upcoming = mine.select { |b| b.slot.starts_at > now && b.slot.coach_id == coach_id }.min_by { |b| b.slot.starts_at } if coach_id
        pkgs = subs[id] || []
        active = pkgs.select { |s| s.status == "active" && s.ends_at > now }.last
        [ id, link_for(active, pkgs.last, upcoming, mine, packages, single_sub_ids) ]
      end
    end

    def self.link_for(active, latest, upcoming, mine, packages, single_sub_ids)
      next_at = upcoming&.slot&.starts_at&.iso8601
      if active
        package_link(active, packages, next_at)
      elsif (booking = upcoming || mine.max_by { |b| b.slot.starts_at })
        kind = single_sub_ids.include?(booking.subscription_id) ? "single" : "session"
        { kind: kind, bookingType: booking.slot.kind, left: nil, total: nil, nextSessionAt: next_at }
      elsif latest
        package_link(latest, packages, nil)
      else
        { kind: "session", bookingType: nil, left: nil, total: nil, nextSessionAt: nil }
      end
    end
    private_class_method :link_for

    def self.package_link(sub, packages, next_at)
      total = sub.sessions_total
      { kind: "package", bookingType: packages[sub.provider_package_id]&.booking_type,
        left: total && [ total - sub.sessions_used, 0 ].max, total: total, nextSessionAt: next_at }
    end
    private_class_method :package_link
  end
end
