require "/Users/sang/Projects/individual-projects/concerns_on_rails/spec/spec_helper"

# Relation destroy_all on a trash-scoped relation with a partial select: the
# live half goes through BatchOps.run (full_rows), but the purge half of
# ContextualDestroy.destroy_streaming iterates the caller's partial select as
# is, so the hard destroy runs on a record missing its columns.
RSpec.describe "C: trash purge on a partial select" do
  before do
    ActiveRecord::Schema.define do
      create_table :c_ps_authors, force: true do |t|
        t.integer :c_ps_notes_count, default: 0, null: false
      end
      create_table :c_ps_notes, force: true do |t|
        t.integer :c_ps_author_id
        t.string :title
        t.datetime :deleted_at
        t.integer :lock_version, default: 0, null: false
      end
    end
    author_class = Class.new(TestModel) { self.table_name = "c_ps_authors" }
    stub_const("CPsAuthor", author_class)
    note_class = Class.new(TestModel) do
      self.table_name = "c_ps_notes"
      include ConcernsOnRails::Models::SoftDeletable
    end
    stub_const("CPsNote", note_class)
    note_class.belongs_to :c_ps_author, class_name: "CPsAuthor", counter_cache: :c_ps_notes_count, optional: true
  end

  after do
    ActiveRecord::Base.connection.drop_table(:c_ps_notes, if_exists: true)
    ActiveRecord::Base.connection.drop_table(:c_ps_authors, if_exists: true)
  end

  it "purges a trashed row selected with select(:id) like a full one" do
    author = CPsAuthor.create!
    note = CPsNote.create!(c_ps_author: author, title: "t")
    note.soft_delete!
    expect(author.reload.c_ps_notes_count).to eq(1)

    CPsNote.only_deleted.select(:id).destroy_all

    expect(CPsNote.unscoped.where(id: note.id)).not_to exist
    expect(author.reload.c_ps_notes_count).to eq(0)
  end

  it "control: the same purge without select" do
    author = CPsAuthor.create!
    note = CPsNote.create!(c_ps_author: author, title: "t")
    note.soft_delete!
    CPsNote.only_deleted.destroy_all
    expect(CPsNote.unscoped.where(id: note.id)).not_to exist
    expect(author.reload.c_ps_notes_count).to eq(0)
  end
end

RSpec.describe "C: trash purge on a partial select (no lock_version: silent counter drift)" do
  before do
    ActiveRecord::Schema.define do
      create_table :c_ps2_authors, force: true do |t|
        t.integer :c_ps2_notes_count, default: 0, null: false
      end
      create_table :c_ps2_notes, force: true do |t|
        t.integer :c_ps2_author_id
        t.datetime :deleted_at
      end
    end
    stub_const("CPs2Author", Class.new(TestModel) { self.table_name = "c_ps2_authors" })
    stub_const("CPs2Note", Class.new(TestModel) do
      self.table_name = "c_ps2_notes"
      include ConcernsOnRails::Models::SoftDeletable
    end)
    CPs2Note.belongs_to :c_ps2_author, class_name: "CPs2Author", counter_cache: :c_ps2_notes_count, optional: true
  end

  after do
    ActiveRecord::Base.connection.drop_table(:c_ps2_notes, if_exists: true)
    ActiveRecord::Base.connection.drop_table(:c_ps2_authors, if_exists: true)
  end

  it "decrements the parent's counter cache when purging via select(:id)" do
    author = CPs2Author.create!
    note = CPs2Note.create!(c_ps2_author: author)
    note.soft_delete!
    CPs2Note.only_deleted.select(:id).destroy_all
    expect(CPs2Note.unscoped.where(id: note.id)).not_to exist
    expect(author.reload.c_ps2_notes_count).to eq(0)
  end
end
