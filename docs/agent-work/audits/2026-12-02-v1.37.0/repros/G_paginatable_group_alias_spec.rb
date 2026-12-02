require "/Users/sang/Projects/individual-projects/concerns_on_rails/spec/spec_helper"

describe "G Paginatable grouped relation whose GROUP BY names a SELECT alias" do
  before do
    ActiveRecord::Schema.define do
      create_table :g_widgets, force: true do |t|
        t.string :name
      end
    end
    %w[a A b B c].each { |n| GWidget.create!(name: n) }
  end

  after do
    ActiveRecord::Base.connection.drop_table(:g_widgets)
  end


  let(:controller) { Class.new(FakeController) { include ConcernsOnRails::Controllers::Paginatable }.new }

  # GROUP BY an output alias is valid on SQLite, MySQL and PostgreSQL.
  it "counts the groups instead of raising (no HAVING)" do
    relation = GWidget.select("lower(name) AS lname, COUNT(*) AS n").group("lname")
    expect(relation.to_a.size).to eq(3) # the relation itself is valid SQL
    records = controller.paginated(relation)
    expect(records.to_a.size).to eq(3)
    expect(controller.response.headers["X-Total-Count"]).to eq("3")
  end
end

class GWidget < TestModel
  self.table_name = "g_widgets"
end
