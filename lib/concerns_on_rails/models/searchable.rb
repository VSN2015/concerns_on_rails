require "active_support/concern"
require "concerns_on_rails/support/column_guard"
require "concerns_on_rails/support/edge_space"
require "concerns_on_rails/support/scalar_param"

module ConcernsOnRails
  module Models
    # LIKE-based search across one or more columns.
    #
    #   class Article < ApplicationRecord
    #     include ConcernsOnRails::Searchable
    #
    #     searchable_by :title, :body                                  # defaults below
    #     searchable_by :title, :body, mode: :all                      # every term must match
    #     searchable_by :sku,         match: :prefix                   # "abc" -> "abc%"
    #     searchable_by :code,        match: :exact, case_sensitive: true
    #     searchable_by :title, :body, ranked: true                    # best matches first
    #   end
    #
    #   Article.search("hello")            # WHERE title ILIKE '%hello%' OR body ILIKE '%hello%'
    #   Article.search("")                 # no-op — returns the full relation
    #   Article.search("foo").where(...)   # chainable like any scope
    #   Article.search("foo", ranked: true) # per-call ranking override
    #
    # Options (all optional; the defaults reproduce a single-term, case-insensitive
    # "contains" search across the given columns):
    #   mode:           :any (default) treats the whole query as one term;
    #                   :all splits on whitespace and requires every term to match.
    #   match:          :contains (default, "%q%"), :prefix ("q%"), or :exact ("q").
    #   case_sensitive: false (default) emits ILIKE on Postgres; true emits LIKE.
    #                   NOTE: this only affects Postgres. On MySQL/SQLite, LIKE
    #                   case sensitivity is governed by the column collation, so
    #                   the flag is effectively a no-op there.
    #   ranked:         false (default). true orders results by relevance: exact
    #                   matches, then prefix matches, then substring matches, and
    #                   within a tier the earlier-declared column wins. Implemented
    #                   as a portable CASE expression (no full-text index needed);
    #                   the relation's existing ORDER BY becomes the tiebreaker.
    #                   `search(q, ranked: true/false)` overrides per call and
    #                   `search_rank(q)` exposes the expression for select/pluck.
    #                   A grouped or DISTINCT relation is returned unranked.
    #
    # Uses Arel's `matches`. The query is escaped before interpolation, so
    # `%` / `_` / `\` from user input are treated as literals.
    module Searchable
      extend ActiveSupport::Concern

      LIKE_ESCAPE = "\\".freeze
      LIKE_SPECIAL = /[\\%_]/
      # `mode: :all` ANDs one predicate (and, ranked, one CASE) per word of an
      # untrusted query; past this many distinct words the rest are dropped.
      MAX_TERMS = 32
      VALID_MODES = %i[any all].freeze
      VALID_MATCHES = %i[contains prefix exact].freeze
      # Which match tiers can be told apart under each match mode (best first).
      # Under :exact every hit is exact, so only the column position ranks.
      RANK_TIERS = { contains: %i[exact prefix contains], prefix: %i[exact prefix], exact: %i[exact] }.freeze

      included do
        class_attribute :searchable_fields, instance_accessor: false, default: []
        class_attribute :searchable_mode, instance_accessor: false, default: :any
        class_attribute :searchable_match, instance_accessor: false, default: :contains
        class_attribute :searchable_case_sensitive, instance_accessor: false, default: false
        class_attribute :searchable_ranked, instance_accessor: false, default: false
      end

      class_methods do
        include ConcernsOnRails::Support::ColumnGuard

        def searchable_by(*fields, mode: :any, match: :contains, case_sensitive: false, ranked: false)
          raise ArgumentError, "ConcernsOnRails::Models::Searchable: at least one field is required" if fields.empty?

          ensure_columns!("ConcernsOnRails::Models::Searchable", fields)
          validate_search_options!(mode, match, ranked: ranked)
          searchable_guard_encryptable!(fields)

          self.searchable_fields = fields.map(&:to_sym)
          self.searchable_mode = mode.to_sym
          self.searchable_match = match.to_sym
          self.searchable_case_sensitive = case_sensitive
          self.searchable_ranked = ranked

          # Options are taken POSITIONALLY, not as keywords. Rails 6.0 forwards a
          # scope's arguments through `define_method(name) { |*args| ... }` with no
          # `ruby2_keywords`, so under Ruby 3 a `ranked:` keyword reaches the body as
          # a trailing positional Hash and a kwarg-taking lambda dies with
          # `wrong number of arguments (given 2, expected 1)`. Splatting an options
          # hash back out here behaves identically on 6.0 through 8.1 — and still
          # raises on an unknown key, because `search_relation` names its keywords.
          scope :search, ->(query, opts = {}) { search_relation(query, **opts) }
        end

        # `ranked:` nil defers to the macro's setting; true/false override it.
        def search_relation(query, ranked: nil)
          terms = search_terms(query)
          return all if terms.empty?
          # No text column can hold a NUL, and the driver rejects one in a LIKE literal.
          return none unless terms.all? { |term| Support::ScalarParam.nul_free?(term) }

          relation = terms.reduce(all) { |memo, term| memo.where(search_term_predicate(term)) }
          ranked = searchable_ranked if ranked.nil?
          ranked ? search_apply_rank(relation, terms) : relation
        end

        # The relevance expression `ranked:` orders by — lower is better, 0 is an
        # exact match on the first column. Pluck or select it to show scores:
        #   Article.search(q).pluck(:id, Article.search_rank(q))
        # Under mode: :all it is the sum of the per-term scores.
        def search_rank(query)
          terms = search_terms(query)
          raise ArgumentError, "ConcernsOnRails::Models::Searchable: search_rank needs a non-blank query" if terms.empty?

          search_rank_expression(terms)
        end
      end

      module ClassMethods
        private

        # Surrounding whitespace is stripped in :any mode too — a trailing
        # space from a search box otherwise became part of the LIKE pattern
        # (`search("rails ")` => `LIKE '%rails %'`) and missed "Rails".
        # Interior whitespace is kept: :any matches the query as one phrase.
        # Unicode-aware (String#strip / #split are ASCII-only): a no-break or
        # an IME's ideographic space is whitespace too.
        def search_terms(query)
          text = Support::EdgeSpace.strip(query.to_s)
          return [] if text.empty?

          searchable_mode == :all ? text.split(/[[:space:]]+/).uniq.first(MAX_TERMS) : [text]
        end

        # OR the per-field LIKE predicate for a single term.
        def search_term_predicate(term)
          pattern = search_like_pattern(term)
          predicates = searchable_fields.map do |field|
            arel_table[field].matches(pattern, LIKE_ESCAPE, searchable_case_sensitive)
          end
          predicates.reduce { |memo, predicate| memo.or(predicate) }
        end

        def search_like_pattern(term, match = searchable_match)
          escaped = term.to_s.gsub(LIKE_SPECIAL) { |char| "#{LIKE_ESCAPE}#{char}" }
          case match
          when :prefix then "#{escaped}%"
          when :exact  then escaped
          else "%#{escaped}%"
          end
        end

        # reorder (not order) so relevance leads and whatever ORDER BY the
        # relation already carried breaks ties. A grouped relation is handed
        # back untouched: the rank columns are not in the GROUP BY, so ordering
        # by them is a hard error on Postgres and on MySQL under
        # ONLY_FULL_GROUP_BY — and ranking aggregated rows means nothing anyway.
        # A DISTINCT relation likewise: the rank expression is not in its
        # SELECT list, which Postgres ("for SELECT DISTINCT, ORDER BY
        # expressions must appear in select list") and MySQL 5.7.5+ reject.
        def search_apply_rank(relation, terms)
          return relation if relation.group_values.any? || relation.distinct_value

          relation.reorder(search_rank_expression(terms).asc, *relation.order_values)
        end

        # Sum the per-term scores. Built with an explicit InfixOperation rather
        # than reduce(:+) because Arel::Nodes::Case only gained the Math helpers
        # (and with them `+`) in Rails 6.0.
        def search_rank_expression(terms)
          terms.map { |term| search_term_rank(term) }
               .reduce { |memo, node| Arel::Nodes::InfixOperation.new(:+, memo, node) }
        end

        # CASE WHEN <col1 exact> THEN 0 WHEN <col2 exact> THEN 1 WHEN <col1 prefix>
        # THEN 2 ... ELSE <worst> END — one WHEN per (tier, column), so the
        # score is tier * columns + column position.
        def search_term_rank(term)
          fields = searchable_fields
          tiers = RANK_TIERS.fetch(searchable_match)
          # A NUL matches nothing (search is `none`) and the driver rejects it in a LIKE: the worst rank.
          unless Support::ScalarParam.nul_free?(term)
            worst = tiers.size * fields.size # a CASE, not a bare integer: ORDER BY <n> is a column position
            return Arel::Nodes::Case.new.when(Arel.sql("1 = 0")).then(worst).else(worst)
          end

          node = Arel::Nodes::Case.new
          tiers.each_with_index do |tier, tier_index|
            pattern = search_like_pattern(term, tier)
            fields.each_with_index do |field, field_index|
              matched = arel_table[field].matches(pattern, LIKE_ESCAPE, searchable_case_sensitive)
              node = node.when(matched).then((tier_index * fields.size) + field_index)
            end
          end
          node.else(tiers.size * fields.size)
        end

        # An `encryptable` column holds ciphertext under a random IV, so LIKE
        # against it silently matches nothing. Mirror of Encryptable's
        # macro-time guard, covering the reverse order (searchable_by declared
        # AFTER encryptable). Checked before anything is assigned, so a refused
        # declaration leaves the class as it was.
        def searchable_guard_encryptable!(fields)
          return unless respond_to?(:encryptable_rules)

          overlap = fields.map(&:to_sym) & encryptable_rules.keys
          return if overlap.empty?

          raise ArgumentError,
                "ConcernsOnRails::Models::Searchable: #{overlap.map { |f| ":#{f}" }.join(', ')} declared with both " \
                "Encryptable and Searchable; search would run LIKE against the ciphertext and never match. " \
                "Search a non-encrypted column instead (a blind index gives exact-match lookups: where_<field>)."
        end

        def validate_search_options!(mode, match, ranked: false)
          unless VALID_MODES.include?(mode.to_sym)
            raise ArgumentError, "ConcernsOnRails::Models::Searchable: unknown mode '#{mode}'. Valid modes: #{VALID_MODES.join(', ')}"
          end
          unless VALID_MATCHES.include?(match.to_sym)
            raise ArgumentError, "ConcernsOnRails::Models::Searchable: unknown match '#{match}'. Valid matches: #{VALID_MATCHES.join(', ')}"
          end
          return if [true, false].include?(ranked)

          raise ArgumentError, "ConcernsOnRails::Models::Searchable: ranked: must be true or false (got #{ranked.inspect})"
        end
      end
    end
  end
end
