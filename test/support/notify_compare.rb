# TEMPORARY (notification service, Task 7; remove in Task 15): the Rails half of the old-vs-new notification
# comparison. A case runs its block twice on the throwaway database coacha_notify_cmp_test, once the old way and
# once the new way, and Node (coaches_api/src/notify/compare/compare-one.ts) sends both through the real workers
# with every outside sender captured and prints the differences.
#
#   class SomethingNotifyCompareTest < ActiveSupport::TestCase
#     include NotifyCompare::TestCase                  # no transactional tests, no fixtures
#
#     test "coach accepts a client" do
#       NotifyCompare.case!("coach_accepts_client", setup: -> { make_client_and_coach }) do |mode, ctx|
#         mode == :old ? OldNotify::Accept.call(ctx) : CoachApp::Accept.call(ctx)
#       end
#     end
#   end
#
# They never run in a plain `bin/rails test`: every class including NotifyCompare::TestCase is skipped unless
# NOTIFY_COMPARE is set. To run them (from coaches_api first: `npm run notify:cmp-db -- create`):
#   NOTIFY_COMPARE=1 bin/rails test test/lib/notify_compare_test.rb      (bash; PowerShell: $env:NOTIFY_COMPARE=1)
# and afterwards `npm run notify:cmp-db -- drop`.
#
# EVERY table the old way changes (other than outbox_messages and notifications) must be listed in `touches`;
# one left out is not put back, and :new then starts from the old way's result without any error.
# `expect: { push: 1, inApp: 1 }` asks for at least that many in each run; with or without it, an old run that
# delivered nothing at all fails the case (two empty runs prove nothing).
#
# Steps (the Node cases do the same, src/notify/compare/compare-case.ts):
# 1. `setup` builds the starting data on that database and commits; what it returns is passed to the block.
# 2. The block runs with :old. The outbox and notification rows it wrote (created_at >= a clock_timestamp()
#    read just before) go to tmp/notify-compare/<name>/old.json, then are deleted; the tables named in `touches`
#    are put back from the whole copy taken before (rows added deleted, rows changed restored, rows deleted
#    inserted), so :new starts from the same data.
# 3. The block runs with :new and commits; its rows go to new.json.
# 4. compare-one.ts runs with DATABASE_URL set to that database. Any difference fails the test.
require "fileutils"
require "json"
require "open3"
require "securerandom"
require "erb"

