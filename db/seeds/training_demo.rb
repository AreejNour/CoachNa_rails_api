# Demo academies and private coaches for local testing: approved, bookable, in varied sports, areas
# and audiences. Idempotent: a provider whose owner phone already exists is skipped, so running it
# again adds nothing. Every member (owner and academy coach) signs in to the coach app with
# PASSWORD. Run with: bin/rails seed:training_demo
module TrainingDemoSeed
  PASSWORD   = "Coach@123".freeze
  COMMISSION = 15

  # Rough centre of each area, so the client app's map pins land in the right place.
  COORDS = {
    "maadi" => [29.9602, 31.2569], "nasr_city" => [30.0566, 31.3301], "heliopolis" => [30.0911, 31.3225],
    "new_cairo" => [30.0074, 31.4913], "zamalek" => [30.0609, 31.2197], "rehab" => [30.0590, 31.4930],
    "sheikh_zayed" => [30.0400, 30.9830], "october" => [29.9726, 30.9435], "mohandessin" => [30.0561, 31.2001],
    "dokki" => [30.0384, 31.2123], "madinaty" => [30.1070, 31.6390]
  }.freeze

  GOVERNORATE = Hash.new("cairo").merge(
    "sheikh_zayed" => "giza", "october" => "giza", "mohandessin" => "giza", "dokki" => "giza"
  ).freeze

  # Weekdays: 0 = Sunday ... 6 = Saturday (Ruby wday, as AvailabilityRule stores them).
  PROVIDERS = [
    # ── Academies ──────────────────────────────────────────────────────────────
    {
      kind: "academy", name: "Nile Swim Academy", phone: "+201200000101", sports: %w[swimming],
      audience: "mixed", determination: false, owner_coaches: true,
      branches: [
        { name: "Maadi Pool", area: "maadi", minutes: 60, description: "Heated 25 m indoor pool, changing rooms and parking." },
        { name: "Sheikh Zayed Pool", area: "sheikh_zayed", minutes: 60, description: "Outdoor Olympic pool with a shaded kids' area." }
      ],
      coaches: [
        { name: "Hana Samir", phone: "+201200000102", branches: [0] },
        { name: "Tarek Nabil", phone: "+201200000103", branches: [0, 1] }
      ],
      packages: [
        { name: "Group swim - 8 sessions", days: 30, egp: 1200, sessions: 8, type: "group" },
        { name: "Private swim - 4 sessions", days: 30, egp: 1600, sessions: 4, type: "private", party: 1 },
        { name: "Family private - 8 sessions (up to 3)", days: 45, egp: 4200, sessions: 8, type: "private", party: 3 }
      ],
      rules: [
        { branch: 0, coach: 0, kind: "group", days: [0, 2, 4], start: "17:00", capacity: 10, audience: "kids" },
        { branch: 0, coach: 1, kind: "group", days: [1, 3], start: "19:00", capacity: 8, audience: "women" },
        { branch: 1, coach: 1, kind: "group", days: [5, 6], start: "10:00", capacity: 12, audience: "mixed" },
        { branch: 0, coach: nil, kind: "private", days: [0, 2, 4], start: "08:00" },
        { branch: 1, coach: nil, kind: "private", days: [6], start: "12:00" }
      ]
    },
    {
      kind: "academy", name: "Cairo Stars Football Academy", phone: "+201200000111", sports: %w[football],
      audience: "kids", determination: false, owner_coaches: false,
      branches: [
        { name: "Nasr City Field", area: "nasr_city", minutes: 90, description: "Two 5-a-side turf pitches, floodlit." },
        { name: "New Cairo Field", area: "new_cairo", minutes: 90, description: "Full-size grass pitch next to the sports club." }
      ],
      coaches: [
        { name: "Mahmoud Fathy", phone: "+201200000112", branches: [0] },
        { name: "Ahmed Reda", phone: "+201200000113", branches: [1] },
        { name: "Hossam Gamal", phone: "+201200000114", branches: [0, 1] }
      ],
      packages: [
        { name: "Football squad - 12 sessions", days: 30, egp: 1500, sessions: 12, type: "group" },
        { name: "Skills one-to-one - 4 sessions", days: 30, egp: 2000, sessions: 4, type: "private", party: 1 }
      ],
      rules: [
        { branch: 0, coach: 0, kind: "group", days: [0, 2, 4], start: "16:00", capacity: 16 },
        { branch: 1, coach: 1, kind: "group", days: [1, 3, 5], start: "16:30", capacity: 18 },
        { branch: 0, coach: 2, kind: "private", days: [6], start: "11:00" },
        { branch: 1, coach: 2, kind: "private", days: [5], start: "10:00" }
      ]
    },
    {
      kind: "academy", name: "Racket Point Academy", phone: "+201200000121", sports: [],
      owner_sports: %w[tennis], audience: "mixed", determination: false, owner_coaches: true,
      branches: [
        { name: "Zamalek Courts", area: "zamalek", minutes: 60, description: "Three clay tennis courts on the river." },
        { name: "Heliopolis Padel", area: "heliopolis", minutes: 60, description: "Four glass padel courts, rackets available." }
      ],
      coaches: [
        { name: "Laila Fawzy", phone: "+201200000122", sports: %w[padel], branches: [1] },
        { name: "Sherif Wahba", phone: "+201200000123", sports: %w[tennis padel], branches: [0, 1] }
      ],
      packages: [
        { name: "Group clinic - 8 sessions", days: 30, egp: 1400, sessions: 8, type: "group" },
        { name: "Private lesson - 4 sessions", days: 30, egp: 2400, sessions: 4, type: "private", party: 1 },
        { name: "Doubles private - 4 sessions (up to 2)", days: 30, egp: 3200, sessions: 4, type: "private", party: 2 }
      ],
      rules: [
        { branch: 0, coach: nil, kind: "private", days: [0, 1, 2, 3], start: "07:00" },
        { branch: 0, coach: 1, kind: "group", days: [5], start: "09:00", capacity: 6, audience: "men" },
        { branch: 1, coach: 0, kind: "group", days: [1, 3], start: "18:00", capacity: 4, audience: "women" },
        { branch: 1, coach: 1, kind: "private", days: [2, 4], start: "20:00" }
      ]
    },
    {
      kind: "academy", name: "Hope Gymnastics Academy", phone: "+201200000131", sports: %w[gymnastics],
      audience: "kids", determination: true, owner_coaches: true,
      branches: [
        { name: "October Hall", area: "october", minutes: 60, description: "Sprung floor, bars and a sensory-friendly quiet room." }
      ],
      coaches: [
        { name: "Dina Mansour", phone: "+201200000132", branches: [0] }
      ],
      packages: [
        { name: "Little gymnasts - 8 sessions", days: 30, egp: 1100, sessions: 8, type: "group" },
        { name: "Adapted one-to-one - 4 sessions", days: 30, egp: 1500, sessions: 4, type: "private", party: 1 }
      ],
      rules: [
        { branch: 0, coach: nil, kind: "group", days: [0, 2], start: "15:00", capacity: 8 },
        { branch: 0, coach: 0, kind: "group", days: [4, 6], start: "11:00", capacity: 6 },
        { branch: 0, coach: 0, kind: "private", days: [1, 3], start: "16:00" }
      ]
    },
    {
      kind: "academy", name: "Lotus Women's Wellness Academy", phone: "+201200000141", sports: %w[yoga],
      audience: "women", determination: false, owner_coaches: true,
      branches: [
        { name: "Mohandessin Studio", area: "mohandessin", minutes: 60, description: "Women-only studio, female staff." },
        { name: "Madinaty Studio", area: "madinaty", minutes: 60, description: "Garden-view studio with mats provided." }
      ],
      coaches: [
        { name: "Rana Adel", phone: "+201200000142", branches: [1] }
      ],
      packages: [
        { name: "Yoga flow - 8 sessions", days: 30, egp: 900, sessions: 8, type: "group" },
        { name: "Private yoga - 4 sessions", days: 30, egp: 1600, sessions: 4, type: "private", party: 1 }
      ],
      rules: [
        { branch: 0, coach: nil, kind: "group", days: [0, 2, 4], start: "09:00", capacity: 12 },
        { branch: 1, coach: 0, kind: "group", days: [1, 3, 6], start: "18:30", capacity: 10 },
        { branch: 0, coach: nil, kind: "private", days: [6], start: "13:00" }
      ]
    },

    # ── Private coaches ────────────────────────────────────────────────────────
    {
      kind: "trainer", name: "Omar Khaled", phone: "+201200000201", sports: %w[fitness],
      audience: "men", determination: false,
      branches: [{ name: "Dokki studio", area: "dokki", minutes: 60, description: "Strength and conditioning, free weights." }],
      packages: [
        { name: "Personal training - 8 sessions", days: 30, egp: 2400, sessions: 8, type: "private", party: 1 },
        { name: "Bootcamp - 12 sessions", days: 30, egp: 1200, sessions: 12, type: "group" }
      ],
      rules: [
        { branch: 0, kind: "private", days: [0, 2, 4], start: "07:00" },
        { branch: 0, kind: "private", days: [0, 2, 4], start: "20:00" },
        { branch: 0, kind: "group", days: [1, 3, 5], start: "19:00", capacity: 8 }
      ]
    },
    {
      kind: "trainer", name: "Nour Hassan", phone: "+201200000211", sports: %w[yoga],
      audience: "women", determination: false,
      branches: [
        { name: "Zamalek", area: "zamalek", minutes: 60, description: "Rooftop studio." },
        { name: "New Cairo", area: "new_cairo", minutes: 60, description: "Home studio, quiet compound." }
      ],
      packages: [
        { name: "Private yoga - 4 sessions", days: 30, egp: 1400, sessions: 4, type: "private", party: 1 },
        { name: "Small-group yoga - 8 sessions", days: 30, egp: 1000, sessions: 8, type: "group" }
      ],
      rules: [
        { branch: 0, kind: "group", days: [0, 3], start: "08:00", capacity: 6 },
        { branch: 1, kind: "private", days: [1, 2, 4], start: "10:00" },
        { branch: 1, kind: "group", days: [6], start: "09:00", capacity: 6 }
      ]
    },
    {
      kind: "trainer", name: "Youssef Adel", phone: "+201200000221", sports: %w[tennis],
      audience: "mixed", determination: false,
      branches: [{ name: "Heliopolis club courts", area: "heliopolis", minutes: 60, description: "Hard courts, balls provided." }],
      packages: [
        { name: "Tennis private - 4 sessions", days: 30, egp: 2000, sessions: 4, type: "private", party: 1 },
        { name: "Tennis pair - 8 sessions (up to 2)", days: 45, egp: 5200, sessions: 8, type: "private", party: 2 },
        { name: "Junior squad - 8 sessions", days: 30, egp: 1300, sessions: 8, type: "group" }
      ],
      rules: [
        { branch: 0, kind: "private", days: [0, 1, 2, 3, 4], start: "06:30" },
        { branch: 0, kind: "group", days: [5], start: "10:00", capacity: 6, audience: "kids" },
        { branch: 0, kind: "group", days: [2], start: "19:00", capacity: 4, audience: "women" }
      ]
    },
    {
      kind: "trainer", name: "Salma Farouk", phone: "+201200000231", sports: %w[swimming],
      audience: "kids", determination: true,
      branches: [{ name: "Maadi sporting pool", area: "maadi", minutes: 45, description: "Shallow learner pool, adapted sessions." }],
      packages: [
        { name: "Learn to swim - 8 sessions", days: 30, egp: 1300, sessions: 8, type: "group" },
        { name: "One-to-one swim - 4 sessions", days: 30, egp: 1500, sessions: 4, type: "private", party: 1 }
      ],
      rules: [
        { branch: 0, kind: "group", days: [5, 6], start: "09:00", capacity: 6 },
        { branch: 0, kind: "private", days: [0, 2], start: "16:00" }
      ]
    },
    {
      kind: "trainer", name: "Karim Mostafa", phone: "+201200000241", sports: %w[martial_arts],
      audience: "mixed", determination: false,
      branches: [
        { name: "Nasr City dojo", area: "nasr_city", minutes: 90, description: "Karate and kickboxing, mats and gloves provided." },
        { name: "Rehab dojo", area: "rehab", minutes: 90, description: "Small dojo near the commercial mall." }
      ],
      packages: [
        { name: "Dojo classes - 12 sessions", days: 30, egp: 1100, sessions: 12, type: "group" },
        { name: "Private martial arts - 4 sessions", days: 30, egp: 1800, sessions: 4, type: "private", party: 1 }
      ],
      rules: [
        { branch: 0, kind: "group", days: [0, 2, 4], start: "18:00", capacity: 15, audience: "kids" },
        { branch: 0, kind: "group", days: [0, 2, 4], start: "20:00", capacity: 15, audience: "men" },
        { branch: 1, kind: "group", days: [1, 3], start: "18:00", capacity: 12, audience: "women" },
        { branch: 1, kind: "private", days: [6], start: "11:00" }
      ]
    },
    {
      kind: "trainer", name: "Mariam Ali", phone: "+201200000251", sports: %w[padel],
      audience: "mixed", determination: false,
      branches: [{ name: "Sheikh Zayed padel", area: "sheikh_zayed", minutes: 60, description: "Panoramic courts, evening lights." }],
      packages: [
        { name: "Padel private - 4 sessions", days: 30, egp: 1800, sessions: 4, type: "private", party: 1 },
        { name: "Padel group of 4 - 8 sessions", days: 30, egp: 1400, sessions: 8, type: "group" }
      ],
      rules: [
        { branch: 0, kind: "private", days: [0, 1, 2, 3], start: "17:00" },
        { branch: 0, kind: "group", days: [4, 5], start: "19:00", capacity: 4 }
      ]
    }
  ].freeze

  def self.run(io: $stdout)
    abort "Refusing to seed demo providers in production." if Rails.env.production?

    password_hash = CoachApp::Password.digest(PASSWORD)
    created = 0
    PROVIDERS.each do |spec|
      if GymUser.current.exists?(phone: spec[:phone])
        io.puts "skip   #{spec[:name]} (owner #{spec[:phone]} exists)"
        next
      end
      provider = Provider.transaction { create_provider(spec, password_hash) }
      ProviderApp::SlotGenerator.materialize_provider(provider)
      created += 1
      io.puts "added  #{spec[:kind].ljust(7)} #{spec[:name]} - #{provider.branches.count} branches, " \
              "#{provider.provider_packages.count} packages, #{provider.session_slots.upcoming.count} upcoming sessions"
    end
    io.puts "Done: #{created} added. Sign in with an owner/coach phone and password #{PASSWORD}."
  end

  def self.create_provider(spec, password_hash)
    now = Time.current
    academy = spec[:kind] == "academy"
    # A private coach's one sport is the place's own (provider_sports). At an academy the one listed here is what its owner
    # and coaches teach unless they list theirs (coach_sports), and the academy's list is everything they teach.
    provider = Provider.create!(
      name: spec[:name], kind: spec[:kind], status: "approved",
      audience: spec[:audience], people_of_determination: spec[:determination],
      commission_percent: COMMISSION, reviewed_at: now, profile_submitted_at: now
    )
    branches = spec[:branches].map do |b|
      lat, lng = COORDS.fetch(b[:area])
      Branch.create!(provider: provider, name: b[:name], status: "active", session_minutes: b[:minutes],
                     governorate: GOVERNORATE[b[:area]], area: b[:area], description: b[:description],
                     latitude: lat, longitude: lng)
    end
    owner_coaches = spec[:kind] == "trainer" || spec[:owner_coaches]
    owner = member(provider, spec[:name], spec[:phone], password_hash, owner: true,
                   coaches: owner_coaches, sports: spec[:owner_sports] || (academy ? spec[:sports] : []))
    branches.each { |b| owner.coach_branches.create!(branch: b) } if spec[:kind] == "academy" && owner_coaches
    coaches = (spec[:coaches] || []).map do |c|
      m = member(provider, c[:name], c[:phone], password_hash, owner: false, coaches: true, sports: c[:sports] || spec[:sports])
      c[:branches].each { |i| m.coach_branches.create!(branch: branches[i]) }
      m
    end
    provider.sport_ids = academy ? ([ owner ] + coaches).select(&:coaches).flat_map(&:sport_ids).uniq : ProviderApp::Sports.ids_of!(spec[:sports])
    Role.seed_system!(provider)

    spec[:packages].each do |p|
      provider.provider_packages.create!(
        name: p[:name], duration_days: p[:days], price_piastres: p[:egp] * 100,
        session_count: p[:sessions], booking_type: p[:type], party_size: p[:type] == "private" ? p[:party] : nil
      )
    end

    spec[:rules].each do |r|
      branch = branches[r[:branch]]
      start  = Time.zone.parse("2000-01-01 #{r[:start]}")
      # A locked provider forces every session to its audience; a mixed one may vary per session.
      audience = spec[:audience] == "mixed" ? (r[:audience] || "mixed") : spec[:audience]
      r[:days].each do |day|
        provider.availability_rules.create!(
          # No coach given = the owner: a trainer's stay without one; an academy's carry the owner's id (A4: no coach there means
          # the academy will choose).
          branch: branch,
          coach: r[:coach] ? coaches[r[:coach]] : (owner if academy),
          kind: r[:kind], weekday: day, start_time: start.strftime("%H:%M"),
          end_time: (start + branch.session_minutes.minutes).strftime("%H:%M"),
          capacity: r[:kind] == "group" ? r[:capacity] : nil, published: true, audience: audience
        )
      end
    end

    provider.provider_status_changes.create!(
      admin_id: nil, from_status: nil, to_status: "approved", reason: "Demo seed", commission_percent: COMMISSION
    )
    provider
  end

  FEMALE_NAMES = %w[Hana Dina Rana Laila Mona Sara Lotus Hope Salma].freeze

  # Approved files for what an academy coach's sports ask for, so the demo shows them: a plain drawn picture, plainly not real.
  def self.sport_files(coach)
    SportDocument.active.where(from_academy_coach: true, sport_id: coach.sport_ids).order(:created_at).each_with_index do |document, i|
      key = "#{ProviderApp::AddSportFileOrchestrator::PREFIX}/#{SecureRandom.uuid}.png"
      picture = File.binread(Rails.root.join("db/seeds/documents/sample-#{(i % 2) + 1}.png"))
      Storage.current.put(key, picture, mime_type: "image/png")
      coach.sport_document_files.create!(sport_document: document, provider: coach.provider, file_key: key, file_mime: "image/png", byte_size: picture.bytesize,
                                         status: "approved", decided_at: Time.current)
    end
  end

  def self.member(provider, name, phone, password_hash, owner:, coaches:, sports:)
    GymUser.create!(
      provider: provider, name: name, phone: phone, email: nil, password_hash: password_hash,
      phone_verified_at: Time.current, is_owner: owner, status: "active", coaches: coaches,
      gender: FEMALE_NAMES.include?(name.split.first) ? "female" : "male",
      approval_status: "approved", approval_decided_at: Time.current
    ).tap do |coach|
      next unless provider.kind == "academy"

      coach.sport_ids = ProviderApp::Sports.ids_of!(sports) # an academy coach's own sports (coach_sports)
      sport_files(coach)
    end
  end
end
