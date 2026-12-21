module ProviderApp
  # Packages clients bought, and the place's catalog of them, when an account is deleted. Works on what was loaded.
  class PackageService
    # `packages`: clients' packages that end now. `payments`: their paid payments, for the admin to refund. `catalog`:
    # catalog packages whose sport changes, with the new one (nil = to choose again).
    Plan = Data.define(:packages, :payments, :catalog)
    Retag = Data.define(:id, :sport_id, :version)

    def initialize(account) = @account = account

    def after_delete = @account.owner? ? close : Plan.new(packages: [], payments: [], catalog: follow_sports)

    private

    # The place closes: every package clients still use, and every single session ahead, ends, and what they paid goes on the admin's "Refund needed" list.
    def close
      Plan.new(packages: @account.packages, payments: @account.packages.select(&:payment_id), catalog: [])
    end

    # A coach leaves: catalog packages follow the sports still taught here, as when the owner removes a coach
    # (SessionSport.follow!): kept while taught, set when one sport is left, emptied when several are.
    def follow_sports
      taught = @account.package_sports(leaving: @account.user.id)
      only = taught.first if taught.one?
      @account.catalog.filter_map do |package|
        next unless package.sport_id.nil? || taught.exclude?(package.sport_id)
        next if package.sport_id == only

        Retag.new(id: package.id, sport_id: only, version: package.version)
      end
    end
  end
end
