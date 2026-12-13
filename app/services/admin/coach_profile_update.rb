module Admin
  # An admin fixes a nutrition coach's profile: name, phone, email, bio, years of experience and
  # specialties, checked like the create form. Only for a coach the team has in hand (pending review,
  # approved or suspended): an incomplete profile is the coach's to fill in, and a rejected or
  # deactivated one is closed. A new phone keeps one phone = one type.
  module CoachProfileUpdate
    class Invalid < StandardError
      attr_reader :errors

      def initialize(errors)
        @errors = Array(errors)
        super(@errors.join(" "))
      end
    end

    EDITABLE_STATUSES = %w[pending_review approved suspended].freeze

    def self.editable?(coach) = EDITABLE_STATUSES.include?(coach.status)

    def self.call(coach:, params:)
      raise Invalid, "This coach is #{coach.status.humanize.downcase} and can't be edited." unless editable?(coach)

      attrs, errors = parse(params)
      errors.concat(duplicates(coach, attrs))
      raise Invalid, errors if errors.any?

      coach.update!(attrs)
      coach
    rescue ActiveRecord::RecordNotUnique => e
      raise Invalid, e.message.include?("email") ? "Email already registered." : "Phone already registered."
    rescue ActiveRecord::RecordInvalid => e
      raise Invalid, e.record.errors.full_messages
    end

    def self.parse(params)
      errors = []
      attrs = {}
      check(errors, "Full name is invalid.") { attrs[:full_name] = CoachApp::Input.full_name(params[:full_name]) }
      check(errors, "Phone is invalid.") { attrs[:phone] = CoachApp::Input.phone(params[:phone], params[:country].presence || "EG") }
      check(errors, "Email is invalid.") { attrs[:email] = CoachApp::Input.email(params[:email]) }
      check(errors, "Bio is required (up to #{CoachApp::ProfileParams::BIO_MAX} characters).") do
        attrs[:bio] = CoachApp::Input.trimmed(CoachApp::Input.clean_text(params[:bio]), max: CoachApp::ProfileParams::BIO_MAX)
      end
      check(errors, "Years of experience must be a whole number from 0 to #{CoachApp::ProfileParams::YEARS_MAX}.") do
        attrs[:years_experience] = Admin::CoachCreation.years(params[:years_experience])
      end
      check(errors, "Choose at least one specialty.") { attrs[:specialties] = Admin::CoachCreation.specialties(params[:specialties]) }
      [ attrs, errors ]
    end
    private_class_method :parse

    def self.duplicates(coach, attrs)
      errors = []
      if attrs[:phone] && attrs[:phone] != coach.phone &&
         (Coach.where.not(id: coach.id).exists?(phone: attrs[:phone]) || GymUser.current.exists?(phone: attrs[:phone]))
        errors << "Phone already registered."
      end
      errors << "Email already registered." if attrs[:email] && Coach.email_taken?(attrs[:email], except_id: coach.id)
      errors
    end
    private_class_method :duplicates

    def self.check(errors, message)
      yield
    rescue ApiError
      errors << message
    end
    private_class_method :check
  end
end
