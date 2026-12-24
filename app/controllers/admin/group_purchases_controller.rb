module Admin
  # Group purchases (group booking with split pay): who bought, for whom, how it was paid, which shares wait for a refund.
  class GroupPurchasesController < BaseController
    STATUS_LABELS = { "holding" => "Waiting for the buyer", "buyer_paid" => "Waiting for friends", "done" => "Paid", "released" => "Released" }.freeze

    def index
      @status = params[:status].presence_in(GroupPurchasesContext::STATUSES)
      @groups = GroupPurchasesContext.list(status: @status)
    end

    def show
      @found = GroupPurchasesContext.show(params[:id]) or raise ActiveRecord::RecordNotFound
      @group = @found["group"]
      @people = @found["people"]
    end
  end
end
