# Audit 2026-12-02 — v1.37.0 (master 4491d90)

8 reviewer slices (A encryption/audit, B graph/counters, C soft-delete/batch, D state/time, E transforms,
F identity/search, G query controllers, H http). Every finding has a repro in repros/ that fails on master.

| id | sev | where | defect | fix? |
|---|---|---|---|---|
| A-1 | HIGH | auditable.rb:264 | partial `select` without the audit column → saved trail rebuilt from [] (history erased) | yes |
| C-1 | MEDIUM | contextual_destroy.rb:212 | trash purge of an unloaded partial-select relation destroys partial instances (StaleObjectError / counter_cache drift) | yes |
| G-1 | MEDIUM | paginatable.rb:338 | GROUP BY a SELECT alias without HAVING → plain count drops the alias → 500 | yes |
| F-1 | MEDIUM | searchable.rb:123 | interior NUL in query → StatementInvalid 500 | yes |
| B-1 | MEDIUM | duplicable.rb:605 | counter declared on the child's STI subclass not reset on copy → double count | yes |
| D-1 | LOW-MED | expirable.rb:228 | `extend_expiry!(by: negative)` expires the record without expire hooks | yes |
| H-1 | LOW | cacheable.rb:499 | Date last_modified + If-Modified-Since → NoMethodError 500 | yes |
| F-2 | LOW | hashable.rb:73 | `regenerate_<old>!` writes the subclass's re-declared field | yes |
| E-1 | MED? | sanitizable.rb | class `sanitize_all!` skips default-scope-hidden (trashed) rows; doc says "current scope" — maybe by design | no |
| E-2 | LOW | addressable.rb | postal normalized for the OLD country after a country change | no |
| B-2 | LOW | duplicable.rb:605 | parent without inverse has_many keeps the original's counter | no |
