Rails.application.routes.draw do
  get "/health", to: "health#show"
  post "auth/login", to: "auth#login"
  get "auth/features", to: "features#index"
  post "auth/password-reset/request", to: "password_resets#request_code"
  post "auth/password-reset/confirm", to: "password_resets#confirm"

  get "coach-password/:token", to: "coach_password#edit", as: :coach_password
  post "coach-password/:token", to: "coach_password#update"

  scope path: "coach", module: "coach_app" do
    get "auth/countries", to: "countries#index"
    post "auth/signup/request-otp", to: "signups#request_otp"
    post "auth/signup/check-otp", to: "signups#check_otp"
    post "auth/signup/verify", to: "signups#verify"
    post "auth/login", to: "sessions#login"
    post "auth/refresh", to: "sessions#refresh"
    post "auth/logout", to: "sessions#logout"
    get "me", to: "me#show"
    put "me/email", to: "me#update_email"
    patch "me/password", to: "me#update_password"
    get "home", to: "home#show"
    get "settings/notifications", to: "settings#notifications"
    patch "settings/notifications", to: "settings#update_notifications"
    post "devices", to: "devices#create"
    delete "devices/:token", to: "devices#destroy", constraints: { token: /[^\/]+/ }
    patch "profile", to: "profiles#update"
    get "profile/status", to: "review#status"
    post "profile/submit", to: "review#submit"
    post "profile/documents", to: "documents#create"
    delete "profile/documents/:id", to: "documents#destroy"
    get "profile/documents/:id/file", to: "documents#file"
    get "packages", to: "packages#index"
    post "packages", to: "packages#create"
    patch "packages/:id", to: "packages#update"
    delete "packages/:id", to: "packages#destroy"
    get "questionnaire", to: "questionnaire#index"
    post "questionnaire/questions", to: "questionnaire#create"
    post "questionnaire/questions/bulk", to: "questionnaire#bulk"
    post "questionnaire/import", to: "questionnaire_imports#create"
    patch "questionnaire/questions/:id", to: "questionnaire#update"
    delete "questionnaire/questions/:id", to: "questionnaire#destroy"
    get "clients", to: "clients#index"
    post "clients/mark-seen", to: "clients#mark_seen"
    get "clients/:id", to: "clients#show"
    get "portion-sizes", to: "portion_sizes#show"
    put "portion-sizes", to: "portion_sizes#update"
    get "foods", to: "foods#index"
    post "foods", to: "foods#create"
    patch "foods/:id", to: "foods#update"
    delete "foods/:id", to: "foods#destroy"
    get "subscriptions/:subscription_id/plan", to: "plans#show"
    get "subscriptions/:subscription_id/plan/published", to: "plans#published"
    post "subscriptions/:subscription_id/plan/pdf-link", to: "plans#pdf_link"
    put "subscriptions/:subscription_id/plan/draft", to: "plans#save_draft"
    post "subscriptions/:subscription_id/plan/publish", to: "plans#publish"
    post "subscriptions/:subscription_id/plan/import", to: "plan_imports#create"
    get "reviews", to: "reviews#index"
    get "reviews/photos/:id", to: "reviews#photo"
    get "earnings", to: "earnings#show"
    get "conversations", to: "conversations#index"
    get "conversations/:id/messages", to: "conversations#messages"
    post "conversations/:id/messages", to: "conversations#send_message"
    post "conversations/:id/photo", to: "conversations#send_photo"
    get "clients/:id/answers/:question_id/photo", to: "clients#answer_photo"
    get "clients/:id/meals", to: "clients#meals"
    get "clients/:id/meals/summary", to: "clients#meals_summary"
    get "clients/:id/meals/:log_id/photo", to: "clients#meal_photo"
    get "clients/:id/meals/:log_id/photos/:index", to: "clients#meal_photo"
    get "conversations/:id/messages/:message_id/photo", to: "conversations#photo"
    post "conversations/:id/read", to: "conversations#read"
    get "notifications/unread-count", to: "notifications#unread_count"
    get "notifications", to: "notifications#index"
    post "notifications/read-all", to: "notifications#read_all"
    post "notifications/:id/read", to: "notifications#read"
    get "support/tickets", to: "support#index"
    post "support/tickets", to: "support#create"
    get "support/tickets/:id", to: "support#show"
    post "support/tickets/:id/messages", to: "support#reply"
    post "support/tickets/:id/close", to: "support#close"
    get "support/tickets/:id/messages/:message_id/photos/:index", to: "support#photo"
  end

  # The Node worker, hourly: deletes the accounts whose clients have used what they paid for.
  post "internal/deletions/finish", to: "internal/deletions#finish"

  scope path: "provider", module: "provider_app" do
    post "auth/signup/request-otp", to: "signups#request_otp"
    post "auth/signup/check-otp",   to: "signups#check_otp"
    post "auth/signup/verify",      to: "signups#verify"
    post "auth/login",              to: "sessions#login"
    post "auth/refresh",            to: "sessions#refresh"
    post "auth/logout",             to: "sessions#logout"
    post "auth/activate/request-otp", to: "activations#request_otp"
    post "auth/activate",           to: "activations#activate"
    post   "devices",               to: "devices#create"
    delete "devices/:token",        to: "devices#destroy", constraints: { token: /[^\/]+/ }
    get  "me",                      to: "me#show"
    put  "me/email",                to: "me#update_email"
    put  "me/language",             to: "me#update_language"
    patch "me/password",            to: "me#update_password"
    delete "me",                    to: "me#destroy"
    get "me/deletion",              to: "me#deletion"
    post "me/deletion/keep",        to: "me#keep"
    patch "profile",                to: "profiles#update"
    get   "sports",                 to: "sport_list#index"
    patch "sports",                 to: "sports#update"
    patch "about",                  to: "abouts#update"
    patch "audience",               to: "audiences#update"
    patch "single-prices",          to: "single_prices#update"
    patch "cancel-rules",           to: "cancel_rules#update"
    patch "coach-visibility",       to: "coach_visibility#update"
    patch "schedule-by",            to: "schedule_by#update"
    patch "packages-by",            to: "packages_by#update"
    get   "age-rules",              to: "age_rules#show"
    put   "age-rules",              to: "age_rules#update"
    patch  "coach-details",        to: "coach_details#update"
    get    "coaches",              to: "coaches#index"
    post   "coaches",              to: "coaches#create"
    patch  "coaches/:id",          to: "coaches#update"
    delete "coaches/:id",          to: "coaches#destroy"
    get    "sport-documents",      to: "sport_documents#index"
    post   "coaches/:id/sport-documents/:document_id/file", to: "sport_documents#create"
    get    "coaches/:id/sport-document-files/:file_id", to: "sport_documents#file"
    post   "coaches/:id/send",     to: "sport_documents#send_again"
    patch  "social-links",         to: "social_links#update"
    get  "profile/status",          to: "review#status"
    post "profile/submit",          to: "review#submit"
    get  "packages",                to: "packages#index"
    post "packages",                to: "packages#create"
    patch "packages/:id",           to: "packages#update"
    delete "packages/:id",          to: "packages#destroy"
    get    "branches",              to: "branches#index"
    post   "branches",              to: "branches#create"
    patch  "branches/:id",          to: "branches#update"
    delete "branches/:id",          to: "branches#destroy"
    post   "branches/:id/open",     to: "branches#open"
    patch  "branches/:id/single-prices", to: "branch_single_prices#update"
    get    "availability",          to: "availability_rules#index"
    put    "availability/sessions", to: "availability_rules#sessions"
    get    "slots",                 to: "slots#index"
    get    "slots/preview",         to: "slots#preview"
    get    "slots/private_clients", to: "slots#private_clients"
    get    "sessions",              to: "booked_sessions#index"
    get    "sessions/needs-coach",  to: "needs_coach#index"
    post   "sessions/:slot_id/cancel", to: "session_cancellations#create"
    post   "sessions/:slot_id/finish", to: "session_finishes#create"
    put    "sessions/:slot_id/reopen", to: "session_reopens#update" # C: open times
    post   "sessions/:slot_id/cancel_leaving", to: "session_cancellations#leaving"
    get    "sessions/:slot_id/move_check", to: "session_reschedules#check"
    get    "sessions/:slot_id/busy", to: "session_reschedules#busy"
    post   "sessions/:slot_id/reschedule", to: "session_reschedules#create"
    get    "sessions/:slot_id/coaches", to: "session_coaches#index"
    post   "sessions/:slot_id/coach", to: "session_coaches#create"
    post   "sessions/:slot_id/new-coach", to: "session_coaches#create_new"
    get    "sessions/history",       to: "booked_sessions#history"
    get    "sessions/:slot_id",      to: "booked_sessions#show"
    get    "replacements", to: "replacements#index"
    post   "replacements/:id/accept", to: "replacements#accept"
    post   "replacements/:id/decline", to: "replacements#decline"
    post   "replacements/:id/withdraw", to: "replacements#withdraw"
    post   "slots",                 to: "slots#create"
    delete "slots/:id",             to: "slots#destroy"
    get    "staff",                 to: "staff#index"
    get    "documents",             to: "documents#index"
    post   "documents",             to: "documents#create"
    delete "documents/:id",         to: "documents#destroy"
    get    "documents/:id/file",    to: "documents#file"
    # A 5-minute link to one document file, for the phone to open a PDF without the sign-in header.
    post   "documents/:id/file-link", to: "documents#file_link"
    get    "document-files",        to: "document_files#show"
    get    "photos",                to: "photos#index"
    post   "photos",                to: "photos#create"
    delete "photos/:id",            to: "photos#destroy"
    post   "photos/:id/cover",      to: "photos#cover"
    get    "photos/:id/file",       to: "photos#file"
    get    "reviews",               to: "reviews#index"
    get    "payments",              to: "payments#index"
    get    "payments/:id",          to: "payments#show"
    get    "results",               to: "results#show"
    get    "results/coaches/:id",   to: "results#coach"
    get    "home-banners",          to: "home_banners#index"
    get    "notifications/unread-count", to: "notifications#unread_count"
    get    "notifications",         to: "notifications#index"
    post   "notifications/read-all", to: "notifications#read_all"
    post   "notifications/:id/read", to: "notifications#read"
    get    "chats",                 to: "chats#index"
    get    "chats/:client_id/messages", to: "chats#messages"
    post   "chats/:client_id/messages", to: "chats#send_message"
    get    "chats/:client_id/messages/:message_id/photo", to: "chats#photo"
    post   "chats/:client_id/read", to: "chats#read"
    post   "chats/:client_id/block", to: "chats#block"
    delete "chats/:client_id/block", to: "chats#unblock"
    post   "reports",               to: "reports#create"
  end

  # Admin panel (server-rendered, session-authed): module `admin`, path `/admin`.
  scope path: "admin", module: "admin", as: "admin" do
    get "login", to: "sessions#new", as: :login
    post "login", to: "sessions#create"
    delete "logout", to: "sessions#destroy", as: :logout
    get "", to: "overview#index", as: :root
    get "features", to: "features#index", as: :features
    patch "features/sports/:sport", to: "features#update_sport", as: :feature_sport
    patch "features/:key", to: "features#update", as: :feature
    get "coaches", to: "coaches#index", as: :coaches
    get "coaches/new", to: "coaches#new", as: :new_coach
    post "coaches", to: "coaches#create"
    get "coaches/:id", to: "coaches#show", as: :coach
    get "coaches/:id/edit", to: "coaches#edit", as: :edit_coach
    patch "coaches/:id", to: "coaches#update"
    get "coaches/:id/documents/:document_id", to: "coaches#document", as: :coach_document
    post "coaches/:id/documents/:document_id/approve", to: "coaches#approve_document", as: :approve_coach_document
    post "coaches/:id/documents/:document_id/needs-replacement", to: "coaches#document_needs_replacement",
                                                                 as: :needs_replacement_coach_document
    post "coaches/:id/approve", to: "coaches#approve", as: :approve_coach
    post "coaches/:id/request-changes", to: "coaches#request_changes", as: :request_changes_coach
    post "coaches/:id/reject", to: "coaches#reject", as: :reject_coach
    post "coaches/:id/suspend", to: "coaches#suspend", as: :suspend_coach
    post "coaches/:id/reactivate", to: "coaches#reactivate", as: :reactivate_coach
    post "coaches/:id/deactivate", to: "coaches#deactivate", as: :deactivate_coach
    post "coaches/:id/details", to: "coaches#update_details", as: :edit_details_coach
    post "coaches/:id/send-password-email", to: "coaches#send_password_email", as: :send_password_email_coach
    scope "coaches/:coach_id", as: :coach do
      resources :packages, controller: "coach_packages", only: %i[new create edit update] do
        post :deactivate, on: :member
        post :reactivate, on: :member
      end
      resources :questions, controller: "coach_questions", only: %i[new create edit update] do
        post :archive, on: :member
        post :move, on: :member
      end
    end
    get "reviews", to: "reviews#index", as: :reviews
    get "reviews/:id", to: "reviews#show", as: :review
    get "reviews/:id/photos/:photo_id", to: "reviews#photo", as: :review_photo
    post "reviews/:id/approve", to: "reviews#approve", as: :approve_review
    post "reviews/:id/reject", to: "reviews#reject", as: :reject_review
    get "subscriptions", to: "subscriptions#index", as: :subscriptions
    get "subscriptions/:id", to: "subscriptions#show", as: :subscription
    get "reports", to: "reports#index", as: :reports
    post "reports/:id/decide", to: "reports#decide", as: :decide_report
    get "reports/:id/photo", to: "reports#photo", as: :report_photo
    get "chats", to: "chats#index", as: :chats
    get "chats/:id", to: "chats#show", as: :chat
    get "chats/:id/messages/:message_id/photo", to: "chats#photo", as: :chat_message_photo
    get "provider-chats", to: "provider_chats#index", as: :provider_chats
    get "provider-chats/:id", to: "provider_chats#show", as: :provider_chat
    get "provider-chats/:id/messages/:message_id/photo", to: "provider_chats#photo", as: :provider_chat_message_photo
    get "support", to: "support#index", as: :support_tickets
    get "support/:id", to: "support#show", as: :support_ticket
    post "support/:id/reply", to: "support#reply", as: :reply_support_ticket
    post "support/:id/status", to: "support#status", as: :support_status
    get "support/:id/messages/:message_id/photos/:index", to: "support#photo", as: :support_ticket_photo
    post "payments/:payment_id/refunds", to: "payment_refunds#create", as: :payment_refunds
    get "clients", to: "clients#index", as: :clients
    get "group-purchases", to: "group_purchases#index", as: :group_purchases
    get "group-purchases/:id", to: "group_purchases#show", as: :group_purchase
    get "clients/:id", to: "clients#show", as: :client
    post "clients/:id/suspend", to: "clients#suspend", as: :suspend_client
    post "clients/:id/reactivate", to: "clients#reactivate", as: :reactivate_client
    post "clients/:id/deactivate", to: "clients#deactivate", as: :deactivate_client
    get "coach-approvals", to: "coach_approvals#index", as: :coach_approvals
    get "coach-approvals/:id", to: "coach_approvals#show", as: :coach_approval
    post "coach-approvals/:id/approve", to: "coach_approvals#approve", as: :approve_coach_approval
    post "coach-approvals/:id/reject", to: "coach_approvals#reject", as: :reject_coach_approval
    post "coach-approvals/:id/documents/:document_id/file", to: "coach_approvals#add_file", as: :coach_approval_document_file
    get "coach-approvals/:id/files/:file_id", to: "coach_approvals#file", as: :coach_approval_file
    post "coach-approvals/:id/files/:file_id/approve", to: "coach_approvals#approve_file", as: :approve_coach_approval_file
    post "coach-approvals/:id/files/:file_id/reject", to: "coach_approvals#reject_file", as: :reject_coach_approval_file
    get "providers", to: "providers#index", as: :providers
    get "providers/new", to: "providers#new", as: :new_provider
    post "providers", to: "providers#create"
    get "providers/:id", to: "providers#show", as: :provider
    patch "providers/:id/owner", to: "providers#update_owner", as: :provider_owner
    get "providers/:id/:tab", to: "providers#show", as: :provider_tab,
                              constraints: { tab: /branches|coaches|packages|photos|documents|settings|reviews/ }
    post "providers/:id/owner/invite", to: "providers#resend_owner_invite", as: :provider_owner_invite
    post "providers/:id/documents", to: "providers#add_document", as: :provider_documents
    patch "providers/:id/audience", to: "providers#update_audience", as: :provider_audience
    patch "providers/:id/coach-details", to: "providers#update_coach_details", as: :provider_coach_details
    patch "providers/:id/cancel-rules", to: "providers#update_cancel_rules", as: :provider_cancel_rules
    patch "providers/:id/coach-visibility", to: "providers#update_coach_visibility", as: :provider_coach_visibility
    patch "providers/:id/schedule-by", to: "providers#update_schedule_by", as: :provider_schedule_by
    patch "providers/:id/packages-by", to: "providers#update_packages_by", as: :provider_packages_by
    patch "providers/:id/age-rules", to: "providers#update_age_rules", as: :provider_age_rules
    patch "providers/:id/single-prices", to: "providers#update_single_prices", as: :provider_single_prices
    post "providers/:id/approve", to: "providers#approve", as: :approve_provider
    post "providers/:id/request-changes", to: "providers#request_changes", as: :request_changes_provider
    post "providers/:id/reject", to: "providers#reject", as: :reject_provider
    post "providers/:id/suspend", to: "providers#suspend", as: :suspend_provider
    post "providers/:id/reactivate", to: "providers#reactivate", as: :reactivate_provider
    post "providers/:id/deactivate", to: "providers#deactivate", as: :deactivate_provider
    get "providers/:id/documents/:document_id", to: "providers#document", as: :provider_document
    post "providers/:id/documents/:document_id/approve", to: "providers#approve_document", as: :approve_provider_document
    post "providers/:id/documents/:document_id/reject", to: "providers#reject_document", as: :reject_provider_document
    scope "providers/:provider_id", as: :provider do
      resources :packages, controller: "provider_packages", only: %i[new create edit update] do
        post :archive, on: :member
      end
      resources :branches, controller: "provider_branches", only: %i[new create show edit update] do
        post :hide, on: :member
        post :restore, on: :member
      end
      patch "branches/:id/single-prices", to: "provider_branches#update_single_prices", as: :branch_single_prices
      resources :photos, controller: "provider_photos", only: %i[create destroy] do
        member do
          get :image
          post :cover
        end
      end
      resources :coaches, controller: "provider_coaches", only: %i[new create edit update] do
        post :remove, on: :member
      end
      get "schedule", to: "provider_schedule#index", as: :schedule
      get "sessions", to: "provider_sessions#index", as: :sessions
      get "sessions/new", to: "provider_sessions#new", as: :new_session
      post "sessions", to: "provider_sessions#create"
      get "sessions/:slot_id", to: "provider_sessions#show", as: :session, constraints: { slot_id: /[0-9a-f-]{36}/ }
      post "sessions/:slot_id/attendance/:booking_id", to: "provider_sessions#mark", as: :session_attendance
      get "coaches/:coach_id/reassign", to: "coach_reassign#show", as: :coach_reassign
      post "coaches/:coach_id/reassign/give_all", to: "coach_reassign#give_all", as: :coach_reassign_give_all
      get "sessions/:slot_id/time", to: "provider_sessions#time", as: :session_time
      post "sessions/:slot_id/time", to: "provider_sessions#update_time"
      get "sessions/:slot_id/coach", to: "provider_sessions#coach", as: :session_coach
      post "sessions/:slot_id/coach", to: "provider_sessions#update_coach"
      post "sessions/:slot_id/new-coach", to: "provider_sessions#add_coach", as: :session_new_coach
      get "sessions/:slot_id/cancel", to: "provider_sessions#cancel", as: :session_cancel
      post "sessions/:slot_id/cancel", to: "provider_sessions#confirm_cancel"
      post "sessions/:slot_id/finish", to: "provider_sessions#finish", as: :session_finish
      resources :rules, controller: "provider_schedule", only: %i[new create edit update destroy] do
        post :publish, on: :member
        post :unpublish, on: :member
      end
    end
    get "bookings", to: "training_bookings#index", as: :bookings
    get "provider-reviews", to: "provider_reviews#index", as: :provider_reviews
    post "provider-reviews/:id/hide", to: "provider_reviews#hide", as: :hide_provider_review
    post "provider-reviews/:id/show", to: "provider_reviews#show_again", as: :show_provider_review
    get "bookings/:id", to: "training_bookings#show", as: :booking
    get "money", to: "money#index", as: :money
    post "money/:payment_id/not-double", to: "money#not_double", as: :money_not_double
    resources :promo_codes, path: "promo-codes", only: %i[index new create show edit update] do
      post :deactivate, on: :member
    end
    get "sport-photos", to: redirect("/admin/sports", status: 302), as: :sport_photos
    get "sport-documents", to: redirect("/admin/sports", status: 302), as: :sport_documents_index
    resources :sport_photos, path: "sport-photos", only: %i[update destroy] do
      get :image, on: :member
    end
    resources :sport_documents, path: "sport-documents", only: %i[new create edit update destroy]
    resources :sports, only: %i[index new create show update], param: :key
    resources :home_banners, path: "home-banners", only: %i[index new create edit update destroy] do
      member do
        get :image
        post :toggle
        post :move_up
        post :move_down
      end
    end
  end

  # Last, so every unknown path gets a 404 in the API's envelope.
  match "/", to: "application#route_not_found", via: :all
  match "*path", to: "application#route_not_found", via: :all, format: false
end
