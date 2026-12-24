module Admin
  # An admin manages the weekly schedule (availability rules) of a private coach or academy. Saving
  # goes through ChangeWeeklyTimeOrchestrator; this controller turns its ApiErrors into form errors.
  class ProviderScheduleController < BaseController
    WEEKDAYS = %w[Sunday Monday Tuesday Wednesday Thursday Friday Saturday].freeze
    AUDIENCE_LABELS = { "mixed" => "Mixed", "women" => "Women only", "men" => "Men only", "kids" => "Kids" }.freeze
    KIND_LABELS = { "private" => "Private", "group" => "Group" }.freeze
    # D1: the form's "Who is it for" choices; women is split into the group and the whole pool. [value, label, audience offered].
    AUDIENCE_CHOICES = [ %w[mixed Mixed mixed], [ "women", "Women-only group", "women" ], [ WeeklyTimeInputValidator::WOMEN_POOL, "Women-only pool", "women" ],
                         [ "men", "Men only", "men" ], %w[kids Kids kids] ].freeze

    INVALID = "Check the values: start before end, group capacity 1 or more, note up to " \
              "#{WeeklyTimeInputValidator::NOTE_MAX} characters.".freeze
    FIELD_ERRORS = {
      kind: "Choose private or group.",
      weekday: "Choose a weekday.",
      start_time: "Enter a valid start time, like 18:00.",
      end_time: "Enter a valid end time, like 19:00, after the start time.",
      capacity: "Group capacity must be a whole number from 1 to #{WeeklyTimeInputValidator::CAPACITY_MAX}; a private slot has none.",
      member_seats: "Kept seats must be a whole number, 0 or more.",
      audience: "Choose who the slot is for.",
      sport: "Choose a sport from the list.",
      whole_place: ProviderApp::PlaceFacts::WHOLE_PLACE_NOT_WOMEN,
      covered: ProviderApp::PlaceFacts::COVERED_NOT_SWIMMING,
      note: "The note can be up to #{WeeklyTimeInputValidator::NOTE_MAX} characters."
    }.freeze
    NOT_AT_BRANCH = "This coach doesn't work at that branch. Tick the branch under Coaches first.".freeze
    BRANCH_HIDDEN = "This branch is hidden, so its weekly slots can't be published. Open the branch first, or untick Published to keep this slot as a draft.".freeze
    SPORT_REQUIRED = "This coach teaches several sports. Choose the sport of this slot.".freeze
    SPORT_NOT_TAUGHT = "This coach doesn't teach that sport.".freeze
    NOT_OWNED = "Choose one of this provider's branches and coaches.".freeze
    SLOT_NOT_FOUND = "Weekly slot not found.".freeze
    SOMEONE_ELSE_SAVED = "This slot was changed by someone else. Try again.".freeze

    before_action :load_provider
    before_action :load_rule, only: %i[edit update destroy publish unpublish]
    before_action :not_academy_wide, except: %i[index]

    # Sets (S-Q5, owner 2026-12-24).
    COACH_TWICE = "This coach is already in another session of this time. Pick another coach, or Decide later.".freeze
    SET_TIME = "A session of a time with several sessions keeps the time's branch, day, start, end and sport.".freeze
    SET_FULL = "A time has 20 sessions at once at most.".freeze
    SET_CHANGED = "This time's sessions changed meanwhile. Open the weekly schedule again.".freeze
    SET_ERRORS = { "coach twice" => COACH_TWICE, "set time" => SET_TIME, "set full" => SET_FULL, "not in this set" => SET_CHANGED, "set not found" => SET_CHANGED }.freeze

    helper_method :weekday_label, :audience_label, :kind_label, :rule_audience_label, :swimming_place?, :schedule_items, :rule_text

    def index
      @branches = @provider.branches.active.order(:created_at).to_a
      @filter_branch = @branches.find { |b| b.id == params[:branch] } if @provider.kind == "academy"
      rules = @provider.availability_rules.includes(:branch, :sport, :coach).order(:weekday, :start_time).to_a
      rules = rules.select { |r| r.branch_id == @filter_branch.id } if @filter_branch
      # A4: per branch or per academy the times have no coach: shown by branch. Sets: per coach, a time with several sessions at
      # once (each its own coach) is shown whole, by branch, after the coaches.
      @sections = if @provider.kind == "academy" && @provider.schedule_by == "coach"
        in_sets, alone = rules.partition { set_of(_1, rules) }
        academy_sections(alone) + branch_sections(in_sets, titled: "%s · sessions at once", only_used: true)
      else
        branch_sections(rules)
      end
    end

    def new
      @rule = @provider.availability_rules.new
      @form = { coach_id: params[:coach_id].to_s, branch_id: params[:branch_id].to_s, weekday: "1", start_time: "18:00",
                end_time: "19:00", kind: "group", audience: ProviderApp::ProviderAudience.default_for(@provider), published: "1" }
      add_to_set(params[:set_id]) if params[:set_id].present?
    end

    def create
      saved = change(:create, input: form_input)
      redirect_to admin_provider_schedule_path(@provider), notice: "Weekly slot added.#{heads_up(saved)}"
    rescue ApiError => e
      @rule = @provider.availability_rules.new
      render_invalid(:new, e)
    end

    def edit
      r = @rule
      # The form names the owner "" (A4: their own times carry their id).
      @form = { branch_id: r.branch_id, coach_id: (r.coach_id == @provider.owner&.id ? "" : r.coach_id.to_s), weekday: r.weekday.to_s,
                start_time: r.start_time.strftime("%H:%M"), end_time: r.end_time.strftime("%H:%M"), kind: r.kind,
                capacity: r.capacity.to_s, member_seats: (r.member_seats.to_s if r.kind == "group"), audience: (ProviderApp::PlaceFacts.of(r)[:whole_place] ? WeeklyTimeInputValidator::WOMEN_POOL : r.audience), sport: r.sport_key, note: r.note, published: r.published ? "1" : "0",
                covered: ProviderApp::PlaceFacts.of(r)[:covered] ? "1" : "0",
                at_once: "1", client_chooses: (r.kinds.size > 1 ? "1" : "0"), open_audiences: (r.audiences.size > 1 ? r.audiences : []) }
      set_id, = ProviderApp::SessionSets.of(r)
      return unless set_id

      @form.merge!(set_id: set_id, set_with: siblings(r).map(&:id))
      @form[:coach_id] = WeeklyTimeInputValidator::DECIDE_LATER if r.coach_id.nil? && @provider.kind == "academy"
    end

    def update
      saved = change(:update, input: form_input)
      redirect_to admin_provider_schedule_path(@provider), notice: "Weekly slot saved.#{heads_up(saved)}"
    rescue ApiError => e
      e.message == "weekly time not found" ? slot_not_found : render_invalid(:edit, e)
    end

    def destroy
      change(:destroy)
      redirect_to admin_provider_schedule_path(@provider), notice: "Weekly slot removed."
    rescue ApiError => e
      not_changed(e)
    end

    def publish
      saved = change(:publish)
      redirect_to admin_provider_schedule_path(@provider), notice: "Weekly slot published.#{heads_up(saved)}"
    rescue ApiError => e
      why = { "branch is hidden" => "the branch #{@rule.branch.name} is hidden. Open the branch first, then publish this slot.",
              "coach removed" => "this slot's coach was removed. Edit the slot and choose another coach first." }[e.message]
      return not_changed(e) unless why

      redirect_to admin_provider_schedule_path(@provider), alert: "Not published: #{why}"
    end

    def unpublish
      change(:unpublish)
      redirect_to admin_provider_schedule_path(@provider), notice: "Weekly slot unpublished."
    rescue ApiError => e
      not_changed(e)
    end

    private

    # Sets: "Add a session to this time": the form starts as the time is (branch, day, start, end, sport), with no coach yet.
    def add_to_set(set_id)
      rows = @provider.availability_rules.includes(:sport).where(set_id: set_id).order(:set_place).to_a
      return redirect_to(admin_provider_schedule_path(@provider), alert: SET_CHANGED) if rows.empty?

      first = rows.first
      @form.merge!(branch_id: first.branch_id, weekday: first.weekday.to_s, start_time: first.start_time.strftime("%H:%M"), end_time: first.end_time.strftime("%H:%M"),
                   sport: first.sport_key, set_id: set_id, set_with: rows.map(&:id), at_once: "1",
                   coach_id: (@provider.kind == "academy" ? WeeklyTimeInputValidator::DECIDE_LATER : ""))
    end

    # The other sessions of a rule's set (at its branch), from the database.
    def siblings(rule) = @provider.availability_rules.where(branch_id: rule.branch_id, set_id: rule.set_id).where.not(id: rule.id).to_a

    # The rows of a rule's set among `rules` (same branch, set and day), when it has two sessions or more; nil otherwise (a time
    # with one session, or a set with one session left, which is a normal weekly slot).
    def set_of(rule, rules)
      set_id, = ProviderApp::SessionSets.of(rule)
      return unless set_id

      rows = rules.select { ProviderApp::SessionSets.of(_1).first == set_id && _1.branch_id == rule.branch_id && _1.weekday == rule.weekday }
      rows.sort_by { [ _1.set_place, _1.id ] } if rows.map(&:set_place).uniq.size > 1
    end

    # A section's list: each rule alone, or a set's sessions together ({ set: rows }) where its first one is listed.
    def schedule_items(rules)
      rules.filter_map do |rule|
        rows = set_of(rule, rules)
        next { rule: rule } unless rows
        next unless rows.first.id == rule.id

        { set: rows }
      end
    end

    # One line of the list, as before; `in_set`: a session of a set, whose day, time and sport the box says once.
    def rule_text(rule, in_set: false)
      kind = rule.has_attribute?(:kinds) && rule.kinds.size > 1 ? "Private or group" : kind_label(rule.kind)
      seats = " (#{rule.capacity}#{" + #{rule.member_seats} for own members" if rule.member_seats.positive?})" if rule.kind == "group" && rule.capacity && !(rule.has_attribute?(:kinds) && rule.kinds.size > 1)
      coach = rule.coach ? " · Coach #{rule.coach.name}" : (" · Decide later" if @provider.kind == "academy")
      where = "#{rule.branch.name}#{' (hidden)' if @provider.kind == 'academy' && rule.branch.status != 'active'}"
      head = in_set ? "" : "#{weekday_label(rule.weekday)} #{rule.start_time.strftime('%H:%M')}–#{rule.end_time.strftime('%H:%M')} · "
      tail = in_set ? "" : "#{" · #{rule.sport.name_en}" if rule.sport} · #{where}"
      "#{head}#{kind}#{seats} · #{rule_audience_label(rule)}#{coach if in_set}#{tail} · #{rule.published ? 'Published' : 'Draft'}"
    end

    def weekday_label(day) = WEEKDAYS[day]
    def audience_label(value) = AUDIENCE_LABELS.fetch(value, value.to_s.humanize)
    def kind_label(value) = KIND_LABELS.fetch(value, value.to_s.humanize)

    # D1: the list says which women-only kind a time is, and a covered pool.
    def rule_audience_label(rule)
      facts = ProviderApp::PlaceFacts.of(rule)
      label = rule.audience == "women" ? (facts[:whole_place] ? "Women-only pool" : "Women-only group") : audience_label(rule.audience)
      label = open_label(rule) || label
      facts[:covered] ? "#{label} · Covered pool" : label
    end

    # C: what an open time leaves to its first bookings (kinds, audiences) and its group size; nil for a fixed time.
    def open_label(rule)
      return unless rule.has_attribute?(:kinds) && (rule.open? || rule.at_once > 1)

      parts = []
      parts << "Client chooses#{" (group of #{rule.group_size})" if rule.group_size}" if rule.kinds.size > 1
      parts << "First booking decides: #{rule.audiences.map { audience_label(_1) }.join(" / ")}" if rule.audiences.size > 1
      parts << (rule.audiences.size > 1 ? nil : audience_label(rule.audiences.first))
      parts << "#{rule.at_once} at once" if rule.at_once > 1
      parts.compact.join(" · ")
    end

    # The Covered pool box is offered where swimming is one of the place's sports.
    def swimming_place? = Sport.where(id: ProviderApp::SessionSport.package_choices(@provider)).exists?(key: ProviderApp::PlaceFacts::SWIMMING)

    def load_provider
      @provider = Provider.find(params[:provider_id])
      Admin::ProviderEditing.check!(@provider)
    rescue Admin::ProviderEditing::Error => e
      redirect_to admin_provider_path(@provider), alert: e.message
    end

    def load_rule
      @rule = @provider.availability_rules.find_by(id: params[:id])
      slot_not_found unless @rule
    end

    def slot_not_found = redirect_to(admin_provider_path(@provider), alert: SLOT_NOT_FOUND)

    # A4 (lead's ruling 2026-12-23): an academy-wide timetable is one linked copy per branch, changed together from the coach app's
    # academy-wide save; changing one copy here would split it.
    ACADEMY_WIDE = "This academy has one timetable for every branch: change it in the coach app.".freeze
    def not_academy_wide
      redirect_to admin_provider_schedule_path(@provider), alert: ACADEMY_WIDE if @provider.kind == "academy" && @provider.schedule_by == "academy"
    end

    def change(action, input: nil) = ChangeWeeklyTimeOrchestrator.call(provider: @provider, action: action, time: @rule, input: input)

    # Without a form to show it on: removed, or changed again and again, by someone else meanwhile.
    def not_changed(error)
      return slot_not_found if error.message == "weekly time not found"
      raise error unless error.message == "schedule changed, try again"

      redirect_to admin_provider_schedule_path(@provider), alert: SOMEONE_ELSE_SAVED
    end

    def form_params
      raw = params[:rule]
      (raw.is_a?(ActionController::Parameters) ? raw : ActionController::Parameters.new)
        .permit(:branch_id, :coach_id, :weekday, :start_time, :end_time, :kind, :capacity, :member_seats, :audience, :sport, :note, :published, :covered,
                :at_once, :client_chooses, :set_id, open_audiences: [], set_with: []) # C: the open part; sets: the set
    end

    # A4: only an academy timetabled per coach chooses a coach on a weekly time.
    def form_input = WeeklyTimeInputValidator.call!(form_params, academy: @provider.kind == "academy" && @provider.schedule_by == "coach")

    def heads_up(saved)
      other = saved.other_time
      return "" unless other

      " Heads-up: this coach also has a slot on #{weekday_label(other.weekday)} " \
        "#{other.start_time.strftime('%H:%M')}–#{other.end_time.strftime('%H:%M')} at #{saved.other_branch.name}."
    end

    def render_invalid(template, error)
      @form = form_params.to_h.symbolize_keys
      @error = if SET_ERRORS.key?(error.message) then SET_ERRORS[error.message]
      elsif error.message == "start taken" then "There is already a time at #{weekday_label(error.extra[:weekday])} #{error.extra[:start]}. Add a session to it instead."
      elsif error.message == "branch is hidden" then BRANCH_HIDDEN
      elsif error.message == "schedule changed, try again" then SOMEONE_ELSE_SAVED
      elsif error.status == 409 then NOT_AT_BRANCH
      elsif error.status == 404 then NOT_OWNED
      elsif error.message == "sport required" then SPORT_REQUIRED
      elsif error.message == "sport not taught" then SPORT_NOT_TAUGHT
      else FIELD_ERRORS.fetch(error.field, INVALID)
      end
      render template, status: :unprocessable_entity
    end

    # Private coach: one section per branch (hidden ones too, so no rule is lost from view).
    # `titled`: the section's title, around the branch's name. `only_used`: no section for a branch with none of `rules`.
    def branch_sections(rules, titled: "%s", only_used: false)
      by_branch = rules.group_by(&:branch_id)
      @provider.branches.order(:created_at).filter_map do |branch|
        next if (branch.status != "active" || only_used) && by_branch[branch.id].blank?

        name = branch.status == "active" ? branch.name : "#{branch.name} (hidden)"
        { title: format(titled, name), rules: by_branch[branch.id] || [], add_params: ({ branch_id: branch.id } unless only_used) }
      end
    end

    # Academy: owner (when coaching) first, then coaching members, then rules whose coach is gone.
    def academy_sections(rules)
      owner = @provider.gym_users.owner.first
      coaches = @provider.gym_users.coaching.order(Arel.sql("is_owner DESC"), :created_at).to_a
      shown = coaches.to_set(&:id)
      owner_rules = ->(r) { r.coach_id == owner&.id } # A4: no coach is nobody's at an academy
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
