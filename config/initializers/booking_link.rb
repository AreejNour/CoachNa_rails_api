# Quick book link: a place's booking link is <BOOKING_LINK_BASE><link_slug> (ProviderApp::ProviderJson#linkUrl). A setting,
# so the address follows the domain without an app update. Always ends with "/".
Rails.application.config.x.booking_link_base =
  ENV.fetch("BOOKING_LINK_BASE", "").strip.presence&.then { _1.end_with?("/") ? _1 : "#{_1}/" } || "https://tamareeno.web.app/b/"
