module Admin
  # The filters of one admin list: what can be chosen, what is on, and the link for every choice. Drawn by
  # admin/shared/_filters, the only place in the admin with filter markup, so every list looks and works the
  # same (and like the apps). It only builds links; the controller still reads the params and narrows the list.
  #
  #   filters = Admin::ListFilters.new(path: ->(p) { admin_coaches_path(p) }, search: "Search name", query: @query)
  #   filters.group(:status, title: "Status", icon: "check", options: { "approved" => "Approved" }, value: @status)
  #   render "admin/shared/filters", filters: filters, results: "3 coaches"
  class ListFilters
    Choice = Struct.new(:label, :on, :url, :panel_url, :count)
    Active = Struct.new(:label, :url)
    Group = Struct.new(:param, :title, :icon, :choices, :active, :none)

    # This many groups are too much to show on the page itself.
    PANEL_FROM = 3

    attr_reader :search, :query

    # `path` turns a params hash into an address; `search` is the search box's hint (nil: no search);
    # `keep` is what every link must carry, such as the page's tab.
    def initialize(path:, search: nil, query: nil, keep: {})
      @path = path
      @search = search
      @query = query.presence
      @keep = keep
      @specs = []
    end

    # `options` is { value => label }. `value` is the one chosen, as the controller understood it. `all` is the
    # param's value for "no filter": nil leaves the param out, and false means there is no "All" (a choice
    # between views, not a filter). `counts` is { value => number }.
    def group(param, title:, icon:, options:, value:, all: nil, counts: {})
      @specs << { param: param, title: title, icon: icon, options: options, value: value, all: all, counts: counts }
      self
    end

    def groups = @specs.map { build(_1) }

    def active = groups.filter_map(&:active)

    def panel? = search.present? || @specs.size >= PANEL_FROM

    # The list as it is now; with changes, the list after them. Never carries the page number.
    def url(changes = {}) = @path.call(params.merge(changes).compact)

    def clear_url = url(@specs.reject { _1[:all] == false }.to_h { |spec| [ spec[:param], spec[:all] ] })

    # What the search form sends along, so searching keeps the filters.
    def kept = params.except(:q)

    private

    def params
      @keep.merge(@specs.to_h { |spec| [ spec[:param], spec[:value] ] }).merge(q: query).compact
    end

    def build(spec)
      options = spec[:options]
      options = { spec[:all] => "All" }.merge(options) unless spec[:all] == false
      choices = options.map do |value, label|
        change = { spec[:param] => value }
        Choice.new(label, spec[:value] == value, url(change), url(change.merge(filters: "open")), spec[:counts][value])
      end
      Group.new(spec[:param], spec[:title], spec[:icon], choices, on(spec), spec[:all])
    end

    def on(spec)
      return if spec[:all] == false || spec[:value] == spec[:all]

      label = spec[:options][spec[:value]]
      Active.new(label, url(spec[:param] => spec[:all])) if label
    end
  end
end
