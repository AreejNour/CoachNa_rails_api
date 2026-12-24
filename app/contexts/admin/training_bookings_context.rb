# Query shape: one plain query per page, owner decisions 2026-12-24 (milestone 7a): the next 51 training subscriptions newest
# first (51 tells whether there is a next page), optionally of one status, by subscriptions_training_created_idx (a status
# filter skips other statuses on it: no status index, owner 2026-12-24, about 0.25 s at 300,000 bookings); clients, children, places and packages of those rows by id (preload). No total
# count, no search. Locks: none (reads only).
module Admin
  # One page of the Bookings list: subscriptions bought from academies and private coaches.
  class TrainingBookingsContext < ApplicationContext
    PER_PAGE = 50
    # Chip => statuses. Statuses as in coaches_api/src/db/schema/subscriptions.ts.
    FILTERS = {
      "active" => %w[active],
      "waiting" => %w[checkout_open pending_payment],
      "ended" => %w[ended],
      "cancelled" => %w[cancelled payment_failed]
    }.freeze
    LABELS = { "active" => "Active", "waiting" => "Waiting for payment", "ended" => "Ended", "cancelled" => "Cancelled" }.freeze

    Page = Data.define(:rows, :page, :next_page)

    def self.load(page:, filter: nil)
      scope = Subscription.where(partner_type: "training")
      scope = scope.where(status: FILTERS.fetch(filter)) if filter
      rows = scope.includes(:client, :child, :provider_package).order(created_at: :desc, id: :desc)
                  .offset((page - 1) * PER_PAGE).limit(PER_PAGE + 1).to_a
      providers = Provider.where(id: rows.map(&:provider_id).uniq).index_by(&:id)
      Page.new(rows: rows.first(PER_PAGE).map { [ _1, providers[_1.provider_id] ] }, page: page, next_page: rows.size > PER_PAGE)
    end
  end
end
