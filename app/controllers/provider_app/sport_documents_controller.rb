module ProviderApp
  # The documents CoachNa requires for each sport, and the files of an academy's coaches. Owner only; open in every status the owner
  # works in, also while the academy is reviewed, so a coach can be put right at any time.
  class SportDocumentsController < BaseController
    include SendsSportFile

    before_action { SportFileRulesValidator.owner!(current_gym_user, current_provider) }
    before_action :load_coach, except: :index

    # What academy coaches are asked for, so the app can name it before a coach is saved.
    def index
      render_success({ documents: CoachDocumentsContext.documents.map { { id: _1.id, sport: _1.sport_key, name: _1.name } } })
    end

    def create
      input = SportFileInputValidator.call!(params[:file])
      documents = AddSportFileOrchestrator.call(coach: @coach, document_id: params[:document_id], input: input)
      render_approval(documents, status: :created)
    end

    def send_again
      documents = CoachDocumentsDto.load([ @coach ]).for(@coach)
      SportFileRulesValidator.send_again!(@coach, documents)
      raise ApiError.new(409, "coach not rejected") unless SportFileWriter.send_again!(@coach.id, provider_id: @coach.provider_id, now: Time.current)

      # Read again: sent, the coach may hold the academy's set, which the answer says.
      render_approval(CoachDocumentsDto.load([ @coach.reload ]).for(@coach))
    end

    def file
      send_sport_file(@coach, params[:file_id]) || raise(ApiError.new(404, "not found"))
    end

    private

    def render_approval(documents, status: :ok)
      render_success({ approval: CoachApprovalResponseDto.new(@coach, documents).as_json }, status: status)
    end

    def load_coach
      @coach = current_provider.gym_users.current.find_by(id: params[:id]) || raise(ApiError.new(404, "not found"))
    end
  end
end
