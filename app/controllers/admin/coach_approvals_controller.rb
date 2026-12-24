module Admin
  # The coaches of academies, one by one: who waits for the team, and the page to decide on one of them and their documents.
  class CoachApprovalsController < BaseController
    include SendsSportFile

    TABS = %w[waiting all].freeze
    FILE_ERRORS = { 400 => "Choose a JPG, PNG, WebP or PDF file up to 10 MB. A document clients see must be a photo, up to 5 MB and at least 500 px wide.",
                    404 => "This document isn't asked for any more." }.freeze

    before_action :load_coach, except: :index

    # Oldest first. Every new coach waits for the team, documents or not (A3); "All" also has approved coaches whose new file is
    # of a document no longer asked for.
    def index
      queue = Admin::CoachApprovalQueue.queue
      @counts = { "waiting" => queue.to_check.size }
      @tab = params[:tab].presence_in(TABS) || "waiting"
      @coaches = @tab == "all" ? queue.all : queue.to_check
      @documents = queue.documents # already loaded by the queue: the list shows each coach's documents state
    end

    def show
      @documents = ProviderApp::CoachDocumentsDto.load([ @coach ]).for(@coach)
      @booked = ProviderApp::AcademyCoaches.booked_upcoming_slots(@provider, @coach).count
      @sets = academy_sets
    end

    def approve
      decide("#{@coach.name} is approved. The owner has been told.") { Admin::CoachApprovalDecision.approve!(coach: @coach, admin: current_admin) }
    end

    def reject
      decide("#{@coach.name} is rejected. The owner has been told why.") { Admin::CoachApprovalDecision.reject!(coach: @coach, admin: current_admin, reason: params[:reason]) }
    end

    def approve_file
      decide("File approved.") { decide_file(:approve) }
    end

    def reject_file
      decide("File rejected.") { decide_file(:reject) }
    end

    # The team has the document in hand: approved at once.
    def add_file
      input = ProviderApp::SportFileInputValidator.call!(params[:file])
      ProviderApp::AddSportFileOrchestrator.call(coach: @coach, document_id: params[:document_id], input: input, by_admin: current_admin)
      redirect_to admin_coach_approval_path(@coach), notice: "File added and approved."
    rescue ApiError => e
      redirect_to admin_coach_approval_path(@coach), alert: FILE_ERRORS.fetch(e.status, "Something else changed at the same moment. Try again.")
    end

    def file
      send_sport_file(@coach, params[:file_id]) || head(:not_found)
    end

    private

    def decide(notice)
      yield
      redirect_to admin_coach_approval_path(@coach), notice: notice
    rescue Admin::CoachApprovalDecision::Error => e
      redirect_to admin_coach_approval_path(@coach), alert: e.message
    end

    def decide_file(decision)
      Admin::DecideSportFileOrchestrator.call(coach: @coach, file_id: params[:file_id], version: params[:version], decision: decision, reason: params[:reason], admin: current_admin)
    end

    # A3: per sport of the coach that has per-coach documents, whether the academy's set is approved (its saved mark), as
    # [Sport, approved].
    def academy_sets
      with_set = @documents.entries.map { _1.document.sport }.uniq
      return [] if with_set.empty?

      marks = ProviderSport.where(provider_id: @provider.id, sport_id: with_set.map(&:id)).pluck(:sport_id, :documents_approved).to_h
      with_set.map { [ _1, marks[_1.id] == true ] }
    end

    def load_coach
      @coach = GymUser.coaching.joins(:provider).where(providers: { kind: "academy" }).find_by(id: params[:id])
      return redirect_to(admin_coach_approvals_path, alert: "Coach not found.") unless @coach

      @provider = @coach.provider
    end
  end
end
