# Public CI

The public workflow runs the Windows/Linux offline matrix and PostgreSQL
independently, followed by **Require complete public proof**. This exact check
name is stable. Every pull request and main push follows the full path; there
is no documentation-only routing.

Offline and aggregate jobs check out full Git history to verify exact ancestry;
PostgreSQL retains depth 1. No job persists credentials. Actions are pinned by
SHA and permissions remain `contents: read`.
A full checkout avoids maintaining sparse include/exclude lists. It is not the
build directory: the harness validates the closed 23-project inventory before
copying the allowed inputs, verifies the copied bytes and rejects redirections.
The checked-in solution is validated and preserved, not regenerated.

The owned scratch and its NuGet cache are fresh for every job. Composition,
evaluated resources, dependencies/cycles, packages, binaries, SourceLink and
per-document PDB checksums remain validated. The compiled guard performs the
original-root symbol/binary validation and its real-PDB counter-proofs; its
bounded result replaces two identical scans in the caller. A symbol validator
may reuse a repository file's SHA-256 only within that invocation against the
immutable scratch. Every PDB document is still compared separately. No cache
survives the call or is shared between jobs.

The aggregate requires the three exact public reports, GitHub success, PASSED,
SourceLink VERIFIED, matching executed SHA/run, positive attempts no later than
the current attempt, exact offline/shard inventories, checksums and all 27 TRX.
PostgreSQL still requires 23 Facts, five sequential shards, P03 768/768 HTTP 200
and complete cleanup. Partial/red reports are diagnostic evidence, never success.

`report.json` adds monotonic `timings` records with a closed phase name and
`durationMs`. Repeated phase occurrences can be summed. A failed phase's timing
does not change its failure status. Suite `start`/`finish` retain actual process
windows. `symbolValidationMs` and `binaryValidationMs` measure the original-root
validators, while the SYMBOLS phase also includes their adversarial guard.
PostgreSQL's manifest adds `preparationMs` once initial discovery/provenance,
image/TLS/container readiness and credentials are ready, before the five shards.
An absent measurement is UNKNOWN, never zero. Phase timings include orchestration
overhead; they are measurements, not correctness criteria or benchmarks.

Only controlled evidence is uploaded. No raw output, exception, argument,
attachment, credential or personal path is added to timing records. Diagnostics
are saved before cleanup, and a reporting failure cannot skip owned cleanup.
P03-F1 remains OPEN/UNKNOWN with its separate 2026-11-16 review deadline.

## Offline inventory

The eleven test projects remain an architectural allowlist. Business test counts
are derived, never configured. On each OS, VSTest discovers the exact base and
candidate builds; only the candidate tests are executed. Candidate TRX results
must match discovery with multiplicity, all Passed. Skipped, explicit-but-not-run,
failed, missing, duplicate execution and partial TRX remain failures. PostgreSQL's
23 identities and five shards are unchanged; unknown PostgreSQL exclusions fail.
Application.Tests retains its explicit csproj compilation list: a new source file
must be declared there, with no additional numeric CI counter. Adding test methods
to an existing compiled file needs no such declaration. Other compilation/resource
boundaries remain unchanged; discovery cannot certify an uncompiled source file.

Reference selection is explicit and fail-closed:

- `pull_request`: event base SHA must be the test merge's first parent; its second
  parent must equal the event head SHA. The base repository and target main are checked.
- Main `push`: `before` is the reference, including multi-commit pushes; `after`
  must equal the executed SHA. Creation, deletion, forced push and absent history fail.
- `workflow_dispatch`: required `base_sha` is a full ancestor SHA, distinct from
  the executed commit; the event branch/tag must match `GITHUB_REF`. There is no
  moving-main or last-green fallback.
- Local use: supply `-BaseCommit` explicitly with the public repository identity.
  Git objects must already be present. The harness never fetches a replacement.

The base is exported from verified Git objects, without checkout credentials,
index or hooks, into the job's owned scratch. Every archive byte is checked
against its tree blob; only the existing allowed source scope is copied into
the reference build directory, with copied-byte checks. It gets a fresh NuGet cache,
locked restore, Release build and discovery. Its SDK policy must be satisfiable;
no SDK/configuration is silently substituted. Both trees and caches are cleaned
on success or failure. No shared cache, service or Workbench component is needed.

`inventory.json` records base/candidate SHAs, the identity schema and both
inventories. Its digest is bound to `report.json`; aggregation compares candidate
identities to the sanitized TRX, rechecks the base binding and applies the same
declaration rules. Windows and Linux must agree on both inventories, including
multiplicities. Discovery precedes execution and is not inferred from results.
The `REFERENCE*` phase timings measure the extra procedure separately.

Persistent identity is assembly + qualified method + SHA-256 of the existing
canonical display name, with multiplicity. Per-run TRX GUIDs are transport-only.
Internal xUnit IDs were rejected after a targeted proof showed relocation changes
them. Identical/truncated parameter displays can share an identity: this detects
changes in observable identities/multiplicities, not a rewritten assertion or a
parameter replacement that retains the same display. Those require code review.
No arguments, raw discovery or runner output enter published inventories.

### Exceptional removals and renames

Adding successful offline tests needs no CI/configuration/documentation change.
For a legitimate disappearance, introduce or change
`tests/PublicCi/offline-inventory-changes.json` in that PR:

```json
{
  "schemaVersion": 1,
  "baseCommit": "<EXACT_40_CHARACTER_BASE_SHA>",
  "changes": [
    {
      "kind": "rename",
      "from": "<EXACT_OLD_IDENTITY_FROM_INVENTORY>",
      "to": "<EXACT_NEW_IDENTITY_FROM_INVENTORY>",
      "count": 1,
      "reason": "Describe the precise reason for this rename for human review."
    }
  ]
}
```

For `remove`, `to` must be null. Counts must exactly consume real removals;
renames must also consume real additions. Unknown fields, duplicate keys, stale
active base, empty/unused declarations and incoherent mappings fail. Justification
is 20–512 non-control characters; only its digest enters published evidence.
Do not put arguments, paths or sensitive data in a declaration. An identical file
already in the base is historical and inactive; later additions need not delete
or update it. An active declaration is not an independent maintainer approval:
it must be reviewed through the normal PR process. No GitHub protection changes.

### External validation kits

External consumers must treat `Offline` as project classification, not a test
count. A kit upgrading its immutable snapshot must update its source/file digests
and consume dynamic inventories. The same base comparison requires verified base
Git objects, both locked package sets and inventory evidence validation. The
public CI has no dependency on an external kit or workbench installation.
Inventory callers explicitly import `OfflineInventoryProof.ps1` after
`PublicCiProof.ps1`; existing symbol/composition consumers do not acquire another
transitive executable helper. Updated kits must include and verify the new helper
and file inventory in their immutable snapshot.
