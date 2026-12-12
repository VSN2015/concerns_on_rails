# Audit 2026-12-12 — v1.37.0 + PR #218 (fix/audit-2026-12-02 e008137)

7 reviewer slices (A encryption/json, B soft-delete/batch, C graph/identity, D state/time,
E transforms/tokens, F query controllers, G http controllers). Every fixed finding has a repro in
repros/ that fails before the fix. F and G found no proven bug.

| id | sev | where | defect | fix? |
|---|---|---|---|---|
| B-1 | MEDIUM | hooked_write.rb restore_identity! | a purge rolled back by its destroy_all batch keeps AR's destroy trigger → the restored record's next update! runs after_destroy_commit | yes |
| E-1 | MEDIUM | addressable.rb stamp_address_fingerprint | `fingerprint:` + partial select → MissingAttributeError on save | yes |
| E-2 | LOW-MED | taggable.rb all_tags | ignores the relation's ORDER + LIMIT/OFFSET window (tag_counts honours it) | yes |
| D-1 | LOW-MED | time_value.rb readable_parts? | impossible date ("2026-02-30") rolled over to another day on a datetime column; a date column refuses it | yes |
| A-1 | LOW | auditable.rb audit_trail | memo keyed by the column String object → stale trail after an in-place edit | yes |
| C-1 | LOW | sortable.rb sortable_reposition_order | reposition! over a has_many join numbers repeated ids (gaps, wrong missing count) | yes |
| C-2 | LOW | duplicable.rb duplicable_merge_loaded | has_many child trashed only in memory dropped from the copy (has_one copies the stored row) | yes |

Not fixed / follow-ups:
- G: ~150 public gem controller methods (callbacks, handlers, class_attribute writers) are `action_methods`; reachable only through a wildcard `:action` route. Making them private is an API change.
- F: controller `sortable_by` re-declared in a subclass resets omitted `direction:` (no inheritance contract defined).
- C-2 remainder: a has_many child restored only in memory is still excluded (has_one copies it).

Round 2 (review of the fixes): security review caught E-1 failing OPEN (a partial-select save changing
an address kept a stale fingerprint) → now fails closed; reviewer caught Taggable's window raising on a
grouped/aggregate-ordered relation (now via BatchOps.limited_keys, fixes tag_counts too), Auditable's
shallow dup on a native JSON column, and real_date? using the Julian switch. Re-review: APPROVE.
Verified: full suite 4035/0; changed specs green on Rails 6.0, 6.1, 7.0, 7.1, 7.2, 8.1 (8.0 gemfile
doesn't boot locally — known uri lockfile conflict).
