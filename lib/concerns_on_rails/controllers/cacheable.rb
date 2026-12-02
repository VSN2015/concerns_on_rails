require "active_support/concern"
require "concerns_on_rails/support/vary_header"
require "digest/md5"
require "time"

module ConcernsOnRails
  module Controllers
    # HTTP conditional GET + declarative Cache-Control ("fresh_when/stale?-lite"
    # for JSON APIs). Two layers:
    #
    #   1. A declarative `Cache-Control`/`Vary` POLICY per action (the macro).
    #   2. Per-action validators (ETag / Last-Modified) with an automatic
    #      `304 Not Modified` short-circuit (the `stale_resource?` helper).
    #
    #   class Api::ArticlesController < ApplicationController
    #     include ConcernsOnRails::Controllers::Cacheable
    #
    #     http_cache_actions :index, :show, max_age: 5.minutes,
    #                        visibility: :public, vary: "Accept"
    #     etag_with :locale                       # representation depends on I18n.locale
    #
    #     def show
    #       @article = Article.find(params[:id])
    #       return unless stale_resource?(@article)   # 304 + halt when client copy is fresh
    #       render json: @article
    #     end
    #   end
    #
    # The method names are deliberately distinct from Rails'
    # `ActionController::ConditionalGet` (`fresh_when` / `stale?` / `expires_in`)
    # so including this concern in a real controller never shadows them.
    #
    # A user-scoped ETag source is deliberately NOT paired with `visibility:
    # :public` above: no request header expresses "who is asking", so a
    # controller declaring one is forced to `private` whatever the rule says.
    #
    #   class Api::ProfilesController < ApplicationController
    #     include ConcernsOnRails::Controllers::Cacheable
    #
    #     http_cache_actions :show, max_age: 30
    #     etag_with { current_user&.role }   # => Cache-Control: private, max-age=30
    #   end
    #
    # Conditional-GET correctness (the value over a hand-rolled version):
    #   * ETag is a WEAK validator `W/"<md5>"` derived from the resource's cache
    #     key — appropriate for serialized representations (semantic, not
    #     byte-for-byte, equivalence). `If-None-Match` is matched with weak
    #     comparison, honours `*`, and accepts a comma-separated list.
    #   * `Last-Modified` is an IMF-fixdate via `Time#httpdate` (NOT ISO 8601 —
    #     the classic bug). `If-Modified-Since` is compared at whole-second
    #     granularity (HTTP dates carry no sub-second part).
    #   * When BOTH `If-None-Match` and `If-Modified-Since` are sent, the ETag
    #     wins and the date is ignored (RFC 7232 §3.3).
    #   * The 304 is only sent for safe requests (GET/HEAD) and still carries the
    #     validators AND the policy headers (Cache-Control rides the 304, like
    #     Deprecatable's headers ride the 410).
    #   * `etag_with` (the analogue of Rails' class-level `etag { }`) folds
    #     request context into the ETag — locale, requested fields, the current
    #     user's role — so two representations of one resource never share a
    #     validator, and each source adds its `Vary` header (`:locale` →
    #     Accept-Language, `:format` → Accept). Per call: `stale_resource?(r,
    #     extras: [...])`.
    #   * An `etag_with` source with NO `Vary` to advertise — a controller
    #     method, a block, or a preset with `vary: false` — makes the response
    #     unshareable, so `Cache-Control` is emitted as `private` however the
    #     rule declared its `visibility:`. `:query` is exempt: the URL already
    #     carries it. Per-call `extras:` are such a source too (they carry no
    #     Vary), so a request that passes any is `private` as well.
    #
    # Notes:
    #   * `no_store: true` overrides everything (emits the lone `no-store`),
    #     and is emitted for every method and status.
    #   * Every OTHER policy — `public`/`private`, `max-age`,
    #     `stale-while-revalidate`, `must-revalidate` — is only emitted on a
    #     GET/HEAD whose status is one of FRESHNESS_STATUSES. A catch-all rule
    #     must not tell a shared cache to store a POST's 201, or the 404 / 500 /
    #     redirect an action rendered itself; those keep Rails' default.
    #   * `Vary` is appended to any existing `Vary` header via
    #     Support::VaryHeader: de-duplicated case-insensitively, `Vary: *` left
    #     alone, and Rails' own `Vary: Accept` preserved even though validators
    #     are written before render.
    #   * No positional actions = catch-all; the LAST matching rule wins (the
    #     Deprecatable convention — caching policy is an override).
    #   * Works on bare objects (every `request`/`response` touch is guarded), so
    #     it is testable without the full Rails stack.
    #   * For write-side preconditions (`If-Match` / `If-Unmodified-Since` → 412)
    #     reach for Rails' own conditional-GET helpers; this concern covers the
    #     read path.
    module Cacheable
      extend ActiveSupport::Concern

      LABEL = "ConcernsOnRails::Controllers::Cacheable".freeze
      VALID_VISIBILITY = %i[public private].freeze
      SAFE_METHODS = %w[GET HEAD].freeze
      # Statuses that may carry the rule's positive freshness policy. RFC 9111
      # lets caches store more (301, 404, 410, … are heuristically cacheable),
      # but an EXPLICIT max-age on an error or a redirect is almost never what
      # a catch-all rule meant, so this is the conservative success set plus
      # the 304 that stale_resource? sends (the policy rides it on purpose).
      FRESHNESS_STATUSES = [200, 203, 204, 206, 304].freeze

      # `etag_with` presets: the value folded into the ETag and the Vary header
      # it implies. Any other Symbol names a controller method.
      ETAG_PRESETS = {
        locale: { value: -> { I18n.locale if defined?(I18n) }, vary: ["Accept-Language"] },
        format: { value: -> { request.format.to_s if respond_to?(:request) && request.respond_to?(:format) }, vary: ["Accept"] },
        query: { value: -> { request.query_string if respond_to?(:request) && request.respond_to?(:query_string) }, vary: [] }
      }.freeze

      included do
        class_attribute :cacheable_rules, instance_accessor: false, default: []
        # [{ source: Symbol | Proc, vary: [header, ...] }] — see etag_with.
        class_attribute :cacheable_etag_extras, instance_accessor: false, default: []
        # no_store is applied EARLY as well: rescue_from-rendered errors skip
        # after_action entirely, and for a no_store endpoint (tokens, PII) even
        # the error response must not be stored. Positive freshness policies
        # deliberately do NOT move early — rescued errors already get Rails'
        # safe `max-age=0, private` default, and emitting `public, max-age` on
        # a rescued 500 would let shared caches serve the error.
        # The before callback keeps its 1.36.2 name so a host's
        # `skip_before_action :apply_http_no_store` (the opt-out) still works.
        # The around's ensure re-applies no_store when the action raised, BEFORE
        # rescue_from renders (the action may have filled Rails' cache_control
        # hash via expires_in, and the rescued error would go out cacheable) —
        # but only when the before callback ran for this request, so skipping it
        # opts out of both.
        prepend_before_action :apply_http_no_store if respond_to?(:prepend_before_action)
        prepend_around_action :apply_http_no_store_around if respond_to?(:prepend_around_action)
        after_action :apply_http_cache_headers
      end

      module ClassMethods
        # Declare a Cache-Control/Vary policy for the given actions (none =
        # catch-all). Repeatable; rules accumulate (reassigned, never mutated, so
        # subclasses inherit) and the LAST one matching the action wins.
        def http_cache_actions(*actions, visibility: :private, max_age: nil, must_revalidate: false,
                               no_store: false, stale_while_revalidate: nil, vary: nil)
          actions = actions.flatten.map(&:to_s)
          visibility = visibility.to_sym
          validate_http_cache!(visibility: visibility, max_age: max_age, no_store: no_store,
                               must_revalidate: must_revalidate, stale_while_revalidate: stale_while_revalidate)

          rule = {
            actions: actions, visibility: visibility,
            max_age: http_cache_seconds(max_age),
            must_revalidate: must_revalidate ? true : false,
            no_store: no_store ? true : false,
            stale_while_revalidate: http_cache_seconds(stale_while_revalidate),
            vary: http_cache_vary(vary)
          }
          self.cacheable_rules = cacheable_rules + [rule]
        end

        # Declare request context that shapes the representation and therefore
        # belongs in the ETag: presets (:locale, :format, :query), Symbols naming
        # controller methods, or a block (instance_exec'd). Repeatable; entries
        # accumulate and nil values are ignored. `vary:` names the request
        # headers the context depends on (default: the preset's — Accept-Language
        # for :locale, Accept for :format; none for methods/blocks); `vary: false`
        # suppresses it. Emitted whenever validators are written. An entry left
        # with no Vary at all (a method, a block, `vary: false`) downgrades the
        # whole controller's Cache-Control to `private` — see
        # http_cache_visibility_for.
        #
        #   etag_with :locale, :format
        #   etag_with :requested_fields, vary: "X-Fields"
        #   etag_with { current_user&.role }
        def etag_with(*sources, vary: nil, &block)
          validate_etag_with!(sources, block)

          vary_list = http_cache_etag_vary_list(vary)
          entries = sources.map { |source| { source: source, vary: vary_list || ETAG_PRESETS.dig(source, :vary) || [] } }
          entries << { source: block, vary: vary_list || [] } if block
          self.cacheable_etag_extras = cacheable_etag_extras + entries
        end

        private

        def validate_etag_with!(sources, block)
          raise ArgumentError, "#{LABEL}: etag_with needs at least one source or a block" if sources.empty? && block.nil?
          return if sources.all?(Symbol)

          raise ArgumentError, "#{LABEL}: etag_with sources must be Symbols (a preset or a controller method)"
        end

        # nil → use the preset default (nil here); false → none ([]); else a validated list.
        def http_cache_etag_vary_list(vary)
          return nil if vary.nil?
          return [] if vary == false

          http_cache_vary(vary)
        end

        def validate_http_cache!(visibility:, max_age:, no_store:, must_revalidate:, stale_while_revalidate:)
          unless VALID_VISIBILITY.include?(visibility)
            raise ArgumentError, "#{LABEL}: :visibility must be one of #{VALID_VISIBILITY.join(', ')}"
          end
          raise ArgumentError, "#{LABEL}: :max_age must be a positive Integer/Duration or nil" unless http_cache_duration_ok?(max_age)
          unless http_cache_duration_ok?(stale_while_revalidate)
            raise ArgumentError, "#{LABEL}: :stale_while_revalidate must be a positive Integer/Duration or nil"
          end
          raise ArgumentError, "#{LABEL}: :no_store must be true or false" unless [true, false].include?(no_store)
          return if [true, false].include?(must_revalidate)

          raise ArgumentError, "#{LABEL}: :must_revalidate must be true or false"
        end

        def http_cache_duration_ok?(value)
          value.nil? || ((value.is_a?(Integer) || value.is_a?(ActiveSupport::Duration)) && value.to_i.positive?)
        end

        def http_cache_seconds(value)
          value&.to_i
        end

        # Normalize + validate :vary into an Array of header names (or nil).
        def http_cache_vary(value)
          case value
          when nil then nil
          when String then http_cache_vary_list([value])
          when Array then http_cache_vary_list(value)
          else raise ArgumentError, "#{LABEL}: :vary must be a String or Array of Strings"
          end
        end

        def http_cache_vary_list(values)
          list = values.map { |v| v.to_s.strip }
          if list.empty? || list.any?(&:empty?)
            raise ArgumentError, "#{LABEL}: :vary must be a non-blank String or Array of non-blank Strings"
          end

          list
        end
      end

      # after_action entry point. Public so host apps can `skip_after_action` it
      # or override it. Emits the matching action's Cache-Control + Vary.
      def apply_http_cache_headers
        rule = http_cache_rule_for_action
        return unless rule
        return unless respond_to?(:response) && response

        value = http_cache_control_for_response(rule)
        http_cache_clear_rails_directives if rule[:no_store]
        response.set_header("Cache-Control", value) if value
        http_cache_merge_vary(rule[:vary]) if rule[:vary]
        # Here too, not only from set_cache_validators: an action that renders
        # without calling stale_resource? still owes the etag_with sources their
        # Vary (idempotent — merge_vary appends and uniqs).
        http_cache_write_etag_vary
        nil
      end

      # Early half of the policy (see the included block): only no_store, and
      # idempotent with apply_http_cache_headers re-applying it after render.
      def apply_http_no_store_around
        yield
      ensure
        apply_http_no_store if @http_no_store_ran
      end

      def apply_http_no_store
        @http_no_store_ran = true
        rule = http_cache_rule_for_action
        return unless rule && rule[:no_store]
        return unless respond_to?(:response) && response

        http_cache_clear_rails_directives
        response.set_header("Cache-Control", "no-store")
      end

      # Rails folds response.cache_control (the hash expires_in / fresh_when /
      # http_cache_forever fill) over the raw header at commit and drops its
      # no-store; no_store must win, so empty the hash.
      def http_cache_clear_rails_directives
        response.cache_control.clear if response.respond_to?(:cache_control) && response.cache_control.respond_to?(:clear)
      end

      # Set ETag/Last-Modified validators for the resource, then — for a safe
      # request whose precondition matches — send 304 and return false. Returns
      # true when the client must be sent a fresh body. Mirrors Rails `stale?`.
      def stale_resource?(resource = nil, etag: nil, last_modified: nil, extras: nil)
        # Unsafe methods get neither a 304 nor validators: a POST response must
        # not advertise an ETag a client could replay against GET (pre-1.22 the
        # validators were written before the safe-method check).
        return true unless http_cache_safe_request?

        # `extras:` is forwarded only when given: set_cache_validators is a
        # documented override point, and an app that wrapped its previous
        # three-keyword signature must not start raising ArgumentError.
        validators =
          if extras.nil?
            set_cache_validators(resource, etag: etag, last_modified: last_modified)
          else
            set_cache_validators(resource, etag: etag, last_modified: last_modified, extras: extras)
          end
        return true unless request_matches_cache?(etag: validators[:etag], last_modified: validators[:last_modified])

        http_cache_send_not_modified
        false
      end

      # Set the ETag/Last-Modified response headers (no short-circuit). Returns
      # the computed { etag:, last_modified: } pair. Class-level `etag_with`
      # values and per-call `extras:` are folded into the ETag (an explicit
      # `etag:` stays verbatim only when there are none), and the sources' Vary
      # headers are merged into the response. Per-call extras advertise no Vary,
      # so — exactly like a Vary-less etag_with source — they make this
      # response `private` (see http_cache_visibility_for).
      def set_cache_validators(resource = nil, etag: nil, last_modified: nil, extras: nil)
        etag ||= cache_etag_for(resource) unless resource.nil?
        last_modified ||= cache_last_modified_for(resource) unless resource.nil?
        http_cache_note_request_extras(extras)
        context = cache_etag_extras(extras)
        etag = http_cache_combine_etag(etag, context) if etag && context.any?
        http_cache_write_validators(etag, last_modified)
        http_cache_write_etag_vary
        { etag: etag, last_modified: last_modified }
      end

      # The resolved `etag_with` values for this request plus `extra`, nils
      # dropped. Public so an override of cache_etag_for can reuse it.
      def cache_etag_extras(extra = nil)
        values = self.class.cacheable_etag_extras.map { |entry| http_cache_resolve_extra(entry[:source]) }
        values.concat(Array(extra)) unless extra.nil?
        values.compact
      end

      # Side-effect-free: does the request's precondition match these validators?
      def request_matches_cache?(etag: nil, last_modified: nil)
        if_none_match = http_cache_request_header("If-None-Match")
        if_modified_since = http_cache_request_header("If-Modified-Since")

        # If-None-Match takes precedence when present (RFC 7232 §3.3).
        if if_none_match
          etag && http_cache_etag_matches?(if_none_match, etag)
        elsif if_modified_since
          last_modified ? http_cache_not_modified_since?(if_modified_since, last_modified) : false
        else
          false
        end
      end

      # Override points for deriving validators from a resource.
      def cache_etag_for(resource)
        http_cache_weak_etag(http_cache_key_for(resource))
      end

      def cache_last_modified_for(resource)
        http_cache_timestamp_for(resource)
      end

      private

      def http_cache_resolve_extra(source)
        return instance_exec(&source) if source.is_a?(Proc)
        return instance_exec(&ETAG_PRESETS[source][:value]) if ETAG_PRESETS.key?(source)
        return send(source) if respond_to?(source, true)

        raise ArgumentError,
              "#{LABEL}: etag_with #{source.inspect} is neither a preset (#{ETAG_PRESETS.keys.map(&:inspect).join(', ')}) " \
              "nor a controller method"
      end

      # Re-hash the base validator with the context so distinct representations
      # of one resource get distinct (still weak) ETags.
      def http_cache_combine_etag(etag, context)
        http_cache_weak_etag(([etag] + context).join("|"))
      end

      def http_cache_write_etag_vary
        return unless respond_to?(:response) && response

        headers = self.class.cacheable_etag_extras.flat_map { |entry| entry[:vary] }.uniq
        http_cache_merge_vary(headers) if headers.any?
      end

      def http_cache_write_validators(etag, last_modified)
        return unless respond_to?(:response) && response

        response.set_header("ETag", etag) if etag
        response.set_header("Last-Modified", last_modified.httpdate) if last_modified
      end

      def http_cache_rule_for_action
        action = http_cache_action_name
        return nil unless action

        self.class.cacheable_rules.reverse_each.find do |rule|
          rule[:actions].empty? || rule[:actions].include?(action)
        end
      end

      def http_cache_control_value(rule)
        return "no-store" if rule[:no_store]

        parts = [http_cache_visibility_for(rule)]
        parts << "max-age=#{rule[:max_age]}" if rule[:max_age]
        parts << "must-revalidate" if rule[:must_revalidate]
        parts << "stale-while-revalidate=#{rule[:stale_while_revalidate]}" if rule[:stale_while_revalidate]
        parts.join(", ")
      end

      # A shared cache keys on the URL plus `Vary`. An etag_with source with no
      # Vary to advertise — a controller method, a block, or a preset with
      # `vary: false` — is a dimension no cache can key on (`Vary` has no way to
      # say "who is asking"), so the representation is simply not shareable and
      # the declared `visibility:` is downgraded rather than trusted. `:query`
      # is exempt: the query string is already part of the cache key. Per-call
      # `extras:` (`stale_resource?(r, extras: [current_user.role])`) are the
      # same kind of dimension and used to keep `public`, so a CDN keyed on the
      # URL handed one caller's representation to the next.
      def http_cache_visibility_for(rule)
        return "private" if http_cache_unshareable_etag?

        rule[:visibility].to_s
      end

      def http_cache_unshareable_etag?
        return true if @http_cache_request_extras

        self.class.cacheable_etag_extras.any? { |entry| entry[:vary].empty? && entry[:source] != :query }
      end

      # Any per-call extra counts, a nil one included — just as a block source
      # downgrades whatever it returns: the dimension exists either way.
      def http_cache_note_request_extras(extras)
        @http_cache_request_extras = true unless Array(extras).empty?
      end

      # Previously a hand-rolled, case-SENSITIVE merge that also appended to
      # `Vary: *` — and, run from set_cache_validators before render, it left
      # the header non-blank so Rails skipped its own `Vary: Accept`.
      def http_cache_merge_vary(vary_list)
        ConcernsOnRails::Support::VaryHeader.append(self, *vary_list)
      end

      # no-store always; any other policy only when http_cache_fresh_response?.
      def http_cache_control_for_response(rule)
        return http_cache_control_value(rule) if rule[:no_store] || http_cache_fresh_response?

        nil
      end

      # May this response carry the rule's positive freshness policy? Only a
      # safe request with one of FRESHNESS_STATUSES (see its comment).
      def http_cache_fresh_response?
        http_cache_safe_request? && FRESHNESS_STATUSES.include?(http_cache_response_status)
      end

      def http_cache_response_status
        return 200 unless response.respond_to?(:status) && response.status

        response.status.to_i
      end

      def http_cache_send_not_modified
        return head(:not_modified) if respond_to?(:head)

        response.status = 304 if respond_to?(:response) && response
        render(status: :not_modified)
      end

      def http_cache_safe_request?
        return true unless respond_to?(:request) && request

        if request.respond_to?(:get?) && request.respond_to?(:head?)
          request.get? || request.head?
        elsif request.respond_to?(:request_method)
          SAFE_METHODS.include?(request.request_method.to_s.upcase)
        else
          true
        end
      end

      def http_cache_request_header(name)
        return nil unless respond_to?(:request) && request.respond_to?(:headers) && request.headers

        request.headers[name]
      end

      def http_cache_etag_matches?(header, etag)
        candidates = header.to_s.split(",").map(&:strip)
        return true if candidates.include?("*")

        target = http_cache_normalize_etag(etag)
        candidates.any? { |candidate| http_cache_normalize_etag(candidate) == target }
      end

      # Weak comparison: ignore the "W/" prefix (RFC 7232 §2.3.2).
      def http_cache_normalize_etag(value)
        value.to_s.strip.sub(%r{\AW/}, "")
      end

      def http_cache_not_modified_since?(header, last_modified)
        since = http_cache_parse_http_date(header)
        return false unless since

        # Compare the instant the Last-Modified header carries: a Date has no to_i (its httpdate is UTC midnight).
        Time.httpdate(last_modified.httpdate).to_i <= since.to_i
      end

      def http_cache_parse_http_date(value)
        Time.httpdate(value.to_s)
      rescue ArgumentError
        nil
      end

      def http_cache_weak_etag(key)
        %(W/"#{Digest::MD5.hexdigest(key.to_s)}")
      end

      # cache_key_with_version (Rails 5.2+) → cache_key → a manual key; a
      # relation/array folds its members' keys (+ size) so a changed collection
      # changes the ETag.
      def http_cache_key_for(resource)
        if resource.respond_to?(:cache_key_with_version)
          resource.cache_key_with_version
        elsif resource.respond_to?(:cache_key)
          resource.cache_key
        elsif resource.is_a?(String)
          resource
        elsif resource.respond_to?(:to_a)
          members = resource.to_a
          "#{members.size}-#{members.map { |member| http_cache_key_for(member) }.join('/')}"
        else
          resource.to_s
        end
      end

      # The SQL aggregate is for a real relation only: ActiveSupport 7.0+ gives
      # every Enumerable a #maximum(key) (map(&key).max), which raises on a member
      # without #updated_at or a nil timestamp -- an Array or Hash folds its
      # members here instead, skipping the ones that carry no timestamp.
      def http_cache_timestamp_for(resource)
        if resource.respond_to?(:updated_at)
          resource.updated_at
        elsif http_cache_relation?(resource)
          resource.maximum(:updated_at)
        elsif !resource.is_a?(String) && resource.respond_to?(:map)
          resource.map { |member| member.respond_to?(:updated_at) ? member.updated_at : nil }.compact.max
        end
      end

      def http_cache_relation?(resource)
        defined?(::ActiveRecord::Relation) ? resource.is_a?(::ActiveRecord::Relation) : false
      end

      def http_cache_action_name
        respond_to?(:action_name) ? action_name.to_s : nil
      end
    end
  end
end
