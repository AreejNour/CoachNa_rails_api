# Where a provider stands with review, and sending their profile in. A gym may submit only once
# its profile is complete (gender policy + working hours) and it has at least one active package.
# Who a trainer or academy session is for is set per session (audience), so gender policy is gym-only.
# Trainers and academies don't set gym-style open/close working hours, so working_hours isn't required of
# them. Their weekly times aren't either: they can add them before, during and after the review, and clients
# see them once there is one (Admin::ProviderGoLive).
module ProviderApp
  module ReviewStatus
    def self.missing(provider)
      branch = provider.branch
      gaps = []
      gaps << "gender_policy" if provider.kind == "gym" && branch&.gender_policy.blank?
      gaps << "sports" unless Sports.complete?(provider)
      gaps << "working_hours" if provider.kind == "gym" && branch&.working_hours.blank?
      gaps << "package" unless provider.provider_packages.active.at_open_branch.exists?
      gaps << "documents" if (required_documents(provider) - provider.documents.pluck(:kind)).any?
      gaps << "sport_documents" if missing_sport_documents(provider).any?
      gaps << "area" if provider.kind != "gym" && !provider.branches.active.where.not(area: nil).exists?
      gaps << "package_fit" if ProviderApp::PackageFit.any_none?(provider)
      gaps
    end

    # A3: the academy's sports (provider_sports) with per-coach documents that nobody who may hold the set has uploaded in full
    # (a file of every document that isn't only rejected; SQL academy_set_holder). One query: [[Sport, [SportDocument]]], in
    # position order. Empty for a private coach.
    MISSING_SETS_SQL = <<~SQL.freeze
      SELECT ps.sport_id FROM provider_sports ps
      WHERE ps.provider_id = :provider
        AND EXISTS (SELECT 1 FROM sport_documents d WHERE d.sport_id = ps.sport_id AND d.archived_at IS NULL AND d.from_academy_coach)
        AND academy_set_holder(ps.provider_id, ps.sport_id) IS NULL
    SQL

    def self.missing_sport_documents(provider)
      return [] unless provider.kind == "academy"

      ids = ActiveRecord::Base.lease_connection.select_values(ActiveRecord::Base.sanitize_sql([ MISSING_SETS_SQL, { provider: provider.id } ]))
      return [] if ids.empty?

      documents = SportDocument.active.where(from_academy_coach: true, sport_id: ids).order(:created_at, :id).to_a.group_by(&:sport_id)
      Sport.where(id: ids).ordered.map { [ _1, documents.fetch(_1.id, []) ] }
    end

    # A private coach shows a coaching certification; an academy its commercial registration. Gyms send none.
    def self.required_documents(provider)
      return [] if provider.kind == "gym"

      [ "id_front", "id_back", provider.kind == "academy" ? "commercial_registration" : "certification" ]
    end
  end
end
