require "support/weekly_times"

# The academy of WeeklyTimes (an owner who coaches, Sara and Omar, a client), plus what deleting an account reads:
# packages clients still use, sport documents and the owner's documents.
module DeleteAccount
  include WeeklyTimes

  PASSWORD = "Coach@123".freeze
  # The hash of PASSWORD, made once: bcrypt is slow on purpose.
  PASSWORD_HASH = CoachApp::Password.digest(PASSWORD)

  def with_password(*people) = people.each { _1.update_columns(password_hash: PASSWORD_HASH) }

  # A package bought from the place's catalog, with its payment (nil = not paid).
  def package(used: 0, total: 8, sport: "swimming", paid: "paid", ends_at: 30.days.from_now)
    @catalog ||= ProviderPackage.create!(provider: @provider, name: "8 sessions", duration_days: 30, price_piastres: 80_000, session_count: 8, sport: "swimming")
    sub = Subscription.create!(client: @client, partner_type: "training", provider_id: @provider.id, provider_package_id: @catalog.id, status: "active",
                               price_piastres: 80_000, commission_percent: 10, commission_piastres: 8_000, starts_at: 1.day.ago, ends_at: ends_at,
                               sessions_total: total, sessions_used: used, sport: sport)
    Payment.create!(client_id: @client.id, purpose: "subscription", subscription_id: sub.id, amount_piastres: 80_000, provider: "paymob", status: paid, paid_at: Time.current) if paid
    sub
  end

  # Swimming coaches of the test setup already have theirs (test_helper.rb).
  def sport_file(coach, document = SportDocument.active.find_by!(sport: "swimming", name_en: "Lifeguard card"))
    coach.sport_document_files.find_by(sport_document: document) ||
      SportDocumentFile.create!(sport_document: document, provider_id: coach.provider_id, gym_user: coach, file_key: "sport-documents/#{coach.id}.jpg", file_mime: "image/jpeg", status: "approved")
  end

  def document(kind = "id_front") = Document.create!(provider: @provider, kind: kind, file_path: "documents/#{@provider.id}/#{kind}.jpg")

  def load_account(user, now: Time.current) = ProviderApp::DeleteAccountContext.load(user_id: user.id, now: now)
  def account_of(user) = (loaded = load_account(user)) && ProviderApp::DeleteAccountDto.new(loaded)
  def ask_delete(password = PASSWORD, cancel_booked: nil) = ProviderApp::DeleteAccountInputValidator.call!(ActionController::Parameters.new({ password: password, cancelBooked: cancel_booked }.compact))
end
