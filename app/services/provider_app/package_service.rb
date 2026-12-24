module ProviderApp
  # Packages clients bought, and the place's catalog of them, when an account is deleted. Works on what was loaded.
  class PackageService
    # `packages`: clients' packages that end now. `payments`: their paid payments, for the admin to refund. `catalog`:
    # catalog packages of a sport nobody here teaches any more, to hide (their sport stays).
    Plan = Data.define(:packages, :payments, :catalog)
    Retag = Data.define(:id, :sport_id, :version)

    def initialize(account) = @account = account

    def after_delete = @account.owner? ? close : Plan.new(packages: [], payments: [], catalog: follow_sports)

    private

    # The place closes: every package clients still use, and every single session ahead, ends, and what they paid goes on the admin's "Refund needed" list.
    def close
      Plan.new(packages: @account.packages, payments: @account.packages.select(&:payment_id), catalog: [])
    end

    # A coach leaves: catalog packages of a sport nobody here teaches any more are hidden, as when the owner removes a
    # coach (SessionSport.follow!; owner, 2026-12-23). Their sport stays.
    def follow_sports
      taught = @account.package_sports(leaving: @account.user.id)
      @account.catalog.filter_map do |package|
        next if taught.include?(package.sport_id)

        Retag.new(id: package.id, sport_id: package.sport_id, version: package.version)
      end
    end
  end
end
