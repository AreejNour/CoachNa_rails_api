module Admin
  # One report in words: who wrote the thing, who reported it and why.
  class ReportDto
    REASONS = { "rude" => "Rude or insulting", "sexual" => "Sexual or inappropriate", "threat" => "Threat or danger",
                "spam" => "Spam or asking for money", "other" => "Something else" }.freeze

    def initialize(row) = @row = row

    %w[id body rating photo hidden details status outcome client_id provider_id client_name provider_name admin_name created_at decided_at].each do |name|
      define_method(name) { @row[name] }
    end

    def message? = @row["target_type"] == "message"
    def open? = status == "open"
    def what = message? ? "Message" : "Review"
    def reason = REASONS.fetch(@row["reason"])

    # A review is always a client's. A coach who left has no row any more.
    def by_client? = !message? || @row["sender_type"] == "client"
    def author = by_client? ? client_name : (@row["staff_name"] || "A coach who left")
    def author_role = by_client? ? "Client" : "Staff of #{provider_name}"
    def reporter = "#{@row["reporter_name"] || "Somebody who left"} (#{@row["reporter_type"] == "client" ? "client" : "staff of #{provider_name}"})"
    def result = { "hidden" => "Hidden", "fine" => "Closed as fine" }[outcome]
  end
end
