# The app language ("ar" or "en") saved on a staff account when the app tells us (Notification service, Task 20).
# Staff of a gym and nutrition coaches are frozen: nothing is saved for them, and asking is not an error.
# On the sign-in routes a missing or invalid value is ignored, so signing in never fails because of it.
module AccountLanguage
  VALUES = %w[ar en].freeze

  # "ar" or "en", or nil for anything else.
  def self.clean(value) = (value if value.is_a?(String) && VALUES.include?(value))

  # What to store for a new account of this place kind.
  def self.for_kind(kind, value) = (clean(value) unless kind == "gym")

  # Sign-in routes: saves it for a gym_user who is not gym staff; ignores everything else. A failed save is
  # logged and never fails the sign-in (its own savepoint keeps an outer transaction usable).
  def self.save_on_sign_in(gym_user, value)
    ActiveRecord::Base.transaction(requires_new: true) { write!(gym_user, clean(value)) }
  rescue ActiveRecord::ActiveRecordError => error
    Rails.logger.warn("[account_language] not saved: #{error.class}")
  end

  def self.write!(gym_user, language)
    return if language.nil? || gym_user.provider.kind == "gym" || gym_user.language == language

    gym_user.update_columns(language: language, updated_at: Time.current)
  end
  private_class_method :write!

  # PUT /provider/me/language: a bad value is a 400. Gym staff succeed and nothing is saved.
  def self.save!(gym_user, value)
    language = clean(value) || raise(ApiError.new(400, "validation failed"))
    write!(gym_user, language)
    language
  end
end
