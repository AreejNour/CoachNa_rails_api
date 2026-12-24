module Admin
  # The documents each sport requires: the team's own list. Clients can't book a sport until its documents are approved.
  # Added, edited and removed from a sport's page (/admin/sports/<key>), which each action goes back to.
  class SportDocumentsController < BaseController
    Invalid = SportDocumentInputValidator::Invalid

    before_action :load_document, only: %i[edit update destroy]

    def new
      @document = SportDocument.new(sport: SportDocumentsContext.sport(params[:sport]) || SportDocumentsContext.sports.first, from_academy_coach: true)
    end

    def create
      sport = SportDocumentsContext.sport(form[:sport])
      input = SportDocumentInputValidator.call!(form, sport: sport)
      added = AddSportDocumentOrchestrator.call(input)
      told = added.told.positive? ? " Owners of academies with this sport have been told." : ""
      redirect_to admin_sport_path(input.sport.key), notice: "#{input.name_en} added to #{helpers.sport_name(input.sport)}.#{told}"
    rescue Invalid, SportDocumentWriter::Taken => e
      @document = SportDocument.new(sport: sport || SportDocumentsContext.sports.first, show_to_clients: form[:show_to_clients] == "1")
      show_again(:new, e)
    end

    def edit; end

    def update
      input = SportDocumentInputValidator.call!(form, sport: @document.sport)
      others = SportDocumentsContext.documents.select { _1.sport_id == @document.sport_id && _1.id != @document.id }
      SportDocumentRulesValidator.call!(others, input, sport: @document.sport)
      return gone unless SportDocumentWriter.edit!(@document.id, SportDocumentMapper.edited(input, now: Time.current), sport_id: @document.sport_id)

      redirect_to admin_sport_path(@document.sport_key), notice: "#{input.name_en} saved."
    rescue Invalid, SportDocumentWriter::Taken => e
      show_again(:edit, e)
    end

    def destroy
      return gone unless SportDocumentWriter.remove!(@document.id, sport_id: @document.sport_id, now: Time.current)

      redirect_to admin_sport_path(@document.sport_key), notice: "#{@document.name_en} removed. It isn't asked for any more."
    end

    private

    def form = params.fetch(:sport_document, {}).permit(:sport, :name_en, :name_ar, :show_to_clients, from: [])

    # The form with what was typed, and what is wrong with it.
    def show_again(page, error)
      @document.assign_attributes(name_en: form[:name_en], name_ar: form[:name_ar], from_academy_coach: Array(form[:from]).include?("academy_coach"))
      @error = error.is_a?(Invalid) ? error.message : SportDocumentRulesValidator.taken_message(@document.sport)
      render page, status: :unprocessable_entity
    end

    def load_document
      @document = SportDocument.active.includes(:sport).find_by(id: params[:id]) || gone
    end

    # Back to its sport's page when the document is known, else to the Sports page.
    def gone = redirect_to(@document ? admin_sport_path(@document.sport_key) : admin_sports_path, alert: "This document was removed already.")
  end
end
