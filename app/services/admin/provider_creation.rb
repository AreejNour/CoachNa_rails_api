module Admin
  # An admin creates an approved private coach ("trainer") or academy: provider, its branches, an
  # invited owner (no password; they activate in the coach app), roles, optional documents and the
  # status history, all in one transaction. Applies the provider app's rules.
  module ProviderCreation
    class Invalid < StandardError
      attr_reader :errors

      def initialize(errors)
        @errors = Array(errors)
        super(@errors.join(" "))
      end
    end

    KINDS = %w[trainer academy].freeze
    REASON = "Created by admin".freeze
    # The documents each kind may carry (all optional).
    DOCUMENT_KINDS = {
      "trainer" => %w[id_front id_back certification],
      "academy" => %w[id_front id_back commercial_registration]
    }.freeze
    LABELS = { "id_front" => "ID front", "id_back" => "ID back", "certification" => "Certification",
               "commercial_registration" => "Commercial registration" }.freeze
    NOT_ALLOWED = { "certification" => "Certification is only for a private coach.",
                    "commercial_registration" => "Commercial registration is only for an academy." }.freeze
    CERTIFICATION_TEXT_MAX = 120
    MAX_BRANCHES = 20
    BRANCH_NAME_MAX = 100

    def self.call(admin:, params:)
      params = params.with_indifferent_access if params.is_a?(Hash)
      attrs, files, errors = parse(params)
      errors.concat(duplicates(attrs))
      raise Invalid, errors if errors.any?

      provider = create!(admin, attrs, files)
      # After the commit: queue the owner's WhatsApp invite to activate. A failed queue doesn't undo the account.
      provider.owner.invite_sms_sent = ProviderApp::OwnerInvite.deliver(provider)
      provider
    end

    # One phone = one type: a current (not removed) provider member other than +except_user_id+, or a
    # nutrition coach, already has it.
    def self.phone_taken?(e164, except_user_id: nil)
      ProviderApp::AcademyCoaches.phone_taken?(e164, except_user_id: except_user_id)
    end

    def self.create!(admin, attrs, files)
      stored_paths = []
      begin
        created = Provider.transaction do
          now = Time.current
          provider = Provider.create!(
            name: attrs[:name], kind: attrs[:kind], status: "approved",
            audiences: attrs[:audiences], people_of_determination: attrs[:people_of_determination], commission_percent: attrs[:commission_percent], reviewed_at: now, profile_submitted_at: now,
            single_group_price_piastres: attrs[:single_group_price_piastres],
            single_private_price_piastres: attrs[:single_private_price_piastres]
          )
          provider.fill_link_slug!
          branches = attrs[:branches].map do |branch|
            Branch.create!(provider: provider, name: branch[:name], status: "active",
                           governorate: branch[:governorate], area: branch[:area])
          end
          owner = GymUser.create!(
            provider: provider, name: attrs[:owner_name], phone: attrs[:phone], email: attrs[:email],
            password_hash: nil, phone_verified_at: nil, is_owner: true, status: "invited",
            coaches: attrs[:owner_coaches]
          )
          provider.sport_ids = attrs[:sports]
          owner.sport_ids = attrs[:owner_sports] if attrs[:owner_sports].any?
          # An academy rule/slot with no coach means the owner, which needs the owner at that branch.
          # A trainer's schedule is not checked against branches; a non-coaching owner gets none.
          if attrs[:kind] == "academy" && attrs[:owner_coaches]
            branches.each { |branch| owner.coach_branches.create!(branch_id: branch.id) }
          end
          Role.seed_system!(provider)
          files.each do |document|
            stored = ProviderApp::DocumentStorage.save(provider, document[:file])
            stored_paths << stored[:path]
            provider.documents.create!(
              kind: document[:kind], name: document[:name], issuer: document[:issuer],
              file_path: stored[:path], original_filename: stored[:original_filename],
              content_type: stored[:content_type], byte_size: stored[:byte_size], status: "approved"
            )
          end
          provider.provider_status_changes.create!(
            admin_id: admin.id, from_status: nil, to_status: "approved",
            reason: REASON, commission_percent: attrs[:commission_percent]
          )
          provider
        end
      rescue StandardError => error
        stored_paths.each { |path| delete_file(path) }
        raise translate(error)
      end
      created.reload
    end
    private_class_method :create!

    def self.translate(error)
      case error
      when Invalid then error
      when ApiError then Invalid.new(error.message.to_s.capitalize + ".")
      when ActiveRecord::RecordNotUnique
        Invalid.new(error.message.include?("gym_users_email_unique") ? "Email already registered." : "Phone already registered.")
      when ActiveRecord::RecordInvalid then Invalid.new(error.record.errors.full_messages)
      else
        Rails.logger.error("[provider_creation] failed: #{error.class}: #{error.message.to_s.gsub(/\s+/, ' ')[0, 200]}")
        Invalid.new("Could not create the provider. Please try again.")
      end
    end
    private_class_method :translate

    def self.delete_file(path)
      ProviderApp::DocumentStorage.delete(path)
    rescue StandardError => error
      Rails.logger.error("Could not delete stored document #{path}: #{error.class}")
    end
    private_class_method :delete_file

    # Returns [attributes, [{kind:, name:, issuer:, file:}, ...], errors].
    def self.parse(params)
      errors = []
      attrs = {}
      check(errors, "Choose private coach or academy.") { attrs[:kind] = kind(params[:kind]) }
      check(errors, "Name is invalid.") { attrs[:name] = CoachApp::Input.full_name(params[:name]) }
      owner_name(errors, attrs, params)
      check(errors, "Phone is invalid.") { attrs[:phone] = CoachApp::Input.phone(params[:phone], params[:country].presence || "EG") }
      check(errors, "Email is invalid.") { attrs[:email] = params[:email].blank? ? nil : CoachApp::Input.email(params[:email]) }
      sports(errors, attrs, params) if attrs[:kind]
      attrs[:branches] = branches(errors, attrs[:name], params[:branches])
      check(errors, "Choose who this is for") { attrs[:audiences] = audiences(params) }
      attrs[:people_of_determination] = %w[1 true].include?(params[:people_of_determination].to_s)
      check(errors, "Commission must be a number from 0 to 100.") { attrs[:commission_percent] = commission(params[:commission]) }
      prices, price_errors = Admin::SinglePrices.parse_params(params[:single_group_egp], params[:single_private_egp])
      attrs[:single_group_price_piastres] = prices[:group]
      attrs[:single_private_price_piastres] = prices[:private]
      errors.concat(price_errors)

      files = documents(errors, attrs[:kind], params)
      [ attrs, files, errors ]
    end
    private_class_method :parse

    # The form's branches, in index order (indexes sorted numerically). Branch 1 may leave its name
    # blank (the provider name is used); the others need one. Errors name the branch by its position.
    def self.branches(errors, provider_name, raw)
      raw = raw.to_unsafe_h if raw.respond_to?(:to_unsafe_h)
      entries = raw.is_a?(Hash) ? raw.sort_by { |index, _| index.to_s.to_i }.map { |_, value| value } : []
      if entries.empty?
        errors << "Add at least one branch."
        return []
      end
      if entries.size > MAX_BRANCHES
        errors << "At most #{MAX_BRANCHES} branches."
        return []
      end

      branches = entries.each_with_index.map do |entry, position|
        entry = {} unless entry.is_a?(Hash)
        number = position + 1
        branch = { name: entry[:name].to_s.strip, governorate: entry[:governorate], area: entry[:area] }
        branch[:name] = provider_name.to_s if branch[:name].blank? && position.zero? && provider_name
        if branch[:name].length > BRANCH_NAME_MAX
          errors << "Branch #{number}: name is too long."
        elsif branch[:name].blank? && !(position.zero? && provider_name.nil?)
          # Branch 1 defaults to the provider name; if that is invalid it is already reported.
          errors << "Branch #{number}: name is required."
        end
        check(errors, "Branch #{number}: choose a governorate and area.") do
          CoachApp::Input.invalid! if branch[:governorate].blank? || branch[:area].blank?
          branch[:governorate], branch[:area] = ProviderApp::Areas.parse(branch[:governorate], branch[:area])
        end
        branch
      end
      names = branches.map { |branch| branch[:name].downcase }.reject(&:blank?)
      errors << "Branch names must be different." if names.uniq.size != names.size
      branches
    end
    private_class_method :branches

    # A private coach is the owner, so the owner takes the account name. An academy's owner is a person
    # with their own name (clients see it when the owner coaches), so it is asked separately.
    def self.owner_name(errors, attrs, params)
      if attrs[:kind] == "academy"
        check(errors, "Owner name is invalid.") { attrs[:owner_name] = CoachApp::Input.full_name(params[:owner_name]) }
      else
        attrs[:owner_name] = attrs[:name]
      end
    end
    private_class_method :owner_name

    # Sport ids. A trainer's one sport lives on the provider; its owner always coaches with no own sports. An academy
    # needs its list (at least one sport); a coaching owner needs 1-5 of their own, all from that list.
    def self.sports(errors, attrs, params)
      attrs[:sports] = []
      check(errors, attrs[:kind] == "academy" ? "Check the academy's sports." : "Choose the sport.") do
        attrs[:sports] = ProviderApp::Sports.parse(list(params[:sports]), kind: attrs[:kind])
      end
      attrs[:owner_coaches] = attrs[:kind] == "trainer" || params[:owner_coaches].to_s != "0"
      attrs[:owner_sports] = []
      return unless attrs[:kind] == "academy" && attrs[:owner_coaches]

      check(errors, "Choose at least one sport for the owner.") do
        owner_sports = ProviderApp::Sports.parse_coach(list(params[:owner_sports]))
        CoachApp::Input.invalid! if owner_sports.empty?
        attrs[:owner_sports] = owner_sports
      end
      outside = attrs[:owner_sports] - attrs[:sports]
      errors << "Choose the owner's sports from the academy's sports." if outside.any? && errors.exclude?("Check the academy's sports.")
    end
    private_class_method :sports

    def self.documents(errors, kind, params)
      files = []
      LABELS.each_key do |doc_kind|
        file = params[doc_kind]
        next unless file?(file)

        if kind && !DOCUMENT_KINDS[kind].include?(doc_kind)
          errors << NOT_ALLOWED[doc_kind]
          next
        end

        name = issuer = nil
        if doc_kind == "certification"
          check(errors, "Certification needs a name and issuer.") do
            name = CoachApp::Input.trimmed(params[:certification_name].to_s, max: CERTIFICATION_TEXT_MAX)
            issuer = CoachApp::Input.trimmed(params[:certification_issuer].to_s, max: CERTIFICATION_TEXT_MAX)
          end
        end
        check(errors, "#{LABELS[doc_kind]}: file must be a JPG, PNG or PDF up to 10 MB.") do
          # A missing name/issuer is already reported above; stand-ins let the file itself be checked too.
          text = doc_kind == "certification" ? { name: name || "-", issuer: issuer || "-" } : {}
          ProviderApp::DocumentParams.parse({ kind: doc_kind, **text }, file: file)
          files << { kind: doc_kind, name: name, issuer: issuer, file: file }
        end
      end
      files
    end
    private_class_method :documents

    def self.duplicates(attrs)
      attrs[:phone] && phone_taken?(attrs[:phone]) ? [ "Phone already registered." ] : []
    end
    private_class_method :duplicates

    def self.check(errors, message)
      yield
    rescue ApiError
      errors << message
    end
    private_class_method :check

    def self.file?(value)
      value.respond_to?(:content_type) && value.respond_to?(:read) && value.respond_to?(:size)
    end
    private_class_method :file?

    def self.kind(value)
      CoachApp::Input.invalid! unless KINDS.include?(value.to_s)
      value.to_s
    end
    private_class_method :kind

    # Form checkbox lists may carry a blank hidden value; an absent list is empty.
    def self.list(value)
      Array(value).map(&:to_s).reject(&:blank?)
    end
    private_class_method :list

    # The ticked session types; none ticked is refused. A request without them means every type.
    def self.audiences(params)
      return ProviderApp::ProviderAudience.parse(list(params[:audiences])) if params.key?(:audiences)

      ProviderApp::ProviderAudience.parse(params[:audience].presence&.to_s || "mixed")
    end
    private_class_method :audiences

    def self.commission(value)
      Admin::Numbers.percent(value)
    rescue ArgumentError
      CoachApp::Input.invalid!
    end
    private_class_method :commission
  end
end
