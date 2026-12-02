require "/Users/sang/Projects/individual-projects/concerns_on_rails/spec/spec_helper"

RSpec.describe "D: extend_expiry! with a negative by: expires the record without hooks" do
  before do
    ActiveRecord::Schema.define do
      create_table :d_tokens, force: true do |t|
        t.datetime :expires_at
      end
    end
  end

  after { ActiveRecord::Base.connection.drop_table(:d_tokens, if_exists: true) }

  let(:klass) do
    Class.new(TestModel) do
      self.table_name = "d_tokens"
      include ConcernsOnRails::Models::Expirable
      attr_accessor :expired_hooks

      def after_expire
        (self.expired_hooks ||= []) << :after_expire
      end
    end
  end

  it "either refuses a negative extension or fires the expire hooks when it expires the record" do
    token = klass.create!(expires_at: 1.hour.from_now)
    expect(token.expired?).to be(false)

    result = begin
      token.extend_expiry!(by: -1.day)
    rescue ArgumentError
      :refused
    end

    next if result == :refused

    # The write expired a live record: the after_expire contract says it fires.
    expect(token.reload.expired?).to be(true)
    expect(token.expired_hooks).to eq([:after_expire])
  end
end
