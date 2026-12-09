module Admin
  # The support queue: tickets from patients and coaches. Admins read the thread, reply (which
  # notifies the opener), close and reopen.
  class SupportController < BaseController
    # Only these are served inline; anything else is a download.
    INLINE_MIMES = %w[image/jpeg image/png image/webp image/gif].freeze
    PER_PAGE = 50
    OPENERS = { "client" => "Patient", "coach" => "Coach" }.freeze
    OPENER_JOINS = "LEFT JOIN clients ON support_tickets.opener_type = 'client' AND clients.id = support_tickets.opener_id " \
                   "LEFT JOIN coaches ON support_tickets.opener_type = 'coach' AND coaches.id = support_tickets.opener_id".freeze

    def index
      @status = params[:status].presence_in(%w[all attention] + SupportTicket::STATUSES) || "attention"
      @opener = params[:opener].presence_in(SupportTicket::OPENER_TYPES)
      @topic = params[:topic].presence_in(SupportTicket::TOPICS)
      @q = params[:q].to_s.strip

      scope = SupportTicket.all
      scope = scope.where(status: @status == "attention" ? SupportTicket::NEEDS_ATTENTION : @status) unless @status == "all"
      scope = scope.where(opener_type: @opener) if @opener
      scope = scope.where(topic: @topic) if @topic
      scope = search(scope, @q) if @q.present?

      @total = scope.count
      @total_pages = [ (@total / PER_PAGE.to_f).ceil, 1 ].max
      @page = params[:page].to_i.clamp(1, @total_pages)
      # Oldest waiting first in the queues support must work; newest activity first otherwise.
      direction = %w[attention open in_progress].include?(@status) ? "ASC" : "DESC"
      @tickets = scope.order(Arel.sql("support_tickets.last_activity_at #{direction}, support_tickets.id"))
                      .limit(PER_PAGE).offset((@page - 1) * PER_PAGE).to_a
      @counts = SupportMessage.where(ticket_id: @tickets.map(&:id)).group(:ticket_id).count
      @openers = self.class.openers_for(@tickets)
    end

    def show
      @ticket = SupportTicket.includes(:messages, :subscription, payment: :subscription).find(params[:id])
      @messages = @ticket.messages.to_a
      admin_ids = @messages.select(&:admin?).map(&:author_id).uniq
      @admin_names = AdminUser.where(id: admin_ids).pluck(:id, :name).to_h
    end

    def reply
      ticket = SupportTicket.find(params[:id])
      begin
        Admin::SupportDesk.reply!(ticket: ticket, admin: current_admin, body: params[:body], photos: params[:photos])
        flash[:notice] = "Reply sent."
      rescue ApiError => e
        flash[:alert] = reply_error(e)
      end
      redirect_to admin_support_ticket_path(ticket)
    end

    def status
      ticket = SupportTicket.find(params[:id])
      Admin::SupportDesk.set_status!(ticket: ticket, status: params[:status].to_s)
      redirect_to admin_support_ticket_path(ticket), notice: "Status set to #{helpers.status_label(ticket.status).downcase}."
    rescue ApiError
      head :unprocessable_entity
    end

    def close
      ticket = SupportTicket.find(params[:id])
      Admin::SupportDesk.close!(ticket: ticket)
      redirect_to admin_support_ticket_path(ticket), notice: "Ticket closed."
    end

    def reopen
      ticket = SupportTicket.find(params[:id])
      Admin::SupportDesk.reopen!(ticket: ticket)
      redirect_to admin_support_ticket_path(ticket), notice: "Ticket reopened."
    end

    # Streams one photo of a message. The message must belong to the ticket in the URL.
    def photo
      ticket = SupportTicket.find(params[:id])
      download = CoachApp::Support.download(ticket, params[:message_id], params[:index])
      return head :not_found unless download

      response.headers["Cache-Control"] = "no-store"
      response.headers["X-Content-Type-Options"] = "nosniff"
      if download[:url]
        redirect_to download[:url], allow_other_host: true
      elsif INLINE_MIMES.include?(download[:mime])
        send_data download[:bytes], type: download[:mime], disposition: "inline"
      else
        send_data download[:bytes], type: "application/octet-stream", disposition: "attachment"
      end
    rescue ActiveRecord::RecordNotFound
      head :not_found
    end

    # ticket id => the Client or Coach who opened it, loaded in two queries.
    def self.openers_for(tickets)
      by_type = tickets.group_by(&:opener_type)
      clients = Client.where(id: by_type.fetch("client", []).map(&:opener_id)).index_by(&:id)
      coaches = Coach.where(id: by_type.fetch("coach", []).map(&:opener_id)).index_by(&:id)
      tickets.to_h { |t| [ t.id, (t.opener_type == "coach" ? coaches : clients)[t.opener_id] ] }
    end

    private

    # The opener's name or phone (ILIKE, wildcards escaped).
    def search(scope, q)
      like = "%#{ActiveRecord::Base.sanitize_sql_like(q)}%"
      scope.joins(OPENER_JOINS).where(
        "clients.full_name ILIKE :like OR clients.phone ILIKE :like OR " \
        "coaches.full_name ILIKE :like OR coaches.phone ILIKE :like", like: like
      )
    end

    def reply_error(error)
      case error.message
      when "validation failed" then "The reply is too long (at most #{CoachApp::Support::BODY_MAX} characters)."
      when "too many photos" then "Attach at most #{CoachApp::Support::MAX_PHOTOS} photos."
      when "unsupported file type", "file content does not match its type" then "Photos must be JPEG, PNG or WebP."
      when "file too large" then "A photo is too large."
      else error.message
      end
    end
  end
end
