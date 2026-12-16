module Admin
  # An admin manages the weekly schedule (availability rules) of a private coach or academy. Every
  # data rule lives in ProviderApp::AvailabilityRuleParams and ProviderApp::ScheduleRules (shared with
  # the provider API); this controller converts the form into the camelCase hash they expect and turns
  # their ApiErrors into form errors.
  class ProviderScheduleController < BaseController
    include Admin::FormNumbers

    WEEKDAYS = %w[Sunday Monday Tuesday Wednesday Thursday Friday Saturday].freeze
    AUDIENCE_LABELS = { "mixed" => "Mixed", "women" => "Women only", "men" => "Men only", "kids" => "Kids" }.freeze
    KIND_LABELS = { "private" => "Private", "group" => "Group" }.freeze

    INVALID = "Check the values: start before end, group capacity 1 or more, note up to " \
              "#{ProviderApp::AvailabilityRuleParams::NOTE_MAX} characters.".freeze
    FIELD_ERRORS = {
      kind: "Choose private or group.",
      weekday: "Choose a weekday.",
      start_time: "Enter a valid start time, like 18:00.",
      end_time: "Enter a valid end time, like 19:00, after the start time.",
      capacity: "Group capacity must be a whole number from 1 to #{ProviderApp::AvailabilityRuleParams::CAPACITY_MAX}; a private slot has none.",
      member_seats: "Kept seats must be a whole number, 0 or more.",
      audience: "Choose who the slot is for.",
      sport: "Choose a sport from the list.",
      note: "The note can be up to #{ProviderApp::AvailabilityRuleParams::NOTE_MAX} characters."
    }.freeze
    NOT_AT_BRANCH = "This coach doesn't work at that branch. Tick the branch under Coaches first.".freeze
    BRANCH_HIDDEN = "This branch is hidden, so its weekly slots can't be published. Open the branch first, or untick Published to keep this slot as a draft.".freeze
    SPORT_REQUIRED = "This coach teaches several sports. Choose the sport of this slot.".freeze
    SPORT_NOT_TAUGHT = "This coach doesn't teach that sport.".freeze
    NOT_OWNED = "Choose one of this provider's branches and coaches.".freeze

    before_action :load_provider
    before_action :load_rule, only: %i[edit update destroy publish unpublish]

    helper_method :weekday_label, :audience_label, :kind_label

    def index
      @branches = @provider.branches.active.order(:created_at).to_a
      @filter_branch = @branches.find { |b| b.id == params[:branch] } if @provider.kind == "academy"
      rules = @provider.availability_rules.includes(:branch).order(:weekday, :start_time).to_a
      rules = rules.select { |r| r.branch_id == @filter_branch.id } if @filter_branch
      @sections = @provider.kind == "academy" ? academy_sections(rules) : branch_sections(rules)
    end

    def new
      @rule = @provider.availability_rules.new
      @form = { coach_id: params[:coach_id].to_s, branch_id: params[:branch_id].to_s, weekday: "1", start_time: "18:00",
                end_time: "19:00", kind: "group", audience: ProviderApp::ProviderAudience.default_for(@provider), published: "1" }
    end

    def create
      rule = ProviderApp::ScheduleRules.create!(@provider, parse_form)
      redirect_to admin_provider_schedule_path(@provider), notice: "Weekly slot added.#{heads_up(rule)}"
    rescue ApiError => e
      @rule = @provider.availability_rules.new
      render_invalid(:new, e)
    end

    def edit
      r = @rule
      @form = { branch_id: r.branch_id, coach_id: r.coach_id.to_s, weekday: r.weekday.to_s,
                start_time: r.start_time.strftime("%H:%M"), end_time: r.end_time.strftime("%H:%M"), kind: r.kind,
                capacity: r.capacity.to_s, member_seats: (r.member_seats.to_s if r.kind == "group"), audience: r.audience, sport: r.sport, note: r.note, published: r.published ? "1" : "0" }
    end

    def update
      ProviderApp::ScheduleRules.update!(@provider, @rule, parse_form)
      redirect_to admin_provider_schedule_path(@provider), notice: "Weekly slot saved.#{heads_up(@rule)}"
    rescue ApiError => e
      render_invalid(:edit, e)
    end

    def destroy
      ProviderApp::ScheduleRules.destroy!(@provider, @rule)
      redirect_to admin_provider_schedule_path(@provider), notice: "Weekly slot removed."
    end

    def publish
      ProviderApp::ScheduleRules.set_published!(@provider, @rule, true)
      redirect_to admin_provider_schedule_path(@provider), notice: "Weekly slot published.#{heads_up(@rule)}"
    rescue ApiError => e
      why = { "branch is hidden" => "the branch #{@rule.branch.name} is hidden. Open the branch first, then publish this slot.",
              "coach removed" => "this slot's coach was removed. Edit the slot and choose another coach first." }[e.message]
      raise unless why

      redirect_to admin_provider_schedule_path(@provider), alert: "Not published: #{why}"
    end

    def unpublish
      ProviderApp::ScheduleRules.set_published!(@provider, @rule, false)
      redirect_to admin_provider_schedule_path(@provider), notice: "Weekly slot unpublished."
    end

    private

    def weekday_label(day) = WEEKDAYS[day]
    def audience_label(value) = AUDIENCE_LABELS.fetch(value, value.to_s.humanize)
    def kind_label(value) = KIND_LABELS.fetch(value, value.to_s.humanize)

    def load_provider
      @provider = Provider.find(params[:provider_id])
      Admin::ProviderEditing.check!(@provider)
    rescue Admin::ProviderEditing::Error => e
      redirect_to admin_provider_path(@provider), alert: e.message
    end

    def load_rule
      @rule = @provider.availability_rules.find_by(id: params[:id])
      redirect_to admin_provider_path(@provider), alert: "Weekly slot not found." unless @rule
    end

    def form_params
      raw = params[:rule]
      (raw.is_a?(ActionController::Parameters) ? raw : ActionController::Parameters.new)
        .permit(:branch_id, :coach_id, :weekday, :start_time, :end_time, :kind, :capacity, :member_seats, :audience, :sport, :note, :published)
    end

    # Runs the app's AvailabilityRuleParams validation on the form converted to its camelCase hash.
    def parse_form
      p = form_params
      kind = p[:kind].to_s
      attrs = {
        branchId: p[:branch_id].to_s, coachId: (@provider.kind == "academy" ? p[:coach_id].presence : nil),
        kind: kind, weekday: integer(p[:weekday]), startTime: time(p[:start_time]), endTime: time(p[:end_time]),
        capacity: kind == "group" ? integer(p[:capacity]) : nil, memberSeats: (integer(p[:member_seats]) if kind == "group" && p[:member_seats].present?), note: p[:note].to_s,
        published: p[:published] == "1"
      }
      # With one session type the form sends no audience; the service gives the rule that type.
      attrs[:audience] = p[:audience].to_s if p[:audience].present?
      attrs[:sport] = p[:sport].to_s if p[:sport].present?
      ProviderApp::AvailabilityRuleParams.parse(attrs.with_indifferent_access, provider: @provider)
    end

    # <input type="time"> may send HH:MM:SS.
    def time(text)
      value = text.to_s.strip
      value.match?(/\A\d\d:\d\d:\d\d\z/) ? value[0, 5] : value
    end

    def heads_up(rule)
      other = ProviderApp::ScheduleRules.overlap_for(@provider, rule)
      return "" unless other

      " Heads-up: this coach also has a slot on #{weekday_label(other.weekday)} " \
        "#{other.start_time.strftime('%H:%M')}–#{other.end_time.strftime('%H:%M')} at #{other.branch.name}."
    end

    def render_invalid(template, error)
      @form = form_params.to_h.symbolize_keys
      @error = if error.message == "branch is hidden" then BRANCH_HIDDEN
      elsif error.status == 409 then NOT_AT_BRANCH
      elsif error.status == 404 then NOT_OWNED
      elsif error.message == "sport required" then SPORT_REQUIRED
      elsif error.message == "sport not taught" then SPORT_NOT_TAUGHT
      else FIELD_ERRORS.fetch(error.field, INVALID)
      end
      render template, status: :unprocessable_entity
    end

    # Private coach: one section per branch (hidden ones too, so no rule is lost from view).
    def branch_sections(rules)
      by_branch = rules.group_by(&:branch_id)
      @provider.branches.order(:created_at).filter_map do |branch|
        next if branch.status != "active" && by_branch[branch.id].blank?

        { title: branch.status == "active" ? branch.name : "#{branch.name} (hidden)", rules: by_branch[branch.id] || [],
          add_params: { branch_id: branch.id } }
      end
    end

    # Academy: owner (when coaching) first, then coaching members, then rules whose coach is gone.
    def academy_sections(rules)
      owner = @provider.gym_users.owner.first
      coaches = @provider.gym_users.coaching.order(Arel.sql("is_owner DESC"), :created_at).to_a
      shown = coaches.to_set(&:id)
      owner_rules = ->(r) { r.coach_id.nil? || r.coach_id == owner&.id }
      sections = coaches.map do |member|
        mine = member.is_owner ? rules.select(&owner_rules) : rules.select { |r| r.coach_id == member.id }
        { title: member.is_owner ? "#{member.name} (owner)" : member.name, name: member.name, rules: mine,
          add_params: { coach_id: member.is_owner ? "" : member.id } }
      end
      leftover = rules.reject { |r| owner_rules.(r) && shown.include?(owner&.id) || (r.coach_id && shown.include?(r.coach_id)) }
      sections << { title: "Unassigned", rules: leftover, add_params: nil } if leftover.any?
      sections
    end
  end
end
