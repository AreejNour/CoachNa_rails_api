require "test_helper"
require "open3"
require "support/notify_compare"
require "support/old_notify/invites"

# TEMPORARY (notification service, Task 19; remove in Task 15). The coach and owner invites: the old direct send in Ruby
# (test/support/old_notify/invites.rb, CoachApp::OtpSender.deliver_invite) against the new queued notify invite.coach /
# invite.owner (the real callers ProviderApp::AcademyCoaches.add! and ProviderApp::OwnerInvite.deliver, then the Node worker's
# handleNotify with the real WhatsApp sender, coaches_api src/notify/compare/invites-rails.ts). With Meta on, both must make
# the same Meta call: URL, token, template, language, number and values. NotifyCompare.case! does not see a call the old code
# made straight from Ruby, so, as codes_compare_test.rb does, both are captured at the HTTP level, on NotifyCompare's database.
# Skipped unless NOTIFY_COMPARE is set: see test/support/notify_compare.rb.
class InvitesCompareTest < ActiveSupport::TestCase
  include NotifyCompare::TestCase

  META = { "META_WHATSAPP_TOKEN" => "cmp-token", "META_WHATSAPP_PHONE_NUMBER_ID" => "999" }.freeze
  LINKS = { "COACH_APP_IOS_URL" => " https://apps.apple.com/cmp ", "COACH_APP_ANDROID_URL" => "https://play.google.com/cmp" }.freeze
  NO_LINKS = { "COACH_APP_IOS_URL" => nil, "COACH_APP_ANDROID_URL" => nil }.freeze
  # The worker's settings in each case (Node config); the old way ran in Rails with SMS_DRIVER=meta (or `old:` below).
  SETTINGS = {
    meta: { "SMS_DRIVER" => "meta", "WHATSAPP_DRIVER" => nil }.merge(META),
    akedly_whatsapp_meta: { "SMS_DRIVER" => "akedly", "WHATSAPP_DRIVER" => "meta", "AKEDLY_API_KEY" => "k", "AKEDLY_PIPELINE_ID" => "p" }.merge(META),
    akedly: { "SMS_DRIVER" => "akedly", "WHATSAPP_DRIVER" => nil, "AKEDLY_API_KEY" => "k", "AKEDLY_PIPELINE_ID" => "p" }.merge(META),
    console: { "SMS_DRIVER" => "console", "WHATSAPP_DRIVER" => nil }
  }.freeze
  EVERY_KEY = (SETTINGS.values.flat_map(&:keys) + LINKS.keys).uniq.freeze
  # A place name with a line break, a tab and a run of spaces: today's code squished it for Meta.
  PLACE = "Nile\n  Swim\tAcademy   %s".freeze

  # Every Net::HTTP request the block's thread makes is recorded (like the Node capture) and answered like Meta.
  module HttpCapture
    def request(req, body = nil, &block)
      calls = Thread.current[:invites_compare_calls]
      return super unless calls

      url = "#{use_ssl? ? "https" : "http"}://#{address}#{req.path}"
      raise "invites compare: unexpected request #{url}" unless url.start_with?("https://graph.facebook.com/")

      calls << { "url" => url, "method" => req.method, "auth" => req["authorization"], "body" => (JSON.parse(req.body) if req.body) }
      response = Net::HTTPOK.new("1.1", "200", "OK")
      response.instance_variable_set(:@body, { messages: [ { id: "wamid.cmp" } ] }.to_json)
      response.instance_variable_set(:@read, true)
      response
    end
  end
  Net::HTTP.prepend(HttpCapture)

  setup do
    @made = { providers: [], members: [] }
    @saved_env = ENV.to_h.slice(*EVERY_KEY)
  end

  teardown do
    next unless @made

    EVERY_KEY.each { |key| ENV[key] = @saved_env[key] }
    NotifyCompare.on_compare_db do
      members = @made[:members].presence || [ SecureRandom.uuid ]
      places = @made[:providers].presence || [ SecureRandom.uuid ]
      conn = ActiveRecord::Base.lease_connection
      outbox = OutboxMessage.where(kind: "notify").where("payload->'refs'->>'gymUserId' in (?)", members).pluck(:id)
      conn.execute(ActiveRecord::Base.sanitize_sql([ "delete from notification_deliveries where outbox_id in (?)", outbox ])) if outbox.any?
      OutboxMessage.where(id: outbox).delete_all
      %w[coach_branches coach_sports user_branch_roles].each do |table|
        conn.execute(ActiveRecord::Base.sanitize_sql([ "delete from #{table} where gym_user_id in (?)", members ]))
      end
      GymUser.where(id: members).delete_all
      conn.execute(ActiveRecord::Base.sanitize_sql([ "delete from provider_sports where provider_id in (?)", places ]))
      Branch.where(provider_id: places).delete_all
      Provider.where(id: places).delete_all
    end
  end

  # ---- one invite, the old way and the new way, to the same member

  def new_phone = "+2010#{rand(10**8).to_s.rjust(8, "0")}"

  def make_place(kind)
    place = give_sports(Provider.create!(name: format(PLACE, SecureRandom.hex(3)), kind: "academy", status: "approved"), :swimming)
    @made[:providers] << place.id
    Branch.create!(provider: place, name: "Main", status: "active")
    owner = GymUser.create!(provider: place, name: "Hany", phone: new_phone, is_owner: true,
                                                                        **(kind == :owner ? { status: "invited" } : { status: "active", password_hash: "x" }))
    @made[:members] << owner.id
    return [ place, owner ] if kind == :owner

    coach = GymUser.create!(provider: place, name: "Sara", phone: new_phone, status: "invited", coaches: true, gender: "female")
    @made[:members] << coach.id
    [ place, coach ]
  end

  def run_way(way, kind, place, member)
    if way == :old
      kind == :owner ? OldNotify::Invites.owner_invite(place) : OldNotify::Invites.send_coach_invite(place, member)
    elsif kind == :owner
      ProviderApp::OwnerInvite.deliver(Provider.find(place.id))
    else
      ProviderApp::AcademyCoaches.add!(Provider.find(place.id), name: member.name, phone: member.phone, sports: %w[swimming],
                                                                details: { gender: "female" })
    end
  end

  # The old way in Ruby: the Meta calls it made (and the console line); then the new way up to the queued row.
  def prepare(name, kind, settings:, links: LINKS, old: { "SMS_DRIVER" => "meta", "WHATSAPP_DRIVER" => nil }.merge(META), break_template: false)
    place, member = make_place(kind)
    old.merge(links).each { |key, value| ENV[key] = value }
    calls = []
    lines = StringIO.new
    saved_logger = Rails.logger
    Rails.logger = Logger.new(lines)
    Thread.current[:invites_compare_calls] = calls
    told = run_way(:old, kind, place, member)
    Thread.current[:invites_compare_calls] = nil
    Rails.logger = saved_logger
    raise "#{name}: the old way did not report the invite as sent" unless told == true

    Thread.current[:invites_compare_calls] = direct = []
    answer = run_way(:new, kind, place, member)
    Thread.current[:invites_compare_calls] = nil
    raise "#{name}: the new way sent directly" if direct.any?

    sent = kind == :owner ? answer : answer.invite_sms_sent
    row = OutboxMessage.where(kind: "notify").where("payload->'refs'->>'gymUserId' = ?", member.id).sole
    { name: name, outbox_id: row.id, old: calls, old_log: lines.string[/\[invite\] .*/], sent: sent,
      settings: EVERY_KEY.index_with { settings.merge(links)[_1] }, break_template: break_template }
  ensure
    Thread.current[:invites_compare_calls] = nil
    Rails.logger = saved_logger if saved_logger
  end

  def run_node(cases)
    dir = Rails.root.join("tmp", "notify-compare", "invites")
    FileUtils.mkdir_p(dir)
    input = dir.join("in.json")
    output = dir.join("out.json")
    File.delete(output) if File.exist?(output)
    File.write(input, JSON.generate(cases.map { { name: _1[:name], outboxId: _1[:outbox_id], breakTemplate: _1[:break_template], settings: _1[:settings] } }))
    npx = Gem.win_platform? ? "npx.cmd" : "npx"
    env = { "DATABASE_URL" => NotifyCompare.url, "CODE_QUEUE_KEY" => ENV.fetch("CODE_QUEUE_KEY") }
    text, status = Open3.capture2e(env, npx, "tsx", "src/notify/compare/invites-rails.ts", input.to_s, output.to_s, chdir: NotifyCompare::COACHES_API)
    raise "invites-rails.ts failed (exit #{status.exitstatus}):\n#{text}" unless status.success?

    JSON.parse(File.read(output, encoding: "UTF-8"))
  end

  # ---- comparing, as codes_compare_test.rb does

  def flatten(value, path = "", out = {})
    pairs = case value
    when Hash then value.to_a
    when Array then value.each_with_index.map { |v, i| [ i.to_s, v ] }
    end
    return out.merge!(path => value) unless pairs

    pairs.each { |key, v| flatten(v, path.empty? ? key.to_s : "#{path}.#{key}", out) }
    out
  end

  def diff_calls(old_calls, new_calls)
    a = flatten(old_calls)
    b = flatten(new_calls)
    (a.keys | b.keys).sort.reject { |k| a[k] == b[k] }.map { |k| "#{k}: #{a[k].to_json} → #{b[k].to_json}" }
  end

  def compare_all(cases)
    results = NotifyCompare.on_compare_db { run_node(cases) }
    [ results, cases.to_h { [ _1[:name], diff_calls(_1[:old], results.fetch(_1[:name]).fetch("calls")) ] } ]
  end

  def report(lines)
    puts "\n[invites-compare] #{lines.size} cases, #{lines.values.sum(&:size)} difference(s)"
    lines.each { |name, l| puts "  #{name}: #{l.size} difference(s)#{l.map { "\n    #{_1}" }.join}" }
  end

  test "with Meta on, the old direct invite and the new queued one make the same Meta call" do
    cases = NotifyCompare.on_compare_db do
      [
        prepare("coach meta", :coach, settings: SETTINGS[:meta]),
        prepare("owner meta", :owner, settings: SETTINGS[:meta]),
        prepare("coach meta, no app links", :coach, settings: SETTINGS[:meta], links: NO_LINKS),
        prepare("owner meta, no app links", :owner, settings: SETTINGS[:meta], links: NO_LINKS),
        # 0b item 7 (expected): codes with Akedly, invites through Meta, against today's SMS_DRIVER=meta.
        prepare("coach akedly + WHATSAPP_DRIVER=meta", :coach, settings: SETTINGS[:akedly_whatsapp_meta]),
        prepare("owner akedly + WHATSAPP_DRIVER=meta", :owner, settings: SETTINGS[:akedly_whatsapp_meta])
      ]
    end
    results, lines = compare_all(cases)
    report(lines)

    cases.each do |c|
      assert_equal 1, c[:old].size, "#{c[:name]}: the old way made one Meta call"
      assert_equal true, c[:sent], "#{c[:name]}: invite_sms_sent / deliver report it"
      assert_empty results[c[:name]]["logs"], "#{c[:name]}: not only logged"
      body = c[:old].first["body"]
      assert_equal "ar", body.dig("template", "language", "code")
      assert_match(/\ANile Swim Academy \h{6}\z/, body.dig("template", "components", 0, "parameters", 0, "text"), "#{c[:name]}: squished")
    end
    NotifyCompare.on_compare_db do
      cases.each { assert OutboxMessage.find(_1[:outbox_id]).processed_at, "#{_1[:name]}: the worker finished the row" }
    end
    assert_equal({}, lines.reject { |_, l| l.empty? })
    assert_equal 6, lines.size
  end

  test "without WHATSAPP_DRIVER (and SMS_DRIVER not meta) the new invite only goes to the log, as the old one did" do
    cases = NotifyCompare.on_compare_db do
      [
        prepare("coach akedly", :coach, settings: SETTINGS[:akedly], old: SETTINGS[:akedly]),
        prepare("owner akedly", :owner, settings: SETTINGS[:akedly], old: SETTINGS[:akedly]),
        prepare("owner console", :owner, settings: SETTINGS[:console], old: SETTINGS[:console])
      ]
    end
    results, lines = compare_all(cases)
    report(lines)

    cases.each do |c|
      assert_empty c[:old], "#{c[:name]}: no call the old way"
      assert_empty results[c[:name]]["calls"], "#{c[:name]}: no call the new way"
      assert_match(/\[invite\] (coach_invite|owner_ready) for/, c[:old_log])
      template = c[:name].start_with?("coach") ? "coach_invite" : "owner_ready"
      assert_equal 1, results[c[:name]]["logs"].size
      assert_match(/\A\[whatsapp\] not set up; #{template} \(ar\) to \*\*\*\d{3}:\n/, results[c[:name]]["logs"].first)
    end
  end

  test "mistake check: a changed template name on the new path is a difference" do
    cases = NotifyCompare.on_compare_db { [ prepare("coach meta broken", :coach, settings: SETTINGS[:meta], break_template: true) ] }
    _, lines = compare_all(cases)

    puts "\n[invites-compare] mistake check: #{lines.values.first.inspect}"
    assert_equal [ '0.body.template.name: "coachna_coach_invite" → "coachna_coach_invitx"' ], lines.values.first
  end
end
