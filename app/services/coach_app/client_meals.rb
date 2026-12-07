module CoachApp
  # A coach's read-only view of a subscriber's meal log, in the same shapes the Node client API
  # serves (DayDto / MealLogDto / Summary). Reached only through a subscription the coach can see.
  module ClientMeals
    DATE = /\A\d{4}-\d{2}-\d{2}\z/
    CAIRO = "Africa/Cairo".freeze

    # Days newest first; each day's totals are summed from its items, like Node does.
    def self.days(coach, subscription_id, from, to)
      client_id = client_id_for(coach, subscription_id)
      first = parse_date(from)
      last = parse_date(to)
      span = (last - first).to_i + 1
      raise ApiError.new(400, "range must be 1 to 62 days") unless span.between?(1, 62)

      { days: build_days(client_id, subscription_id, first, last) }
    end

    def self.summary(coach, subscription_id, days)
      client_id = client_id_for(coach, subscription_id)
      count = Integer(days.presence || 7, exception: false)
      raise ApiError.new(400, "validation failed") unless count&.between?(1, 90)

      to = Time.find_zone!(CAIRO).today
      list = build_days(client_id, subscription_id, to - (count - 1), to)
      with_target = list.select { |d| d[:targetKcal]&.positive? }
      {
        firstLogDate: MealLog.where(client_id: client_id).minimum(:log_date)&.to_s,
        avgKcal: list.empty? ? 0 : (list.sum { |d| d[:eaten][:kcal] } / list.size.to_f).round,
        daysOnTarget: with_target.count { |d| (d[:eaten][:kcal] - d[:targetKcal]).abs <= 0.1 * d[:targetKcal] },
        daysWithTarget: with_target.size,
        mealsLogged: list.sum { |d| d[:logs].size }
      }
    end

    # The download for the log's photo at `index` (0 is the first), only for a log of this
    # subscription's client. Same shape as Clients.answer_photo.
    def self.photo(coach, subscription_id, log_id, index = 0)
      client_id = client_id_for(coach, subscription_id)
      position = Integer(index.to_s, 10, exception: false)
      keys = MealLog.find_by(id: log_id, client_id: client_id)&.photo_keys || []
      key = position && position >= 0 ? keys[position] : nil
      raise ApiError.new(404, "not found") unless key

      url = Storage.current.download_url(key, 300)
      { mime: "image/jpeg", url: url, bytes: url ? nil : Storage.current.read(key) }
    rescue Storage::NotFound, Storage::InvalidKey
      raise ApiError.new(404, "not found")
    end

    def self.client_id_for(coach, subscription_id)
      Subscriptions.visible_to_coach(coach).find_by(id: subscription_id)&.client_id ||
        raise(ApiError.new(404, "client not found"))
    end
    private_class_method :client_id_for

    def self.parse_date(value)
      raise ApiError.new(400, "validation failed") unless value.to_s.match?(DATE)

      Date.iso8601(value)
    rescue Date::Error
      raise ApiError.new(400, "validation failed")
    end
    private_class_method :parse_date

    def self.build_days(client_id, subscription_id, from, to)
      logs = MealLog.where(client_id: client_id, log_date: from..to)
                    .includes(:meal_log_items).order(log_date: :desc, created_at: :asc).to_a
      logs.group_by(&:log_date).map do |date, day_logs|
        dtos = day_logs.map { |l| log_dto(l, subscription_id) }
        {
          date: date.to_s,
          targetKcal: target_kcal(day_logs),
          eaten: totals(dtos.flat_map { |d| d[:items] }),
          logs: dtos
        }
      end
    end
    private_class_method :build_days

    # Node writes the day's target on every save; the latest-updated log's value is the day's.
    def self.target_kcal(day_logs)
      day_logs.max_by(&:updated_at).day_target_kcal
    end
    private_class_method :target_kcal

    def self.log_dto(log, subscription_id)
      base = "/coach/clients/#{subscription_id}/meals/#{log.id}"
      {
        id: log.id,
        date: log.log_date.to_s,
        slot: log.meal_slot,
        source: log.source,
        note: log.note,
        photoUrl: log.photo_keys.any? ? "#{base}/photo" : nil,
        photoUrls: log.photo_keys.each_index.map { |i| "#{base}/photos/#{i}" },
        planMealId: log.plan_meal_id,
        kcal: log.kcal,
        proteinG: log.protein_g.to_f,
        carbsG: log.carbs_g.to_f,
        fatG: log.fat_g.to_f,
        diffKcal: log.plan_meal_kcal && log.kcal - log.plan_meal_kcal,
        items: log.meal_log_items.map { |i| item_dto(i) }
      }
    end
    private_class_method :log_dto

    def self.item_dto(item)
      {
        name: item.name,
        amount: item.amount.to_f,
        unit: item.unit,
        grams: item.grams.to_f,
        kcal: item.kcal || 0,
        proteinG: item.protein_g.to_f,
        carbsG: item.carbs_g.to_f,
        fatG: item.fat_g.to_f,
        foodId: item.food_id,
        estimated: item.estimated
      }
    end
    private_class_method :item_dto

    def self.totals(items)
      {
        kcal: items.sum { |i| i[:kcal] },
        proteinG: items.sum { |i| i[:proteinG] }.round(1),
        carbsG: items.sum { |i| i[:carbsG] }.round(1),
        fatG: items.sum { |i| i[:fatG] }.round(1)
      }
    end
    private_class_method :totals
  end
end
