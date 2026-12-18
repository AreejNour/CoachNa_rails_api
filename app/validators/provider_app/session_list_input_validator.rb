module ProviderApp
  # The request for the sessions list: which dates, and which coach. Every refusal is a 400 "validation failed".
  class SessionListInputValidator
    DEFAULT_DAYS = 14
    MAX_DAYS = 60
    RECENT_DAYS = 7
    # A month's page of a calendar: six weeks, and a day for the clock change.
    MAX_RANGE = 43.days

    # `window`: the dates, as a Range.
    Input = Data.define(:window, :coach_id)

    # The last 7 days and `days` ahead.
    def self.window(days) = RECENT_DAYS.days.ago..days.days.from_now

    def self.call!(params) = new(params).call!

    def initialize(params) = @params = params

    def call!
      Input.new(window: asked_range || self.class.window(days), coach_id: @params[:coachId].presence)
    end

    private

    def days = @params[:days].present? ? @params[:days].to_i.clamp(1, MAX_DAYS) : DEFAULT_DAYS

    # `from` and `to` (ISO, `to` left out), or nil when neither was asked for.
    def asked_range
      return if @params[:from].blank? && @params[:to].blank?

      from, to = [ @params[:from], @params[:to] ].map { Time.iso8601(_1.to_s) }
      CoachApp::Input.invalid! unless from < to && to - from <= MAX_RANGE
      from...to
    rescue ArgumentError
      CoachApp::Input.invalid!
    end
  end
end
