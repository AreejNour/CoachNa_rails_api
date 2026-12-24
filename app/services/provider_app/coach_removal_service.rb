module ProviderApp
  # Removing an academy coach, decided from what RemoveCoachContext read: no query. The same steps, in the same order, as
  # AcademyCoaches.remove! did with SlotGenerator.stop!/retire! and SessionSport.changing!/follow!, worked out on the rows in
  # memory: each of the coach's weekly times in id order, then the coach's sessions left, then the sport check, then the sports
  # every coach's weekly times, empty sessions and the catalog packages follow.
  class CoachRemovalService
    # Rows to save, each with the `version` it was read at. `sessions` and `times` carry only what changes.
    Plan = Data.define(:now, :place, :coach, :deleted_sessions, :changed_sessions, :changed_times, :changed_packages, :loaded_session_ids, :coach_time_ids)

    SESSION_FACTS = %w[status cancelled_at closed_at rule_id sport_id].freeze

    def initialize(loaded)
      @l = loaded
      @now = loaded.now
      @leaver = loaded.coach["id"]
    end

    # Open sessions ahead of the coach that somebody has booked or is paying for (AcademyCoaches.booked_upcoming_slots).
    def booked_ahead = @l.sessions.count { _1["coach_id"] == @leaver && _1["status"] == "open" && _1["starts_at"] > @now && _1["held_booking"] }

    def plan
      @sessions = @l.sessions.to_h { [ _1["id"], _1.dup ] }
      @times = @l.times.to_h { [ _1["id"], _1.dup ] }
      @packages = @l.packages.to_h { [ _1["id"], _1.dup ] }
      @times.values.select { _1["coach_id"] == @leaver }.sort_by { _1["id"] }.each { stop(_1) }
      clear_left
      sport_in_use!
      follow_sports
      changes
    end

    private

    # SlotGenerator.stop!(keep_moved: true) for one weekly time: its empty unmoved sessions go, it stops publishing, and what is
    # left of it retires, moved sessions aside.
    def stop(time)
      @sessions.delete_if { |_, s| s["rule_id"] == time["id"] && open?(s) && !s["any_booking"] && s["booked_count"].zero? && !moved?(s) }
      time["published"] = false
      return if gym?

      retire(@sessions.values.select { _1["rule_id"] == time["id"] && open?(_1) && !moved?(_1) })
    end

    # What AcademyCoaches.stop_future_sessions does with the coach's open sessions left: dates of a colleague's weekly time they
    # were given are cancelled, never-booked empty ones go, and the rest retire.
    def clear_left
      published = @times.values.select { _1["published"] }.to_set { _1["id"] }
      left.each { change(_1, "status" => "cancelled", "cancelled_at" => @now) if _1["booked_count"].zero? && published.include?(_1["rule_id"]) && !held?(_1) }
      left.each { @sessions.delete(_1["id"]) if !_1["any_booking"] && _1["booked_count"].zero? }
      retire(left) unless gym?
    end

    def left = @sessions.values.select { _1["coach_id"] == @leaver && open?(_1) }

    # SlotGenerator.retire!: held ones take nobody new; empty ones are cancelled and leave their weekly time.
    def retire(sessions)
      sessions.each do |s|
        if held?(s) then change(s, "closed_at" => @now) if s["closed_at"].nil?
        else change(s, "status" => "cancelled", "cancelled_at" => @now, "rule_id" => nil)
        end
      end
    end

    # SessionSport.changing!: refused when packages clients still use would be left with a sport nobody here teaches. The
    # coach's own sessions don't count, and nobody else's sports change, so sessions never do.
    def sport_in_use!
      before = package_choices(@l.members)
      after = package_choices(members_after)
      packages = @l.live_sports.count { !after.include?(_1) } - @l.live_sports.count { !before.include?(_1) }
      raise ApiError.new(409, "sport in use", sessions: 0, packages: packages) if packages.positive?
    end

    # SessionSport.follow!: each coach's weekly times and empty sessions keep a sport they still teach, else take the first
    # one left by position; catalog packages of a sport nobody here teaches any more are hidden (owner, 2026-12-23).
    def follow_sports
      members = members_after
      (@times.values.map { _1["coach_id"] } | @sessions.values.map { _1["coach_id"] }).each do |coach_id|
        taught = choices(members, coach_id)
        retag(@times.values.select { _1["coach_id"] == coach_id }, taught)
        retag(@sessions.values.select { _1["coach_id"] == coach_id && _1["booked_count"].zero? }, taught)
      end
      taught = package_choices(members)
      @packages.values.each { change(_1, "archived_at" => @now) unless taught.include?(_1["sport_id"]) }
    end

    # Nothing left (the coach removed teaches nothing any more): unchanged.
    def retag(rows, taught)
      return if taught.empty?

      rows.each { change(_1, "sport_id" => taught.first) unless taught.include?(_1["sport_id"]) }
    end

    # The coach is removed and teaches nothing any more.
    def members_after = @l.members.map { _1["id"] == @leaver ? _1.merge("status" => "removed", "sports" => []) : _1 }

    # SessionSport.choices at an academy: the member's sports; for a session with no coach (A4: nobody yet), what anyone coaching teaches.
    def choices(members, coach_id)
      return [] unless academy?
      return package_choices(members) if coach_id.nil?

      member = members.find { _1["id"] == coach_id }
      member ? member["sports"] : []
    end

    # SessionSport.package_choices at an academy: what anyone who coaches here teaches, in the sports' order.
    def package_choices(members)
      return [] unless academy?

      members.select { _1["coaches"] && _1["status"] != "removed" }.flat_map { _1["sports"] }.uniq.sort_by { @l.sport_order.fetch(_1) }
    end

    def change(row, facts) = row.merge!(facts)
    def open?(session) = session["status"] == "open"
    def moved?(session) = !!(session["rescheduled_at"] || session["coach_changed_at"])
    def held?(session) = session["booked_count"].positive? || session["held_booking"]
    def gym? = @l.place[:kind] == "gym"
    def academy? = @l.place[:kind] == "academy"

    def changes
      before = @l.sessions.index_by { _1["id"] }
      Plan.new(now: @now, place: @l.place, coach: @l.coach,
               deleted_sessions: before.except(*@sessions.keys).values,
               changed_sessions: @sessions.values.reject { |s| SESSION_FACTS.all? { s[_1] == before.fetch(s["id"])[_1] } },
               changed_times: @times.values.reject { |t| t == @l.times.find { _1["id"] == t["id"] } },
               changed_packages: @packages.values.reject { |p| p == @l.packages.find { _1["id"] == p["id"] } },
               loaded_session_ids: before.keys, coach_time_ids: @l.times.select { _1["coach_id"] == @leaver }.pluck("id"))
    end
  end
end
