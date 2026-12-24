module ProviderApp
  # What was loaded for deleting an account, by name: who deletes, who goes with them, their coming sessions, the place's
  # weekly times and the packages clients still use.
  class DeleteAccountDto
    # `held`: a client is booked in it or paying for it right now. `any_booking`: a booking points at it, even a cancelled one.
    Session = Data.define(:id, :coach_id, :rule_id, :branch_id, :kind, :starts_at, :ends_at, :booked_count, :held, :any_booking, :version) do
      def taken? = held || booked_count.positive?
      # Never booked by anyone, so it may be deleted rather than cancelled.
      def untouched? = !any_booking && booked_count.zero?
    end
    # A client booked in a session that goes with the place.
    Seat = Data.define(:client_id, :client_name, :email, :session, :branch_name)
    WeeklyTime = Data.define(:id, :coach_id, :published, :sport_id, :version)
    # `payment_id`: the paid payment that can still be flagged for a refund (nil when there is none). `sessions_left`: the client can
    # still book with it; false for one loaded only because a session of it is ahead (all booked, or a single session).
    # `share_id`: paid by a group payment (Node migration 0135), the person's share of it to flag instead.
    Package = Data.define(:id, :client_id, :sport_id, :ends_at, :sessions_left, :payment_id, :version, :payment_version, :share_id, :share_version)
    CatalogPackage = Data.define(:id, :sport_id, :version)
    # `sport_ids`: the coach's own (coach_sports).
    Coach = Data.define(:id, :sport_ids, :is_owner)
    # The first sessions shown when deleting is refused.
    SHOWN = 50

    # `place_sport_ids`: the place's own sports (provider_sports).
    attr_reader :now, :user, :provider, :members, :sessions, :seats, :weekly_times, :packages, :catalog, :coaching, :sport_file_keys, :document_paths,
                :place_sport_ids

    def initialize(loaded)
      @now, @user, @provider, @members = loaded.now, loaded.user, loaded.provider, loaded.members
      @versions = loaded.versions
      @sessions = loaded.sessions.map { session(_1) }.sort_by(&:starts_at)
      by_id = @sessions.index_by(&:id)
      @seats = loaded.seats.map { Seat.new(client_id: _1["client_id"], client_name: _1["client_name"], email: _1["email"], session: by_id.fetch(_1["slot_id"]), branch_name: _1["branch_name"]) }
      @weekly_times = loaded.rules.map { WeeklyTime.new(**_1.symbolize_keys.slice(:id, :coach_id, :published, :sport_id), version: version(_1["id"])) }
      @packages = loaded.packages.map { package(_1) }
      @catalog = loaded.catalog.map { CatalogPackage.new(id: _1["id"], sport_id: _1["sport_id"], version: version(_1["id"])) }
      @coaching = loaded.coaching.map { Coach.new(id: _1["id"], sport_ids: _1["sport_ids"], is_owner: _1["is_owner"]) }
      @sport_file_keys = loaded.sport_files.to_h { [ _1["id"], _1["file_key"] ] }
      @document_paths = loaded.documents.to_h { [ _1["id"], _1["file_path"] ] }
      @place_sport_ids = loaded.place_sports
    end

    def gym? = provider.kind == "gym"
    def academy? = provider.kind == "academy"
    # An owner (an academy's, or a private coach, who is their own owner) takes the whole place with them.
    def owner? = user.is_owner
    def deleted? = user.status != "active" || !user.deleted_at.nil?
    def owner_id = owner? ? user.id : coaching.find(&:is_owner)&.id

    def taken_sessions = sessions.select(&:taken?)
    def shown_taken = taken_sessions.first(SHOWN)
    def empty_sessions = sessions.reject(&:taken?)

    # The sport ids a package can be, as SessionSport.package_choices says (sports table design, rule 1): a private coach's one
    # sport; at an academy, what anyone who coaches here teaches, without +leaving+. In no set order.
    def package_sports(leaving: nil)
      return place_sport_ids unless academy?

      coaching.reject { _1.id == leaving }.flat_map(&:sport_ids).uniq
    end

    # The row's version when it was read (see DeleteAccountContext).
    def version(id) = @versions.fetch(id)

    private

    def session(row)
      Session.new(id: row["id"], coach_id: row["coach_id"], rule_id: row["rule_id"], branch_id: row["branch_id"], kind: row["kind"], version: version(row["id"]),
                  starts_at: Time.zone.parse(row["starts_at"]), ends_at: Time.zone.parse(row["ends_at"]), booked_count: row["booked_count"], held: row["held"], any_booking: row["any_booking"])
    end

    def package(row)
      payment = row["payment_id"]
      share = row["share_id"]
      Package.new(id: row["id"], client_id: row["client_id"], sport_id: row["sport_id"], ends_at: row["ends_at"] && Time.zone.parse(row["ends_at"]),
                  sessions_left: row["sessions_left"] == true, payment_id: payment, version: version(row["id"]), payment_version: payment && version(payment),
                  share_id: share, share_version: share && version(share))
    end
  end
end