module NotifyCompare
  DB = "coacha_notify_cmp_test".freeze
  COACHES_API = ENV.fetch("COACHES_API_DIR", File.expand_path("../../../coaches_api", __dir__))

  class Different < Minitest::Assertion; end

  # Included in a comparison test class: every write commits (the Node half reads it), and no fixtures.
  # Skipped unless NOTIFY_COMPARE is set, so a plain `bin/rails test` never needs the compare database.
  module TestCase
    def self.included(base)
      base.setup { skip "notify comparison: set NOTIFY_COMPARE=1 to run (see test/support/notify_compare.rb)" unless ENV["NOTIFY_COMPARE"].present? }
      base.use_transactional_tests = false
      base.fixture_table_names = []
      base.fixture_sets = {}
    end
  end

  # Runs one case and fails it on any difference. Returns the (empty) list of differences.
  def self.case!(name, **options, &block)
    lines = run(name, **options, &block)
    raise Different, "#{name}: #{lines.size} difference(s)\n#{lines.join("\n")}" if lines.any?

    lines
  end

  # Runs one case and returns its differences, one line each ("channel field: old → new").
  def self.run(name, setup: nil, ordered_in_app: false, touches: [], fixtures: [], whatsapp: "meta", expect: nil, &block)
    SharedDbGuard.assert_safe!(DB)
    dir = Rails.root.join("tmp", "notify-compare", name.to_s.gsub(/[^a-z0-9_-]+/i, "_"))
    FileUtils.rm_rf(dir)
    FileUtils.mkdir_p(dir)

    on_compare_db do
      ctx = setup&.call
      before = Rows.mark(touches)
      block.call(:old, ctx)
      old = Rows.since(before)
      Rows.undo(before, old)
      write(dir, "old.json", old)

      before_new = Rows.mark([])
      block.call(:new, ctx)
      write(dir, "new.json", Rows.since(before_new))
    end
    write(dir, "case.json", { name: name, orderedInApp: ordered_in_app, fixtures: fixtures, whatsapp: whatsapp, expect: expect || {} })
    compare(dir)
  end

  def self.write(dir, file, data)
    File.write(File.join(dir, file), JSON.generate(data), mode: "w:UTF-8")
  end

  def self.compare(dir)
    npx = Gem.win_platform? ? "npx.cmd" : "npx"
    output, status = Open3.capture2e({ "DATABASE_URL" => url }, npx, "tsx", "src/notify/compare/compare-one.ts", dir.to_s, chdir: COACHES_API)
    raise "compare-one.ts could not compare (exit #{status.exitstatus}):\n#{output}" unless [ 0, 1 ].include?(status.exitstatus)

    File.read(File.join(dir, "diff.txt"), encoding: "UTF-8").lines.map(&:chomp)
  end

  def self.config
    ActiveRecord::Base.configurations.configs_for(env_name: "test").first.configuration_hash.merge(database: DB)
  end

  def self.url
    c = config
    user = ERB::Util.url_encode(c[:username].to_s)
    password = ERB::Util.url_encode(c[:password].to_s)
    "postgres://#{user}:#{password}@#{c[:host] || "localhost"}:#{c[:port] || 5432}/#{DB}"
  end

  # Every model on the compare database for the block (ApplicationRecord is the primary abstract class, so it
  # shares ActiveRecord::Base's connection), then back to the test database.
  def self.on_compare_db
    original = ActiveRecord::Base.connection_db_config.configuration_hash
    ActiveRecord::Base.establish_connection(config)
    SharedDbGuard.assert_safe!(ActiveRecord::Base.connection_db_config.database)
    yield
  ensure
    ActiveRecord::Base.establish_connection(original)
  end

  # The same SQL as coaches_api/src/notify/compare/rows.ts.
  module Rows
    NAME = /\A[a-z_][a-z0-9_]*\z/

    def self.conn = ActiveRecord::Base.connection

    def self.ident(name)
      raise ArgumentError, "bad table name #{name}" unless NAME.match?(name.to_s)

      %("#{name}")
    end

    def self.copy_of(table) = ident("cmp_undo_#{table}")

    def self.mark(touches)
      touches.map(&:to_s).each do |t|
        conn.execute("drop table #{copy_of(t)}") if conn.select_value("select to_regclass(#{conn.quote("cmp_undo_#{t}")})::text")
        conn.execute("create table #{copy_of(t)} as select * from #{ident(t)}")
      end
      { at: conn.select_value("select clock_timestamp()::text"), touches: touches.map(&:to_s) }
    end

    def self.rows_of(table, since)
      json = conn.select_value(<<~SQL)
        select coalesce(jsonb_agg(to_jsonb(t) order by t.created_at, t.id), '[]'::jsonb)::text
        from #{ident(table)} t where t.created_at >= #{conn.quote(since)}::timestamptz
      SQL
      JSON.parse(json)
    end

    def self.since(mark)
      { outbox: rows_of("outbox_messages", mark[:at]), notifications: rows_of("notifications", mark[:at]) }
    end

    def self.id_list(rows) = rows.map { |r| conn.quote(r.fetch("id")) }.join(", ")

    def self.undo(mark, written)
      conn.execute("delete from notifications where id in (#{id_list(written[:notifications])})") if written[:notifications].any?
      conn.execute("delete from outbox_messages where id in (#{id_list(written[:outbox])})") if written[:outbox].any?
      mark[:touches].reverse_each do |t|
        conn.execute("delete from #{ident(t)} x where not exists (select 1 from #{copy_of(t)} u where u.id = x.id)")
      end
      mark[:touches].each do |t|
        names = conn.select_values(<<~SQL).map { |c| ident(c) }
          select column_name from information_schema.columns
          where table_schema = 'public' and table_name = #{conn.quote(t)} and is_generated = 'NEVER'
          order by ordinal_position
        SQL
        conn.execute(<<~SQL)
          update #{ident(t)} x set #{names.map { |n| "#{n} = u.#{n}" }.join(", ")} from #{copy_of(t)} u
          where u.id = x.id and to_jsonb(x) is distinct from to_jsonb(u)
        SQL
        conn.execute(<<~SQL)
          insert into #{ident(t)} (#{names.join(", ")}) select #{names.join(", ")} from #{copy_of(t)} u
          where not exists (select 1 from #{ident(t)} x where x.id = u.id)
        SQL
        conn.execute("drop table #{copy_of(t)}")
      end
    end
  end
end
