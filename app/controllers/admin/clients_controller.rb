module Admin
  # Clients management (M37b): an all-clients list with status filter + search, a detail page,
  # and the suspend / reactivate / deactivate account actions (via Admin::ClientDecision).
  class ClientsController < BaseController
    STATUSES = %w[active suspended deactivated].freeze
    # Where the account came from (Node migration 0135). Admin only: no client or coach API returns it.
    SOURCES = { "app" => "App", "booking_link" => "Booking link", "group_booking" => "Group booking" }.freeze

    def index
      @status = params[:status].presence_in(STATUSES)
      @query  = params[:q].to_s.strip
      @source = params[:source].presence_in(SOURCES.keys)

      @counts  = Client.group(:status).count
      @clients = Client.for_status(@status).search(@query)
      @clients = @clients.where(source: @source) if @source
      @clients = @clients.includes(:invited_by).order(created_at: :desc)
    end

    def show
      @client = Client.includes(:client_health_profile, :invited_by).find(params[:id])
      @subscriptions = @client.subscriptions.coaches_only.listed.includes(:coach, :coach_package, :conversation).order(created_at: :desc).to_a
      @payments = Payment.where(client_id: @client.id).includes({ refunds: :admin_user }, subscription: [ :promo_code, :coach, :coach_package ]).order(created_at: :desc).to_a
      @profile = @client.client_health_profile
      @reviews_written = CoachReview.where(client_id: @client.id).includes(:coach).order(created_at: :desc).to_a
      @addresses = @client.client_addresses.kept.order(is_default: :desc, created_at: :asc).to_a
      @devices = DeviceToken.where(owner_type: "client", owner_id: @client.id).order(last_seen_at: :desc).to_a
      # Approximate: the latest time the app renewed this patient's sign-in.
      @last_sign_in = @client.client_refresh_tokens.maximum(:created_at)
      @current_subscription = @subscriptions.find { |s| s.display_status == "active" }
      @support_tickets = SupportTicket.opened_by("client", @client.id).order(last_activity_at: :desc).to_a
    end

    def suspend
      client = Client.find(params[:id])
      decision(client, "Client suspended.") { Admin::ClientDecision.suspend!(client: client) }
    end

    def reactivate
      client = Client.find(params[:id])
      decision(client, "Client reactivated.") { Admin::ClientDecision.reactivate!(client: client) }
    end

    def deactivate
      client = Client.find(params[:id])
      decision(client, "Client deactivated.") { Admin::ClientDecision.deactivate!(client: client) }
    end

    private

    def decision(client, notice)
      yield
      flash[:notice] = notice
    rescue Admin::ClientDecision::Error => e
      flash[:alert] = e.message
    ensure
      redirect_to(safe_admin_return_to(params[:return_to]) || admin_client_path(client))
    end
  end
end
