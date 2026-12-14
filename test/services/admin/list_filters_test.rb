require "test_helper"

class Admin::ListFiltersTest < ActiveSupport::TestCase
  STATUSES = { "approved" => "Approved", "suspended" => "Suspended" }.freeze

  def path = ->(params) { params.empty? ? "/list" : "/list?#{params.to_query}" }

  def filters(status: nil, kind: nil, query: nil, search: "Search name")
    Admin::ListFilters.new(path: path, search: search, query: query).tap do |f|
      f.group(:status, title: "Status", icon: "check", options: STATUSES, value: status, counts: { "approved" => 3 })
      f.group(:kind, title: "Kind", icon: "users", options: { "academy" => "Academy" }, value: kind)
    end
  end

  test "nothing chosen: nothing on, every group on All" do
    f = filters
    assert_empty f.active
    assert_equal [ true, true ], f.groups.map { _1.choices.first.on }
    assert_equal "All", f.groups.first.choices.first.label
  end

  test "a choice keeps the search and the other filters, and drops the page" do
    f = filters(kind: "academy", query: "nile")
    approved = f.groups.first.choices.find { _1.label == "Approved" }
    assert_equal "/list?kind=academy&q=nile&status=approved", approved.url
    assert_equal 3, approved.count
  end

  test "what is on can be removed one by one, or all at once keeping the search" do
    f = filters(status: "approved", kind: "academy", query: "nile")
    assert_equal %w[Approved Academy], f.active.map(&:label)
    assert_equal "/list?kind=academy&q=nile", f.active.first.url
    assert_equal "/list?q=nile", f.clear_url
  end

  test "a choice made in the panel comes back with the panel open; its button closes it" do
    f = filters(status: "approved")
    assert_equal "/list?filters=open&kind=academy&status=approved", f.groups.last.choices.last.panel_url
    assert_equal "/list?status=approved", f.url
  end

  test "a list that opens on a narrower view says so, and All is spelled out" do
    f = Admin::ListFilters.new(path: path, search: "Name")
    f.group(:status, title: "Status", icon: "check", options: { "attention" => "Needs attention" }, value: "attention", all: "all")
    assert_equal [ "Needs attention" ], f.active.map(&:label)
    assert_equal "/list?status=all", f.clear_url
    assert_equal "/list?status=all", f.groups.first.choices.first.url
  end

  test "a choice that is not a filter has no All and is never counted" do
    f = Admin::ListFilters.new(path: path)
    f.group(:range, title: "When", icon: "clock", options: { nil => "Upcoming", "recent" => "Last 7 days" }, value: "recent", all: false)
    assert_equal [ "Upcoming", "Last 7 days" ], f.groups.first.choices.map(&:label)
    assert_equal "/list", f.groups.first.choices.first.url
    assert_empty f.active
  end

  test "a search, or three groups, opens a panel; one or two short groups are rows" do
    assert filters.panel?
    rows = filters(search: nil)
    assert_not rows.panel?
    rows.group(:topic, title: "Topic", icon: "tag", options: { "app" => "App" }, value: nil)
    assert rows.panel?
  end

  test "the search form carries the filters that are on, not the search itself" do
    assert_equal({ status: "approved" }, filters(status: "approved", query: "nile").kept)
  end

  test "what the page is about stays in every link" do
    f = Admin::ListFilters.new(path: path, keep: { tab: "clients" })
    f.group(:filter, title: "Subscription", icon: "doc", options: { "active" => "Active" }, value: "active", all: "all")
    assert_equal "/list?filter=all&tab=clients", f.clear_url
  end
end
