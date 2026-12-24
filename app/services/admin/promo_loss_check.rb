module Admin
  # Can a CoachNa-funded code cost CoachNa more than it earns? Over every active package of an
  # approved coach (what the API sells) the code can
  # apply to (coach / package restriction, minimum price, duration range, and still leaving EGP 10 to
  # pay), compares the discount (cap applied) with CoachNa's commission on that package: the coach's
  # own rate, or the platform default. A training code is compared with the training packages and single
  # sessions of approved academies and private coaches in the same way. Mirrors CoachNa_api/src/promo/evaluate.ts. Works on an unsaved
  # code too, so the form can preview it. Not blocking: the admin decides.
  module PromoLossCheck
    def self.call(promo_code)
      prices = []
      prices += nutrition_prices(promo_code) if promo_code.nutrition?
      prices += training_prices(promo_code) if promo_code.training?

      default = Rails.configuration.x.platform_commission_percent
      losses = prices.filter_map do |price, pct|
        discount = discount_for(promo_code, price)
        next if discount.nil? || price - discount < PromoCode::MIN_PAYABLE_PIASTRES

        commission = (BigDecimal(price) * (pct || default) / 100).round(half: :up).to_i
        discount - commission if discount > commission
      end

      { affected_count: losses.size, worst_loss_piastres: losses.max || 0 }
    end

    # [price, commission percent] of every nutrition package the code can be used on.
    def self.nutrition_prices(promo_code)
      packages = PromoCode.sellable_packages
      packages = packages.where(coach_id: promo_code.restrict_coach_id) if promo_code.restrict_coach_id.present?
      packages = packages.where(id: promo_code.restrict_package_id) if promo_code.restrict_package_id.present?
      within_rules(packages, promo_code).pluck(:price_piastres, Arel.sql("coaches.commission_percent"))
    end
    private_class_method :nutrition_prices

    # The same for training: packages, and single sessions (which have no duration, so a duration rule
    # leaves them out).
    def self.training_prices(promo_code)
      prices = within_rules(PromoCode.sellable_training_packages, promo_code)
               .pluck(:price_piastres, Arel.sql("providers.commission_percent"))
      return prices if promo_code.min_duration_days || promo_code.max_duration_days

      singles = Provider.where(status: "approved", kind: %w[trainer academy])
                        .pluck(:single_group_price_piastres, :single_private_price_piastres, :commission_percent,
                               Arel.sql(BRANCH_PRICES_SQL))
                        .flat_map do |group, private_price, pct, per_branch|
                          pairs = per_branch.nil? ? [ [ group, private_price ] ] : branch_prices(per_branch)
                          pairs.flat_map { |g, p| [ [ g, pct ], [ p, pct ] ] }
                        end
      prices + singles.select { |price, _| price.to_i >= [ promo_code.min_price_piastres.to_i, 1 ].max }
    end
    private_class_method :training_prices

    # Packages per branch (review fix 4, 2026-12-24): a branch-mode provider sells each open branch's single prices, not its
    # own (kept, not shown). Same one query: for a branch-mode provider only, a subquery lists its active branches' prices
    # (index_branches_on_provider_id); academy-mode rows get NULL and keep today's result. Measured on 50,000 providers and
    # 150,000 branches: providers by providers_approved_kind_idx as before, branches by index only for the branch-mode ones,
    # no whole read of branches (a join was planned as a whole read of branches, so it is not used).
    BRANCH_PRICES_SQL = <<~SQL.squish.freeze
      CASE WHEN providers.packages_by = 'branch' THEN COALESCE((
        SELECT json_agg(json_build_array(b.single_group_price_piastres, b.single_private_price_piastres))
        FROM branches b WHERE b.provider_id = providers.id AND b.status = 'active'
      ), '[]'::json) END
    SQL

    # [[group, private], ...] of the branches; [] for a branch-mode provider without an active branch.
    def self.branch_prices(value) = value.is_a?(String) ? JSON.parse(value) : value
    private_class_method :branch_prices

    def self.within_rules(packages, promo_code)
      packages = packages.where(price_piastres: promo_code.min_price_piastres..) if promo_code.min_price_piastres
      packages = packages.where(duration_days: promo_code.min_duration_days..) if promo_code.min_duration_days
      packages = packages.where(duration_days: ..promo_code.max_duration_days) if promo_code.max_duration_days
      packages
    end
    private_class_method :within_rules

    def self.discount_for(promo_code, price)
      return nil unless promo_code.value.is_a?(Integer)

      if promo_code.percent?
        discount = price * promo_code.value / 100
        promo_code.max_discount_piastres ? [ discount, promo_code.max_discount_piastres ].min : discount
      elsif promo_code.fixed?
        promo_code.value
      end
    end
    private_class_method :discount_for
  end
end
