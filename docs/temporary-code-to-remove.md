# Temporary Code to Remove

This file tracks legacy, demo, or workaround code that should be cleaned up in a future milestone.

---

## M1 / provider_app

### 1. Duplicate OTP services — extract shared Otp parameterized by account_type

- **Files:** `app/services/provider_app/otp.rb`, `app/services/coach_app/otp.rb`
- **Issue:** `ProviderApp::Otp` is a near-verbatim copy of `CoachApp::Otp` differing only by
  `ACCOUNT_TYPE = "provider"` vs `"coach"`. Logic fixes must currently be mirrored manually.
- **Fix:** Extract a single shared `Otp` service (e.g. `SharedApp::Otp`) that accepts
  `account_type` as a parameter, then alias/delegate from both namespaces.

### 2. `ProviderApp::SignupsController#verify` — inconsistent `email:` / `kind:` splat

- **File:** `app/controllers/provider_app/signups_controller.rb`
- **Issue:** `email:` is passed unconditionally while `kind:` is conditionally splatted via
  `**(params[:kind].present? ? { kind: params[:kind] } : {})`. Both optional params should be
  handled consistently (either both conditional or both unconditional with the service
  tolerating nil).
- **Fix:** Decide on a single convention and apply it to both `email:` and `kind:` in
  `SignupsController#verify` (and mirror in the underlying `Signup.verify` service if needed).
