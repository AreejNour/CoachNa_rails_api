require "test_helper"

class CoachApp::ClientMealsControllerTest < ActionDispatch::IntegrationTest
  JPEG = "\xFF\xD8\xFFmeal".b.freeze

  setup do
    @coach = Coach.create!(phone: uniq_phone, password_hash: "h", full_name: "Coach")
    @client = Client.create!(phone: uniq_phone, password_hash: "h", full_name: "Aya")
    @sub = make_sub(@client, @coach)
  end

  def uniq_phone = "+20#{SecureRandom.random_number(10**10).to_s.rjust(10, '0')}"
  def auth(coach = @coach) = { "Authorization" => "Bearer #{CoachApp::AccessToken.sign(coach.id)}" }
  def data = response.parsed_body["data"]

  def make_sub(client, coach)
    pkg = coach.coach_packages.create!(name: "P", price_piastres: 1000, duration_days: 30, includes: [ "x" ])
    Subscription.create!(
      client: client, coach: coach, package_id: pkg.id, status: "active",
      price_piastres: 1000, commission_percent: 15, commission_piastres: 150,
      starts_at: Time.current, ends_at: 30.days.from_now
    )
  end

  def make_log(date:, slot:, kcal:, source: "text", photo_key: nil, photo_keys: nil, **extra)
    log = MealLog.create!(client: @client, log_date: date, meal_slot: slot, source: source, kcal: kcal,
                          protein_g: 10.5, carbs_g: 20, fat_g: 5, photo_key: photo_key, photo_keys: photo_keys || Array(photo_key),
                          note: "n", **extra)
    MealLogItem.create!(meal_log: log, position: 0, name: "Rice", amount: 1, unit: "cup", grams: 150,
                        kcal: kcal, protein_g: 10.5, carbs_g: 20, fat_g: 5, estimated: true)
    log
  end

  test "meals returns days in Node's shape" do
    log = make_log(date: "2026-12-05", slot: "lunch", kcal: 500, photo_key: "meal-photos/x/y.jpg")
    make_log(date: "2026-12-05", slot: "snack", kcal: 100)

    get "/coach/clients/#{@sub.id}/meals?from=2026-12-01&to=2026-12-07", headers: auth
    assert_response :ok
    day = data["days"].first
    assert_equal %w[date eaten logs targetKcal], day.keys.sort
    assert_equal "2026-12-05", day["date"]
    assert_nil day["targetKcal"]
    assert_equal({ "kcal" => 600, "proteinG" => 21.0, "carbsG" => 40.0, "fatG" => 10.0 }, day["eaten"])
    first = day["logs"].first
    assert_equal %w[carbsG date diffKcal fatG id items kcal note photoUrl photoUrls planMealId proteinG slot source],
                 first.keys.sort
    assert_equal log.id, first["id"]
    assert_equal "/coach/clients/#{@sub.id}/meals/#{log.id}/photo", first["photoUrl"]
    assert_nil day["logs"].last["photoUrl"]
    assert_equal %w[amount carbsG estimated fatG foodId grams kcal name proteinG unit], first["items"].first.keys.sort
  end

  test "day target comes from the latest-updated log and diffKcal from plan_meal_kcal" do
    make_log(date: "2026-12-05", slot: "breakfast", kcal: 300, day_target_kcal: 1800, plan_meal_kcal: 250,
             updated_at: 2.hours.ago)
    make_log(date: "2026-12-05", slot: "lunch", kcal: 500, day_target_kcal: 2000, updated_at: 1.hour.ago)
    get "/coach/clients/#{@sub.id}/meals?from=2026-12-05&to=2026-12-05", headers: auth
    day = data["days"].first
    assert_equal 2000, day["targetKcal"]
    by_slot = day["logs"].index_by { |l| l["slot"] }
    assert_equal 50, by_slot["breakfast"]["diffKcal"]
    assert_nil by_slot["lunch"]["diffKcal"]
  end

  test "meals rejects a bad range" do
    get "/coach/clients/#{@sub.id}/meals?from=2026-01-01&to=2026-12-07", headers: auth
    assert_response :bad_request
    get "/coach/clients/#{@sub.id}/meals?from=nope&to=2026-12-07", headers: auth
    assert_response :bad_request
  end

  test "another coach gets 404 for meals and photo" do
    log = make_log(date: "2026-12-05", slot: "lunch", kcal: 500, photo_key: "meal-photos/x/y.jpg")
    other = Coach.create!(phone: uniq_phone, password_hash: "h", full_name: "Other")

    get "/coach/clients/#{@sub.id}/meals?from=2026-12-01&to=2026-12-07", headers: auth(other)
    assert_response :not_found
    get "/coach/clients/#{@sub.id}/meals/summary", headers: auth(other)
    assert_response :not_found
    get "/coach/clients/#{@sub.id}/meals/#{log.id}/photo", headers: auth(other)
    assert_response :not_found
  end

  test "summary counts on-target days" do
    today = Time.find_zone!("Africa/Cairo").today
    make_log(date: today, slot: "breakfast", kcal: 300, day_target_kcal: 310)
    make_log(date: today - 1, slot: "breakfast", kcal: 300, day_target_kcal: 1000)
    make_log(date: today - 1, slot: "snack", kcal: 400, day_target_kcal: 1000)
    make_log(date: today - 20, slot: "lunch", kcal: 200)

    get "/coach/clients/#{@sub.id}/meals/summary?days=7", headers: auth
    assert_response :ok
    assert_equal %w[avgKcal daysOnTarget daysWithTarget firstLogDate mealsLogged], data.keys.sort
    assert_equal 1, data["daysOnTarget"]
    assert_equal 2, data["daysWithTarget"]
    assert_equal 1, data["daysOnTarget"]
    assert_equal 3, data["mealsLogged"]
    assert_equal 500, data["avgKcal"]
    assert_equal (today - 20).to_s, data["firstLogDate"]
  end

  test "photo streams the stored bytes" do
    key = "meal-photos/#{@client.id}/#{SecureRandom.uuid}.jpg"
    Storage.current.put(key, JPEG, mime_type: "image/jpeg")
    log = make_log(date: "2026-12-05", slot: "lunch", kcal: 500, photo_key: key)

    get "/coach/clients/#{@sub.id}/meals/#{log.id}/photo", headers: auth
    assert_response :ok
    assert_equal JPEG, response.body.b
    assert_equal "image/jpeg", response.media_type

    no_photo = make_log(date: "2026-12-05", slot: "dinner", kcal: 1)
    get "/coach/clients/#{@sub.id}/meals/#{no_photo.id}/photo", headers: auth
    assert_response :not_found
  end

  def photo_log(count, slot: "lunch")
    keys = Array.new(count) { "meal-photos/#{@client.id}/#{SecureRandom.uuid}.jpg" }
    keys.each_with_index { |k, i| Storage.current.put(k, JPEG + i.to_s, mime_type: "image/jpeg") }
    make_log(date: "2026-12-05", slot: slot, kcal: 500, photo_key: keys.first, photo_keys: keys)
  end

  test "lists photoUrls for every photo and keeps photoUrl as the first" do
    log = photo_log(2)
    plain = make_log(date: "2026-12-05", slot: "dinner", kcal: 1)
    get "/coach/clients/#{@sub.id}/meals?from=2026-12-05&to=2026-12-05", headers: auth
    logs = data["days"].first["logs"].index_by { |l| l["id"] }
    base = "/coach/clients/#{@sub.id}/meals/#{log.id}"
    assert_equal [ "#{base}/photos/0", "#{base}/photos/1" ], logs[log.id]["photoUrls"]
    assert_equal "#{base}/photo", logs[log.id]["photoUrl"]
    assert_equal [], logs[plain.id]["photoUrls"]
    assert_nil logs[plain.id]["photoUrl"]
  end

  test "photoUrl is nil when photo_keys is empty even if photo_key is set" do
    log = make_log(date: "2026-12-05", slot: "lunch", kcal: 500, photo_key: "meal-photos/x/y.jpg", photo_keys: [])
    get "/coach/clients/#{@sub.id}/meals?from=2026-12-05&to=2026-12-05", headers: auth
    logs = data["days"].first["logs"].index_by { |l| l["id"] }
    assert_nil logs[log.id]["photoUrl"]
  end

  test "serves a photo by index" do
    log = photo_log(2)
    get "/coach/clients/#{@sub.id}/meals/#{log.id}/photos/1", headers: auth
    assert_response :ok
    assert_equal "#{JPEG}1", response.body.b
  end

  test "404s an index out of range" do
    one = photo_log(1)
    four = photo_log(4, slot: "dinner")
    get "/coach/clients/#{@sub.id}/meals/#{four.id}/photos/4", headers: auth
    assert_response :not_found
    get "/coach/clients/#{@sub.id}/meals/#{four.id}/photos/-1", headers: auth
    assert_response :not_found
    get "/coach/clients/#{@sub.id}/meals/#{one.id}/photos/1", headers: auth
    assert_response :not_found
    get "/coach/clients/#{@sub.id}/meals/#{one.id}/photos/abc", headers: auth
    assert_response :not_found
  end

  test "the old photo route serves the first photo" do
    log = photo_log(2)
    get "/coach/clients/#{@sub.id}/meals/#{log.id}/photo", headers: auth
    assert_response :ok
    assert_equal "#{JPEG}0", response.body.b
  end
end
