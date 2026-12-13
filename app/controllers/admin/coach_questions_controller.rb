module Admin
  # An admin manages a coach's intake questions for them. Every rule (types, option limits,
  # ownership, ordering) lives in CoachApp::Questions; this controller converts the form (options one
  # per line), turns ApiErrors into form errors, and tells the coach once per throttle window.
  class CoachQuestionsController < BaseController
    INVALID = "Check the values: question 1-200 characters; choice questions need 2-20 different " \
              "options (one per line, up to 120 characters each); other types take no options.".freeze

    FIELD_ERRORS = {
      type: "Choose a question type.",
      label: "The question must be 1-200 characters.",
      options: "Choice questions need 2-20 different options (one per line, up to 120 characters each); " \
               "other types take no options."
    }.freeze

    before_action :load_coach
    before_action :load_question, only: %i[edit update archive move]

    def new
      @question = QuestionnaireQuestion.new
      @form = { type: "text", required: "1" }
    end

    def create
      save(:new) { CoachApp::Questions.create!(@coach, create_attributes) }
    end

    def edit
      @form = saved_form
    end

    def update
      save(:edit) { CoachApp::Questions.update!(@coach, @question.id, update_attributes) }
    end

    def archive
      change("Question archived.") { CoachApp::Questions.archive!(@coach, @question.id) }
    end

    def move
      direction = params[:direction].to_s
      return redirect_to(intake_tab, alert: "Couldn't move that question.") unless %w[up down].include?(direction)

      moved = ActiveRecord::Base.transaction do
        CoachApp::Questions.move!(@coach, @question.id, direction).tap do |swapped|
          Admin::CoachContentNotice.notify!(@coach, :intake) if swapped
        end
      end
      moved ? redirect_to(intake_tab, notice: "Question moved.") : redirect_to(intake_tab)
    rescue ApiError
      redirect_to intake_tab, alert: "Question not found."
    end

    private

    def load_coach
      @coach = Coach.find(params[:coach_id])
    end

    def load_question
      @question = CoachApp::Questions.find_owned!(@coach, params[:id])
    rescue ApiError
      redirect_to intake_tab, alert: "Question not found."
    end

    def intake_tab
      admin_coach_path(@coach, tab: "intake")
    end

    def save(template)
      ActiveRecord::Base.transaction do
        yield
        Admin::CoachContentNotice.notify!(@coach, :intake)
      end
      redirect_to intake_tab, notice: "Question saved."
    rescue ApiError => e
      @question ||= QuestionnaireQuestion.new
      @form = form_params.to_h.symbolize_keys
      @form[:type] = @question.type if @question.persisted?
      @error = FIELD_ERRORS.fetch(e.field, INVALID)
      render template, status: :unprocessable_entity
    end

    def change(notice)
      ActiveRecord::Base.transaction do
        yield
        Admin::CoachContentNotice.notify!(@coach, :intake)
      end
      redirect_to intake_tab, notice: notice
    rescue ApiError
      redirect_to intake_tab, alert: "Question not found."
    end

    def form_params
      raw = params[:question]
      (raw.is_a?(ActionController::Parameters) ? raw : ActionController::Parameters.new).permit(:type, :label, :required, :options)
    end

    def option_labels
      form_params[:options].to_s.lines.map(&:strip).reject(&:empty?)
    end

    def required?
      form_params[:required] != "0"
    end

    def create_attributes
      type = form_params[:type].to_s
      attrs = { "type" => type, "label" => form_params[:label].to_s, "required" => required? }
      attrs["options"] = option_labels.map { |l| { "label" => l } } if option_labels.any?
      attrs
    end

    # Unchanged labels keep their existing key, so answers already given stay linked.
    def update_attributes
      attrs = { "label" => form_params[:label].to_s, "required" => required? }
      if CoachApp::Questions::CHOICE_TYPES.include?(@question.type)
        keys = Array(@question.options).to_h { |o| [ o["label"], o["key"] ] }
        attrs["options"] = option_labels.map { |l| { "key" => keys[l], "label" => l } }
      end
      attrs
    end

    def saved_form
      q = @question
      { type: q.type, label: q.label, required: q.required ? "1" : "0",
        options: Array(q.options).map { |o| o["label"] }.join("\n") }
    end
  end
end
