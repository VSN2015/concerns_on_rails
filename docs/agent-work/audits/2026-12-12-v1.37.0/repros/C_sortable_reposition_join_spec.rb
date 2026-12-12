require "/Users/sang/Projects/individual-projects/concerns_on_rails/spec/spec_helper"

describe "C Sortable reposition! over a joined (has_many) relation" do
  before do
    ActiveRecord::Schema.define do
      create_table :c_tasks, force: true do |t|
        t.integer :position
      end
      create_table :c_tags, force: true do |t|
        t.integer :c_task_id
        t.string :name
      end
    end
    stub_const("CTag", Class.new(TestModel) { self.table_name = "c_tags" })
    stub_const("CTask", Class.new(TestModel) do
      self.table_name = "c_tasks"
      include ConcernsOnRails::Models::Sortable
      has_many :c_tags, class_name: "CTag", foreign_key: :c_task_id
      sortable_by :position
    end)
  end

  after do
    ActiveRecord::Base.connection.drop_table(:c_tasks)
    ActiveRecord::Base.connection.drop_table(:c_tags)
  end

  it "numbers each row once (contiguous positions) when the relation joins a has_many" do
    a, b, c = 3.times.map { CTask.create! }
    [a, b, c].each { |t| 2.times { CTag.create!(c_task_id: t.id, name: "x") } }

    count = CTask.joins(:c_tags).where(c_tags: { name: "x" }).reposition!([c.id])

    expect(CTask.unscoped.order(:position).pluck(:id, :position)).to eq([[c.id, 1], [a.id, 2], [b.id, 3]])
    expect(count).to eq(3)
  end

  it "missing: :raise reports the number of missing RECORDS" do
    a, b, c = 3.times.map { CTask.create! }
    [a, b, c].each { |t| 2.times { CTag.create!(c_task_id: t.id, name: "x") } }
    expect { CTask.joins(:c_tags).reposition!([c.id], missing: :raise) }
      .to raise_error(ArgumentError, /\b2 record\(s\)/)
  end
end
