require "active_support/concern"
require "concerns_on_rails/support/batch_ops"
require "concerns_on_rails/support/column_guard"
require "concerns_on_rails/support/edge_space"
require "concerns_on_rails/support/transform_backstop"

module ConcernsOnRails
  module Models
    # Lightweight, dependency-free tagging over a single string column.
    # Tags are stored delimiter-joined in one column — no join tables, no
    # tagging engine — so it works on any database, including SQLite.
    #
    #   class Article < ApplicationRecord
    #     include ConcernsOnRails::Taggable
    #
    #     taggable_by :tags                       # default column :tags
    #     # taggable_by :skills, downcase: true   # custom column, case-folded
    #   end
    #
    #   a = Article.new
    #   a.tag_list = "Ruby, Rails, Ruby"          # accepts a String or an Array
    #   a.tag_list                                 # => ["Ruby", "Rails"]  (stripped + de-duped)
    #   a.add_tags("api"); a.remove_tags("Rails")
    #   a.tagged_with?("ruby")                     # membership predicate
    #   a.save!
    #
    #   Article.tagged_with("ruby", "rails")          # records carrying BOTH tags
    #   Article.tagged_with("ruby", "go", any: true)  # records carrying ANY tag
    #   Article.all_tags                               # sorted unique tags in use
    #   Article.published.tag_counts(limit: 20)        # { "ruby" => 12, "rails" => 7, ... } for a tag cloud
    #
    # Notes:
    #   * Matching is boundary-safe ("rail" does not match "rails").
    #   * `tagged_with` matches case-INsensitively on every adapter — LIKE on
    #     SQLite and MySQL, ILIKE on PostgreSQL — so one call means one thing
    #     everywhere (how non-ASCII characters fold is still the database
    #     collation's business). The Ruby-side helpers (`tagged_with?`,
    #     `all_tags`, `tag_counts`) compare exactly, so `downcase: true`, which
    #     folds on write, is what makes the scope and the helpers agree.
    #   * A tag cannot contain the delimiter (default ",") — input containing
    #     it is split into multiple tags on the spot (`add_tags("a,b")` adds
    #     "a" and "b"), everywhere, so what you read back always matches what
    #     a save would have produced. Under a delimiter that overlaps itself
    #     ("--") a tag also cannot END with the start of it ("a-"): the join
    #     "a---b" would read back as "a" and "-b", so the trailing part is
    #     dropped when the tag is cleaned (and a leading "-" likewise, which
    #     would make tagged_with("b") match "-b").
    #   * `tagged_with` (SQL) matches the NORMALIZED column form: tags joined by
    #     the bare delimiter ("ruby,rails"). Writes through the model always
    #     produce it; rows written around the callbacks (update_column, raw
    #     SQL, imports) as "ruby, rails" are not found until repaired with
    #     `Model.normalize_tags!`.
    #   * Reach for acts-as-taggable-on when you need tag contexts, ownership,
    #     or polymorphic tags shared across models.
    module Taggable
      extend ActiveSupport::Concern

      LABEL = "ConcernsOnRails::Models::Taggable".freeze
      DEFAULT_FIELD = :tags
      DEFAULT_DELIMITER = ",".freeze
      # Same LIKE-escaping contract as Models::Searchable: the adapter quotes
      # the escape character for us, so a backslash is portable here.
      LIKE_ESCAPE = "\\".freeze
      LIKE_SPECIAL = /[\\%_]/

      included do
        class_attribute :taggable_field, instance_accessor: false, default: DEFAULT_FIELD
        class_attribute :taggable_delimiter, instance_accessor: false, default: DEFAULT_DELIMITER
        class_attribute :taggable_downcase, instance_accessor: false, default: false
        # Whether taggable_by has run (the :tags default is only a fallback) —
        # Encryptable's macro-time guard checks declared columns only.
        class_attribute :taggable_declared, instance_accessor: false, default: false
      end

      # Real module (not `class_methods do`) so the private query helpers live
      # under a single `private`. ActiveSupport::Concern auto-extends ClassMethods.
      module ClassMethods
        include ConcernsOnRails::Support::ColumnGuard

        # Configure the tag column. See the module docs for the DSL.
        def taggable_by(field = DEFAULT_FIELD, delimiter: DEFAULT_DELIMITER, downcase: false)
          # An empty delimiter would split every stored value into characters.
          raise ArgumentError, "#{LABEL}: delimiter: must be a non-empty String" if delimiter.to_s.empty?

          taggable_guard_encryptable!(field.to_sym)
          self.taggable_field = field.to_sym
          self.taggable_delimiter = delimiter.to_s
          self.taggable_downcase = downcase
          self.taggable_declared = true
          ensure_columns!(LABEL, taggable_field, types: :string)

          before_validation :taggable_normalize!
          after_validation :taggable_record_validated
          # Backstop for the saves that skip validation — update_attribute,
          # save(validate: false) — which stored "ruby, rails" where
          # tagged_with only matches "ruby,rails". Run by the shared
          # PREPENDED dispatcher (Support::TransformBackstop) in
          # before_validation order, so a sibling's earlier before_save sees
          # the stored form. Re-declaring moves it to the end of that order,
          # as re-registering the before_validation above moves that.
          ConcernsOnRails::Support::TransformBackstop.install(self, :taggable_normalize_unvalidated)
        end

        # Records carrying the given tags. `any: true` matches ANY tag (OR);
        # the default requires ALL tags (AND). Returns a chainable relation.
        def tagged_with(*names, any: false)
          # The macro-time guards cover every declared column; this catches the
          # undeclared :tags default (see taggable_guard_encryptable!).
          taggable_guard_encryptable!(taggable_field)
          tags = taggable_clean_all(names)
          return all if tags.empty?

          predicates = tags.map { |tag| taggable_predicate(tag) }
          return where(predicates.reduce { |memo, node| memo.or(node) }) if any

          predicates.reduce(all) { |memo, node| memo.where(node) }
        end

        # Rewrite every tagged row in the current scope to the normalized
        # column form — the form the before_validation hook writes and the
        # form `tagged_with` matches (its SQL is boundary-safe on the
        # delimiter, so a row stored as "ruby, rails" by update_column / raw
        # SQL / an import is invisible to it, though tagged_with? finds it).
        # One update_columns per row that actually changes — deliberately no
        # validations, callbacks or updated_at bump (Sanitizable's
        # sanitize_all! contract), inside one transaction. Returns the
        # Integer count of rows rewritten; idempotent. Rows hidden by a
        # default_scope need `unscoped.normalize_tags!`.
        def normalize_tags!
          field = taggable_field
          tagged = where.not(field => nil)
          ConcernsOnRails::Support::BatchOps.run(tagged, label: LABEL, message: "failed to normalize tags") do |record|
            raw = record[field]
            normalized = taggable_join(taggable_split(raw))
            normalized == raw ? :skip : record.update_columns(field => normalized)
          end
        end

        # All distinct tags currently stored across the table, sorted.
        # distinct + NULL filter dedupe DB-side, so identical tag strings ship
        # over the wire once instead of once per row.
        #
        # reorder(nil) drops any inherited ORDER BY: PostgreSQL rejects
        # SELECT DISTINCT ordered by a column outside the select list ("for
        # SELECT DISTINCT, ORDER BY expressions must appear in select list"),
        # and Models::Sortable installs exactly such a default_scope — so
        # Taggable + Sortable raised on Postgres while passing on SQLite,
        # which permits it. The ordering is meaningless here anyway: the
        # result is sorted in Ruby below.
        def all_tags
          taggable_count_scope.where.not(taggable_field => nil)
               .distinct
               .pluck(taggable_field)
               .flat_map { |raw| taggable_split(raw) }
               .uniq.sort
        end

        # Tag => number of records carrying it, ordered by count desc then tag
        # asc (a Hash keeps insertion order, so `.first(n)` / `.keys` are the
        # cloud). Relation-aware: `Article.published.tag_counts`. One GROUP BY
        # query on the raw column — identical tag strings ship once with their
        # row count and are split in Ruby, so the cost scales with DISTINCT tag
        # strings, not rows. `limit:` keeps the top N.
        def tag_counts(limit: nil)
          counts = Hash.new(0)
          taggable_count_scope.where.not(taggable_field => nil)
                              .group(taggable_field).count.each do |raw, rows|
            taggable_split(raw).each { |tag| counts[tag] += rows }
          end
          ordered = counts.sort_by { |tag, count| [-count, tag] }
          ordered = ordered.first([limit.to_i, 0].max) if limit
          ordered.to_h
        end

        # The rows to tally. A caller's select/group/order cannot survive the
        # GROUP BY (COUNT(a, b) is invalid SQL, an array group key is
        # meaningless, and a trailing ORDER BY breaks Postgres), so they are
        # stripped. limit/offset genuinely pick rows, so they are honoured by
        # resolving the window to ids first -- with the relation's own
        # group/having/order intact (an ORDER BY aggregate needs its GROUP BY;
        # BatchOps.limited_keys also handles DISTINCT) -- and MySQL rejects
        # LIMIT inside an IN subquery, so the ids come back through Ruby. The
        # window is bounded by definition, so that stays cheap.
        def taggable_count_scope
          relation = all
          unless (relation.limit_value || relation.offset_value) && primary_key
            return relation.except(:select, :group, :order)
          end

          unscoped.where(primary_key => ConcernsOnRails::Support::BatchOps.limited_keys(relation, primary_key))
        end

        # Split a raw stored column value into a normalized tag array. An Array
        # is cleaned item by item: joining it first would let a tag's end and
        # the delimiter's start run together.
        def taggable_split(raw)
          taggable_clean_all(raw.is_a?(Array) ? raw : [raw])
        end

        # The stored column form of a tag array (nil when empty).
        def taggable_join(tags)
          tags.empty? ? nil : tags.join(taggable_delimiter)
        end

        # Normalize a single tag (strip + optional downcase). String#strip is
        # ASCII-only: a tag pasted with a no-break space ("ruby\u00A0") was
        # kept as a distinct tag that tagged_with("ruby") never found, though
        # it looked identical in all_tags.
        def taggable_clean(tag)
          tag = taggable_trim_straddle(Support::EdgeSpace.strip(tag.to_s))
          taggable_downcase ? tag.downcase : tag
        end

        # A tag that ENDS with the start of a self-overlapping delimiter would
        # swallow part of it when joined: with delimiter "--", ["a-", "b"]
        # joins to "a---b", which splits as ["a", "-b"] — so the tag was never
        # stored as given, and tagged_with("a-") could not find it. A tag that
        # STARTS with the end of one ("-b") reads back, but the LIKE behind
        # tagged_with("b") ("%--b") matches "x---b". Such a trailing/leading
        # part is dropped, as the delimiter itself splits a tag (a delimiter
        # with no overlap with itself — "," or ", " — has none).
        def taggable_trim_straddle(tag)
          prefixes, suffixes = taggable_straddle_parts
          return tag if prefixes.empty?

          loop do
            trimmed = taggable_trim_edges(tag, prefixes, suffixes)
            return tag if trimmed == tag

            tag = trimmed
          end
        end

        def taggable_trim_edges(tag, prefixes, suffixes)
          trailing = prefixes.find { |prefix| tag.end_with?(prefix) }
          tag = tag[0, tag.length - trailing.length] if trailing
          leading = suffixes.find { |suffix| tag.start_with?(suffix) }
          tag = tag[leading.length..] if leading
          Support::EdgeSpace.strip(tag)
        end

        # For each period k of the delimiter d (d == d[0, k] + d[k..], i.e.
        # d[k..] == d[0, d.length - k]): its first k characters, and its last
        # k. A tag ending in the first, followed by d, holds d one place early;
        # a tag starting with the last, after d, does the same.
        def taggable_straddle_parts
          delimiter = taggable_delimiter
          lengths = (1...delimiter.length).select { |len| delimiter[len..] == delimiter[0, delimiter.length - len] }
          [lengths.map { |len| delimiter[0, len] }, lengths.map { |len| delimiter[-len, len] }]
        end
        private :taggable_trim_straddle, :taggable_trim_edges, :taggable_straddle_parts

        private

        # An `encryptable` column holds ciphertext under a random IV, so
        # tagged_with's LIKE silently matched nothing (all_tags, decrypted in
        # Ruby, still listed the tags). Mirror of Encryptable's macro-time
        # guard for the reverse order (taggable_by declared AFTER encryptable),
        # and tagged_with's call-time backstop.
        def taggable_guard_encryptable!(field)
          return unless respond_to?(:encryptable_rules) && encryptable_rules.key?(field)

          raise ArgumentError,
                "#{LABEL}: ':#{field}' is encrypted (Encryptable), so tagged_with's LIKE would run against the " \
                "ciphertext and never match. Tag a non-encrypted column instead."
        end

        # Splits each entry on the delimiter before cleaning: a tag can never
        # contain the delimiter (the column format has no way to escape it),
        # so "a,b" was ALWAYS going to read back as two tags after the next
        # normalize pass — splitting here makes that immediate and uniform
        # instead of a silent later surprise.
        def taggable_clean_all(names)
          names.flatten
               .flat_map { |t| t.to_s.split(taggable_delimiter) }
               .map { |t| taggable_clean(t) }
               .reject(&:blank?).uniq
        end

        # Boundary-safe match for one tag against the delimiter-joined column:
        # the tag alone, first, last, or somewhere in the middle. Built from
        # Arel's `matches` rather than a hand-written LIKE string for two
        # reasons.
        #
        # 1. The ESCAPE character is then quoted by the adapter. An inlined
        #    `ESCAPE '\'` is a syntax error on MySQL, where a backslash escapes
        #    its own closing quote inside a string literal, even though the very
        #    same text is fine on SQLite and on PostgreSQL.
        # 2. `case_sensitive: false` emits ILIKE on PostgreSQL, whose LIKE —
        #    unlike SQLite's, and unlike MySQL's under a default _ci collation —
        #    is case-sensitive, so `tagged_with` used to mean something
        #    different there.
        #
        # An explicit ESCAPE is still what makes a tag containing `_` or `%`
        # match literally (SQLite has no default LIKE escape).
        def taggable_predicate(tag)
          column = arel_table[taggable_field]
          # Escape the delimiter too (not just the tag): a delimiter that is a
          # LIKE wildcard (% or _) must match literally.
          delim = taggable_escape_like(taggable_delimiter)
          escaped = taggable_escape_like(tag)
          [escaped, "#{escaped}#{delim}%", "%#{delim}#{escaped}", "%#{delim}#{escaped}#{delim}%"]
            .map { |pattern| column.matches(pattern, LIKE_ESCAPE, false) }
            .reduce { |memo, node| memo.or(node) }
        end

        # Treat the user's tag as a LIKE literal: %, _ and \ are not wildcards.
        def taggable_escape_like(str)
          str.gsub(LIKE_SPECIAL) { |char| "#{LIKE_ESCAPE}#{char}" }
        end
      end

      # ---- instance methods ----

      def tag_list
        self.class.taggable_split(self[self.class.taggable_field])
      end

      def tag_list=(value)
        tags = taggable_coerce(value)
        self[self.class.taggable_field] = self.class.taggable_join(tags)
      end

      def add_tags(*names)
        self.tag_list = tag_list + names.flatten
        tag_list
      end
      alias add_tag add_tags

      def remove_tags(*names)
        drop = taggable_coerce(names.flatten)
        self.tag_list = tag_list.reject { |t| drop.include?(t) }
        tag_list
      end
      alias remove_tag remove_tags

      # AND semantics for delimiter-containing input, mirroring the class-level
      # tagged_with default: tagged_with?("a,b") is true when BOTH tags are set.
      def tagged_with?(tag)
        parts = taggable_coerce(tag)
        parts.any? && (parts - tag_list).empty?
      end
      alias has_tag? tagged_with?

      private

      # before_validation hook — re-normalize whatever sits in the column, covering
      # direct `record.tags = "..."` assignment, not just the tag_list= setter.
      # Remembers the value it left the column holding, so the before_save
      # backstop can tell "already normalized" from "changed since".
      def taggable_normalize!
        @taggable_normalized = taggable_rewrite_column
      end

      # Re-recorded once validation is over: a later before_validation — a
      # sibling's (Normalizable's :squish) or the app's own — may rewrite a
      # field this pass handled, and what validation accepted is what the
      # save stores. Compared against the value as it stood BEFORE that
      # rewrite, the backstop ran a non-idempotent Proc a second time.
      def taggable_record_validated
        @taggable_normalized = self[self.class.taggable_field].dup unless @taggable_normalized.nil?
      end

      # Normalize only when before_validation did not, or the column changed
      # after it ran (an in-place mutation included). The record is cleared
      # for the next save.
      def taggable_normalize_unvalidated
        normalized = @taggable_normalized
        @taggable_normalized = nil
        return if !normalized.nil? && self[self.class.taggable_field] == normalized

        taggable_rewrite_column
      end

      # The normalized column value (a copy), or nil when there was nothing
      # to normalize.
      def taggable_rewrite_column
        field = self.class.taggable_field
        # A partial `select` load lacks the column: reading it would raise
        # MissingAttributeError, and there is nothing to normalize.
        return unless has_attribute?(field)

        raw = self[field]
        return if raw.nil?

        self[field] = self.class.taggable_join(self.class.taggable_split(raw))
        ConcernsOnRails::Support::TransformBackstop.wrote(self, field)
        self[field].dup
      end

      # Funnel every input shape through taggable_split so Strings and Arrays
      # (and Array items that themselves contain the delimiter) normalize
      # identically.
      def taggable_coerce(value)
        self.class.taggable_split(value.is_a?(Array) ? value : value.to_s)
      end
    end
  end
end
