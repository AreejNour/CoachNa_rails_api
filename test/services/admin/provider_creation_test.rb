require "test_helper"

class Admin::ProviderCreationTest < ActiveSupport::TestCase
  PNG = "\x89PNG\r\n\x1A\n".b
  PDF = "%PDF-1.7 pdf".b

  setup do
    @admin = AdminUser.create!(name: "Admin", email: "admin_#{SecureRandom.hex(4)}@example.com", password: "password123")
    @files_before = stored_files
  end

  # Tests run in a rolled-back transaction, but files written to disk stay: remove any new ones.
  teardown do
    (stored_files - @files_before).each { |path| File.delete(path) }
    Dir.glob(File.join(ProviderApp::DocumentStorage.root, "*")).each do |dir|
      Dir.rmdir(dir) if File.directory?(dir) && Dir.empty?(dir)
    end
  end

  def upload(bytes, type, name)
    Rack::Test::UploadedFile.new(StringIO.new(bytes), type, true, original_filename: name)
  end

  def stored_files
    Dir.glob(File.join(ProviderApp::DocumentStorage.root, "**", "*")).select { |path| File.file?(path) }
  end

  def branch(overrides = {})
    { name: "", governorate: "giza", area: "sheikh_zayed" }.merge(overrides)
  end

  # +branches+ is a list of branch hashes, sent as the form's indexed hash.
  def branches_param(*list)
    list.each_with_index.to_h { |entry, index| [ index.to_s, entry ] }
  end

  def params(overrides = {})
    {
      kind: "trainer", name: "Captain Omar", phone: "1001234567", country: "EG", email: "omar@example.com",
      sports: [ "padel" ], branches: branches_param(branch(name: "Zayed Padel")), commission: "15"
    }.merge(overrides)
  end

  def academy_params(overrides = {})
    params(kind: "academy", name: "Nile Academy", owner_name: "Hany Fahmy", sports: %w[football swimming padel], owner_coaches: "1",
           owner_sports: %w[football swimming],
           branches: branches_param(branch)).merge(overrides)
  end

  def refused(overrides)
    assert_raises(Admin::ProviderCreation::Invalid, overrides.inspect) do
      Admin::ProviderCreation.call(admin: @admin, params: overrides)
    end
  end

  # The invites queued meanwhile (notify invite.owner / invite.coach, Task 19), as [phone, kind, place name].
  def capture_texts
    before = OutboxMessage.where(kind: "notify").pluck(:id)
    yield
    OutboxMessage.where(kind: "notify").where.not(id: before).order(:created_at).map(&:payload)
                 .select { _1["type"].start_with?("invite.") }
                 .map { |p| GymUser.find(p.dig("to", "id")).then { [ _1.phone, p["type"] == "invite.owner" ? :owner_ready : :coach_invite, _1.provider.name ] } }
  end

  test "texts the owner to activate after creating the account" do
    provider = nil
    texts = capture_texts { provider = Admin::ProviderCreation.call(admin: @admin, params: params) }

    assert_equal [ [ "+201001234567", :owner_ready, provider.name ] ], texts
    assert_includes provider.name, "Captain Omar"
    assert_equal true, provider.owner.invite_sms_sent
  end

  test "the owner invite is queued for the Node worker with exactly the contract's keys" do
    provider = Admin::ProviderCreation.call(admin: @admin, params: params)
    row = OutboxMessage.where(kind: "notify").sole

    assert_equal({ "v" => 1, "type" => "invite.owner", "channels" => [ "whatsapp" ], "to" => { "type" => "provider", "id" => provider.owner.id },
                   "refs" => { "gymUserId" => provider.owner.id }, "facts" => {} }, row.payload)
    assert_equal "approved", provider.status
    assert_equal true, provider.owner.invite_sms_sent
  end

  test "an invite that cannot be queued still creates the account, reported as not sent" do
    original = Notify.method(:call!)
    Notify.define_singleton_method(:call!) { |**| raise ActiveRecord::StatementInvalid, "boom" }
    provider = Admin::ProviderCreation.call(admin: @admin, params: params)

    assert_equal "approved", provider.reload.status
    assert_equal false, provider.owner.invite_sms_sent
    assert_equal false, ProviderApp::OwnerInvite.deliver(provider)
  ensure
    Notify.define_singleton_method(:call!, original)
  end

  test "an academy owner has their own name; a private coach owner takes the account name" do
    academy = Admin::ProviderCreation.call(admin: @admin, params: academy_params)
    assert_equal "Hany Fahmy", academy.owner.name
    assert_equal "Nile Academy", academy.name

    trainer = Admin::ProviderCreation.call(admin: @admin, params: params(phone: "1007654321", email: "t@example.com"))
    assert_equal "Captain Omar", trainer.owner.name
  end

  test "an academy needs a valid owner name" do
    error = refused(academy_params(owner_name: ""))
    assert_includes error.errors, "Owner name is invalid."
  end

  def make_provider(phone:, status: "active")
    provider = Provider.create!(name: "Other", kind: "academy", status: "approved")
    GymUser.create!(provider: provider, name: "Member", phone: phone, password_hash: "x", status: status)
  end

  test "creates an approved trainer with an invited owner, branch, audit row" do
    provider = Admin::ProviderCreation.call(admin: @admin, params: params)

    assert_equal %w[trainer approved], [ provider.kind, provider.status ]
    assert_equal 15.0, provider.commission_percent.to_f
    assert_equal [ "padel" ], provider.sport_keys
    assert_not_nil provider.reviewed_at
    assert_not_nil provider.profile_submitted_at
    owner = provider.owner
    assert_equal [ "invited", nil, true, true ], [ owner.status, owner.password_hash, owner.is_owner, owner.coaches ]
    assert_equal [ "Captain Omar", "+201001234567", "omar@example.com", [], nil ],
                 [ owner.name, owner.phone, owner.email, owner.sport_keys, owner.phone_verified_at ]
    branch = provider.branches.sole
    assert_equal [ "active", "giza", "sheikh_zayed", "Zayed Padel" ], [ branch.status, branch.governorate, branch.area, branch.name ]
    change = provider.provider_status_changes.sole
    assert_equal [ @admin.id, nil, "approved", "Created by admin" ], [ change.admin_id, change.from_status, change.to_status, change.reason ]
    assert_equal 15.0, change.commission_percent.to_f
    assert_equal %w[Manager Staff], provider.roles.order(:name).pluck(:name)
  end

  test "accepts string keys and a blank email" do
    provider = Admin::ProviderCreation.call(admin: @admin, params: params(email: "").stringify_keys)

    assert_nil provider.owner.email
  end

  test "a trainer owner always coaches with no own sports" do
    provider = Admin::ProviderCreation.call(admin: @admin, params: params(owner_coaches: "0", owner_sports: [ "yoga" ]))

    assert_equal [ true, [] ], [ provider.owner.coaches, provider.owner.sport_keys ]
  end

  test "blank branch name uses the provider name" do
    provider = Admin::ProviderCreation.call(admin: @admin, params: params(branches: branches_param(branch(name: " "))))

    assert_equal "Captain Omar", provider.branches.sole.name
  end

  test "creates an academy with its list and a coaching owner with sports from it" do
    provider = Admin::ProviderCreation.call(admin: @admin, params: academy_params)

    assert_equal [ "academy", %w[swimming football padel] ], [ provider.kind, provider.sport_keys ]
    assert_equal [ true, %w[swimming football] ], [ provider.owner.coaches, provider.owner.sport_keys ]
    assert_equal "Nile Academy", provider.branches.sole.name
  end

  test "the owner's sports must be in the new academy's list" do
    error = refused(academy_params(sports: [ "swimming" ], owner_sports: [ "padel" ]))

    assert_includes error.errors, "Choose the owner's sports from the academy's sports."
    assert_nil Provider.find_by(name: "Nile Academy")
  end

  test "a new academy needs at least one sport of its own" do
    error = refused(academy_params(sports: [], owner_coaches: "0", owner_sports: []))

    assert_includes error.errors, "Check the academy's sports."
    assert_nil Provider.find_by(name: "Nile Academy")
  end

  test "an old academy-sport form still needs the coaching owner's sport" do
    assert_includes refused(academy_params(sports: [ "tennis" ], owner_sports: [])).errors, "Choose at least one sport for the owner."
  end

  test "academy owner who does not coach needs no sports" do
    provider = Admin::ProviderCreation.call(admin: @admin, params: academy_params(owner_coaches: "0", owner_sports: []))

    assert_equal [ false, [] ], [ provider.owner.coaches, provider.owner.sport_keys ]
  end

  test "a coaching academy owner is assigned to the first branch" do
    provider = Admin::ProviderCreation.call(admin: @admin, params: academy_params)
    branch = provider.branches.sole

    assert_equal [ branch.id ], provider.owner.coach_branches.pluck(:branch_id)
    assert ProviderApp::CoachBranches.assigned?(nil, branch.id, provider: provider)
  end

  test "a non-coaching academy owner and a trainer owner get no branch assignment" do
    academy = Admin::ProviderCreation.call(admin: @admin, params: academy_params(owner_coaches: "0", owner_sports: []))
    trainer = Admin::ProviderCreation.call(admin: @admin, params: params(phone: "1009876543", email: ""))

    assert_empty academy.owner.coach_branches
    assert_not ProviderApp::CoachBranches.assigned?(nil, academy.branches.sole.id, provider: academy)
    assert_empty trainer.owner.coach_branches
  end

  test "stores optional documents as approved" do
    provider = Admin::ProviderCreation.call(admin: @admin, params: params(
      id_front: upload(PNG, "image/png", "front.png"),
      certification: upload(PDF, "application/pdf", "cert.pdf"),
      certification_name: "Padel Level 2", certification_issuer: "Egyptian Padel Federation"
    ))

    docs = provider.documents.order(:kind).to_a
    assert_equal %w[certification id_front], docs.map(&:kind)
    assert_equal %w[approved approved], docs.map(&:status)
    cert = docs.first
    assert_equal [ "Padel Level 2", "Egyptian Padel Federation", "cert.pdf", "application/pdf", PDF.bytesize ],
                 [ cert.name, cert.issuer, cert.original_filename, cert.content_type, cert.byte_size ]
    docs.each do |doc|
      assert ProviderApp::DocumentStorage.under_root?(doc.file_path)
      assert File.exist?(doc.file_path)
    end
    assert_equal PDF, File.binread(cert.file_path)
  end

  test "a certification file needs a name and issuer" do
    error = refused(params(certification: upload(PDF, "application/pdf", "cert.pdf"), certification_name: "Level 2"))

    assert_includes error.errors, "Certification needs a name and issuer."
    assert_equal 0, Provider.count
  end

  test "academy proof is commercial_registration; a certification on an academy is refused" do
    provider = Admin::ProviderCreation.call(admin: @admin, params: academy_params(
      commercial_registration: upload(PDF, "application/pdf", "cr.pdf")
    ))
    assert_equal [ "commercial_registration" ], provider.documents.pluck(:kind)

    refused(academy_params(phone: "1001234599", certification: upload(PDF, "application/pdf", "cert.pdf"),
                           certification_name: "Level 2", certification_issuer: "Federation"))
    refused(params(phone: "1001234598", commercial_registration: upload(PDF, "application/pdf", "cr.pdf")))
    assert_equal 1, Provider.count
  end

  test "refuses a phone used by a nutrition coach" do
    Coach.create!(full_name: "Nutrition", phone: "+201001234567", password_hash: "h")

    error = assert_no_difference("Provider.count") { refused(params) }

    assert_includes error.errors, "Phone already registered."
  end

  test "refuses a phone used by a current provider member" do
    %w[active invited].each do |status|
      member = make_provider(phone: "+201001234567", status: status)
      error = assert_no_difference("Provider.count") { refused(params) }
      assert_includes error.errors, "Phone already registered."
      member.update!(status: "removed")
    end
  end

  test "allows the phone of a removed academy coach" do
    make_provider(phone: "+201001234567", status: "removed")

    provider = Admin::ProviderCreation.call(admin: @admin, params: params)

    assert_equal "+201001234567", provider.owner.phone
  end

  test "phone_taken? checks current members and coaches, ignoring one member" do
    member = make_provider(phone: "+201001234567")

    assert Admin::ProviderCreation.phone_taken?("+201001234567")
    assert_not Admin::ProviderCreation.phone_taken?("+201001234567", except_user_id: member.id)
    assert_not Admin::ProviderCreation.phone_taken?("+201009999999")

    member.update!(status: "removed")
    assert_not Admin::ProviderCreation.phone_taken?("+201001234567")

    Coach.create!(full_name: "Nutrition", phone: "+201001234567", password_hash: "h")
    assert Admin::ProviderCreation.phone_taken?("+201001234567", except_user_id: member.id)
  end

  test "rejects bad sports" do
    [
      params(sports: []),
      params(sports: %w[padel tennis]),
      params(sports: [ "chess" ]),
      academy_params(owner_sports: []),
      academy_params(owner_sports: %w[football swimming tennis padel yoga fitness])
    ].each do |bad|
      error = refused(bad)
      assert(error.errors.any? { |message| message.start_with?("Choose") }, bad.inspect)
    end
    assert_includes refused(params(sports: [])).errors, "Choose the sport."
    assert_includes refused(academy_params(owner_sports: [])).errors, "Choose at least one sport for the owner."
    assert_equal 0, Provider.count
  end

  test "rejects a blank or mismatched area" do
    [ { area: "maadi" }, { area: "" }, { governorate: "", area: "" }, { governorate: "alex" } ].each do |bad|
      errors = refused(params(branches: branches_param(branch(bad)))).errors
      assert_includes errors, "Branch 1: choose a governorate and area.", bad.inspect
    end
    assert_equal 0, Provider.count
  end

  test "creates every branch in form order, first defaults to the provider name" do
    provider = Admin::ProviderCreation.call(admin: @admin, params: params(branches: branches_param(
      branch, branch(name: "Zayed", governorate: "giza", area: "sheikh_zayed"), branch(name: "Maadi", governorate: "cairo", area: "maadi")
    )))
    branches = provider.branches.order(:created_at)

    assert_equal [ "Captain Omar", "Zayed", "Maadi" ], branches.pluck(:name)
    assert_equal [ %w[giza sheikh_zayed], %w[giza sheikh_zayed], %w[cairo maadi] ], branches.pluck(:governorate, :area)
    assert_equal [ "active" ], branches.pluck(:status).uniq
  end

  test "branch indexes are ordered numerically, not as text" do
    list = { "10" => branch(name: "Third"), "2" => branch(name: "Second"), "1" => branch(name: "First") }
    provider = Admin::ProviderCreation.call(admin: @admin, params: params(branches: list))

    assert_equal %w[First Second Third], provider.branches.order(:created_at).pluck(:name)
  end

  test "academy coaching owner is assigned to every branch" do
    provider = Admin::ProviderCreation.call(admin: @admin, params: academy_params(branches: branches_param(branch, branch(name: "Second"))))

    assert_equal 2, provider.owner.coach_branches.count
  end

  test "trainer gets no coach_branches" do
    provider = Admin::ProviderCreation.call(admin: @admin, params: params(branches: branches_param(branch, branch(name: "B"), branch(name: "C"))))

    assert_equal 3, provider.branches.count
    assert_equal 0, provider.owner.coach_branches.count
  end

  test "branch 2 without a name is rejected and nothing is created" do
    error = refused(params(branches: branches_param(branch, branch)))

    assert_includes error.errors, "Branch 2: name is required."
    assert_equal 0, Provider.count
    assert_equal 0, Branch.count
  end

  test "a blank extra branch is an error" do
    errors = refused(params(branches: branches_param(branch, { name: "", governorate: "", area: "" }))).errors

    assert_includes errors, "Branch 2: name is required."
    assert_includes errors, "Branch 2: choose a governorate and area."
  end

  test "duplicate branch names are rejected" do
    errors = refused(params(branches: branches_param(branch, branch(name: "captain omar ")))).errors

    assert_includes errors, "Branch names must be different."
  end

  test "more than 20 branches is rejected" do
    list = (1..21).map { |i| branch(name: "B#{i}") }
    assert_includes refused(params(branches: branches_param(*list))).errors, "At most 20 branches."

    ok = (1..20).map { |i| branch(name: "B#{i}") }
    assert_equal 20, Admin::ProviderCreation.call(admin: @admin, params: params(branches: branches_param(*ok))).branches.count
  end

  test "a branch name over 100 characters is rejected with its position" do
    long = "x" * 101
    errors = refused(params(branches: branches_param(branch, branch(name: long)))).errors
    assert_includes errors, "Branch 2: name is too long."

    assert_includes refused(params(branches: branches_param(branch(name: long)))).errors, "Branch 1: name is too long."
    assert_equal 1, Admin::ProviderCreation.call(admin: @admin, params: params(branches: branches_param(branch(name: "y" * 100)))).branches.count
  end

  test "invalid provider name with a blank branch 1 name reports only the provider name" do
    errors = refused(params(name: "", branches: branches_param(branch))).errors

    assert_includes errors, "Name is invalid."
    assert_not_includes errors, "Branch 1: name is required."
  end

  test "no branches is rejected" do
    assert_includes refused(params(branches: {})).errors, "Add at least one branch."
    assert_includes refused(params.except(:branches)).errors, "Add at least one branch."
  end

  test "rejects commission outside 0-100 or blank" do
    [ "-1", "100.5", "", "abc", nil ].each do |bad|
      assert_includes refused(params(commission: bad)).errors, "Commission must be a number from 0 to 100.", bad.inspect
    end
    assert_equal 0, Provider.count
  end

  test "rejects kind gym" do
    [ "gym", "", nil ].each do |bad|
      assert_includes refused(params(kind: bad)).errors, "Choose private coach or academy.", bad.inspect
    end
    assert_equal 0, Provider.count
  end

  test "a bad file creates nothing and leaves no files on disk" do
    before = stored_files
    error = refused(params(
      id_front: upload(PDF, "application/pdf", "front.pdf"),
      id_back: upload("hello", "text/plain", "back.txt")
    ))

    assert_includes error.errors, "ID back: file must be a JPG, PNG or PDF up to 10 MB."
    assert_equal 0, Provider.count
    assert_equal before, stored_files
  end

  test "a phone taken by a racing request is a friendly error and creates nothing" do
    swap_method(Role, :seed_system!, ->(_provider) { raise ActiveRecord::RecordNotUnique, "gym_users_phone_unique" }) do
      error = refused(params(id_front: upload(PNG, "image/png", "front.png")))
      assert_equal [ "Phone already registered." ], error.errors
    end

    assert_equal 0, Provider.count
    assert_equal 0, GymUser.count
  end

  test "a failure while saving documents deletes the files already stored" do
    before = stored_files
    calls = 0
    original = ProviderApp::DocumentStorage.method(:save)
    failing_save = lambda do |provider, file|
      calls += 1
      raise Errno::ENOSPC if calls == 2
      original.call(provider, file)
    end
    swap_method(ProviderApp::DocumentStorage, :save, failing_save) do
      error = refused(params(id_front: upload(PNG, "image/png", "front.png"), id_back: upload(PNG, "image/png", "back.png")))
      assert_equal [ "Could not create the provider. Please try again." ], error.errors
    end

    assert_equal 2, calls

    assert_equal 0, Provider.count
    assert_equal before, stored_files
  end

  test "collects several errors at once" do
    error = refused(params(name: "", commission: "150", phone: "abc"))

    assert_includes error.errors, "Name is invalid."
    assert_includes error.errors, "Commission must be a number from 0 to 100."
    assert_includes error.errors, "Phone is invalid."
  end

  test "the created owner can activate in the coach app" do
    provider = Admin::ProviderCreation.call(admin: @admin, params: params)
    owner = provider.owner

    otp = ProviderApp::Activation.request_otp(phone: owner.phone, country: "EG")
    result = ProviderApp::Activation.activate(phone: owner.phone, country: "EG", code: otp[:devCode], password: "Secret123")

    assert_equal "active", owner.reload.status
    assert_equal "approved", result[:provider][:status]
  end

  # Quick book link M2: a place made in admin gets its short name in the same transaction (fill_link_slug).
  test "an academy made in admin gets a link slug" do
    provider = Admin::ProviderCreation.call(admin: @admin, params: academy_params(name: "Nile Academy Qx"))

    assert_equal "nile-academy-qx", provider.link_slug
  end
end
