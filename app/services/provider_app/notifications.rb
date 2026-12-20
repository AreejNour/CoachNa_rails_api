module ProviderApp
  # The in-app notifications of a private coach, an academy owner or an academy coach, on the shared
  # `notifications` table (recipient_type "provider", the id of their gym user). Written by Node's enqueuePush and
  # Outbox.push!. Same language, 90 days and paging as the nutrition coach's list. Gyms have none.
  module Notifications
    # What each of the app's "About" filters holds. Anything else shows under "All" only.
    ABOUT = {
      "payments" => %w[package_sold session_sold],
      "reviews" => %w[new_review],
      "team" => %w[coach_joined coach_status document_rejected]
    }.freeze
    SESSIONS = "type LIKE 'session_%' AND type <> 'session_sold' OR type IN ('client_cant_come', 'client_left', 'new_booking')".freeze

    module_function

    # Whether a push to this recipient is kept for the list.
    def kept?(recipient)
      recipient[:type] == "provider" && Provider.joins(:gym_users).where(gym_users: { id: recipient[:id] }).where.not(kind: "gym").exists?
    end

    # filters: about, unread, coach_id, from, to (ISO, `to` left out), q
    def list(user, filters: {}, lang: nil, before: nil)
      CoachApp::Notifications.page(filtered(visible(user), filters), lang: lang, before: before)
    end

    def unread_count(user) = visible(user).where(read_at: nil).count
    def mark_read!(user, id, lang: nil) = CoachApp::Notifications.read!(mine(user), id, lang: lang)
    def mark_all_read!(user) = { updated: mine(user).where(read_at: nil).update_all(read_at: Time.current) }

    def mine(user) = Notification.where(recipient_type: "provider", recipient_id: user.id)
    def visible(user) = mine(user).where("notifications.created_at > ?", CoachApp::Notifications::WINDOW.ago)

    def filtered(scope, f)
      scope = about(scope, f[:about]) if f[:about].present?
      scope = scope.where(read_at: nil) if f[:unread].present?
      scope = scope.where("data->>'coachId' = ?", f[:coach_id].to_s) if f[:coach_id].present?
      scope = scope.where("notifications.created_at >= ?", time(f[:from])) if f[:from].present?
      scope = scope.where("notifications.created_at < ?", time(f[:to])) if f[:to].present?
      return scope if f[:q].to_s.strip.blank?

      sql, binds = Admin::Search.condition(f[:q], names: %w[title title_en body body_en])
      scope.where(sql, binds)
    end

    def about(scope, value)
      return scope.where(SESSIONS) if value == "sessions"

      scope.where(type: ABOUT.fetch(value) { CoachApp::Input.invalid! })
    end

    def time(value)
      Time.iso8601(value.to_s)
    rescue ArgumentError
      CoachApp::Input.invalid!
    end

    private_class_method :mine, :visible, :filtered, :about, :time
  end
end
