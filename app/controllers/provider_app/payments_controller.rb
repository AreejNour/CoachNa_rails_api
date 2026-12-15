module ProviderApp
  class PaymentsController < BaseController
    include TrainingOwnerOnly

    def index
      filters = { from: params[:from], to: params[:to], kind: params[:kind], status: params[:status], before: params[:before] }
      render_success(Payments.list(current_provider, filters))
    end

    def show
      render_success({ payment: Payments.find(current_provider, params[:id]) })
    end
  end
end
