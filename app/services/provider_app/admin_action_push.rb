module ProviderApp
  # What a provider's owner, and the session's coach, read when a CoachNa admin cancelled, moved or re-coached one of its sessions
  # (SessionNoticeService).
  module AdminActionPush
    TEXT = {
      cancelled: { type: "session_cancelled",
                   title: { ar: "ألغى فريق تمارينو حصتك", en: "Tamareeno admin cancelled your session" } },
      rescheduled: { type: "session_rescheduled",
                     title: { ar: "غيّر فريق تمارينو موعد حصتك", en: "Tamareeno admin moved your session" } },
      coach_changed: { type: "session_coach_changed_by_admin",
                       title: { ar: "غيّر فريق تمارينو مدرب حصتك", en: "Tamareeno admin changed your session's coach" } }
    }.freeze
  end
end
