require "test_helper"

class Admin::SearchTest < ActiveSupport::TestCase
  def make_client(name, phone)
    Client.create!(full_name: name, phone: phone, password_hash: "h", email: "#{SecureRandom.hex(4)}@x.com")
  end

  setup do
    @sara = make_client("سارة أحمد", "+201012345678")
    @other = make_client("100% Fit_Club", "+201112223333")
  end

  def found(q) = Client.search(q).pluck(:id)

  test "phone in local, spaced, international and Arabic digit forms" do
    [ "01012345678", "010 1234 5678", "+201012345678", "+20 101 234 5678", "٠١٠١٢٣٤٥٦٧٨", "00201012345678" ].each do |q|
      assert_includes found(q), @sara.id, q
      assert_not_includes found(q), @other.id, q
    end
  end

  test "names ignore letter variants and tashkeel" do
    assert_includes found("ساره احمد"), @sara.id
    assert_includes found("سَارَة"), @sara.id
    assert_includes found("اِحمد"), @sara.id
  end

  test "LIKE characters match literally" do
    assert_equal [ @other.id ], found("100%")
    assert_equal [ @other.id ], found("Fit_")
    assert_equal [ @other.id ], found("%")
    assert_empty found("\\")
  end
end
