require "/Users/sang/Projects/individual-projects/concerns_on_rails/spec/spec_helper"

# Rails' own fresh_when(last_modified: Date) works (Date#httpdate, compared via the
# re-parsed header). Cacheable compares `last_modified.to_i`, which Date lacks, so
# any client sending If-Modified-Since turns a 304/200 into a 500.
RSpec.describe "H repro: Cacheable last_modified given as a Date" do
  req = Struct.new(:request_method, :headers, :format, :query_string)

  def build(headers)
    base = Class.new(FakeController) { def self.before_action(*); end; def self.after_action(*); end }
    klass = Class.new(base) do
      include ConcernsOnRails::Controllers::Cacheable
      http_cache_actions :show, max_age: 60
    end
    c = klass.new
    r = Struct.new(:request_method, :headers, :format, :query_string).new("GET", headers, nil, nil)
    c.define_singleton_method(:request) { r }
    c.define_singleton_method(:action_name) { "show" }
    c
  end

  it "answers 304 for an If-Modified-Since at/after a Date last_modified" do
    c = build("If-Modified-Since" => Time.utc(2026, 1, 2).httpdate)
    expect(c.stale_resource?(etag: nil, last_modified: Date.new(2026, 1, 1))).to be(false)
  end

  it "answers fresh (true) for an older If-Modified-Since" do
    c = build("If-Modified-Since" => Time.utc(2025, 1, 1).httpdate)
    expect(c.stale_resource?(last_modified: Date.new(2026, 1, 1))).to be(true)
  end
end
