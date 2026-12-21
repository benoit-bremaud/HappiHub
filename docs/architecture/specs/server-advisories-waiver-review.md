# Server advisories and waiver review — fix conception

Status: validated by the owner on 2026-12-21 (D1 = A, D2 = B). Date: 2026-12-21. Work item: issue #411.
This note fixes the server advisories reported by `osv-scanner` and reviews the client waivers,
whose expiry (`ignoreUntil`) of 2026-12-10 has passed, so `just check` and `just gate` are green again.

## Evidence

`osv-scanner scan source --config osv-scanner.toml` on the three lockfiles at `2289c0d` (2026-12-21):
101 findings, all red since the waivers expired. Split by lockfile and waiver status:

| Lockfile | Waived in November (expired) | New since November | Total |
|---|---|---|---|
| server | 5 (the five of #411) | 9 | 14 |
| client | 47 (#413, #414) | 40 | 87 |
| e2e | 0 | 0 | 0 |

Server findings and the version that fixes each (all production paths except where marked dev):

| Package | Installed | Advisories | Fixed in | Path |
|---|---|---|---|---|
| body-parser | 1.20.8 | GHSA-27r3-jxmh-p828 | 1.20.9 | express 4.22.3 (in range) |
| qs | 6.16.0 | GHSA-6pq8-jhm2-2vcw | 6.16.1 | express, body-parser, supertest (in range) |
| joi | 17.13.8 | GHSA-4528-x5fx-h6hg | 17.13.9 | direct (in range) |
| glob | 13.0.6 | GHSA-3g3m-2fjr-6pw4, GHSA-c6wh-w8c3-cv3g, GHSA-qxr8-q827-836c | 14.0.6 | node-pg-migrate 9.0.0 pins `~13`; 9.0.1 pins `~14.0.0` |
| minimatch | 10.2.6 | GHSA-g3hv-75wg-m249, GHSA-c859-jr93-m5j4 | 11.0.8 | glob 14.0.8+ requires `^11.0.8` |
| cross-spawn | 7.0.6 | GHSA-ghv9-86vm-4v8m, GHSA-m6qr-m48x-3xhh, GHSA-w3gc-668g-rf8f | 7.1.1 | dev (jest), Windows only (in range) |
| semver | 6.3.1, 7.6.3 | GHSA-rfgr-cjwv-66j6 | 6.3.2, 7.8.6 | dev (babel, jest) (in range) |
| glob | 7.2.3 | GHSA-c6wh-w8c3-cv3g | 14.0.6 only | dev (jest 29, test-exclude 6) |

The client findings are the react-scripts 5 toolchain (#414: node-forge, websocket-driver, ws, css-what,
cross-spawn, semver, terser, http-proxy-middleware, glob, minimatch; development only, nothing ships in the
bundle) and react-router 6.30.6 (#413: two more runtime advisories, GHSA-7m2v-44vx-v55w and
GHSA-x8j4-g9rr-8j87, fixed in 7 only).

## Design

1. Server: bump `node-pg-migrate` to `^9.0.1` and `joi` to `^17.13.9`, then `npm update` inside the
   declared ranges so the lockfile takes body-parser 1.20.9, qs ≥ 6.16.1, glob 14.0.x ≥ 14.0.8,
   minimatch ≥ 11.0.8, cross-spawn ≥ 7.1.1 and semver 6.3.2 / ≥ 7.8.6. No `overrides`, no major bump of
   a direct dependency, no source change expected; node-pg-migrate is the only migration runner
   (`npm run migrate`; `jobs/migrate.js` passes `useGlob: false`), so the integration suite proves it.
   `npm update` also moves dev-only transitive majors (superagent 9 → 10 under supertest 7.3, @types/node,
   openapi-types, js-yaml 3 → 4, regjsparser); express, pg, connect-pg-simple and express-session are
   unchanged.
2. Server waiver kept: glob 7.2.3 (GHSA-c6wh-w8c3-cv3g), dev only under jest 29; its only fix is glob 14,
   reachable only with a jest major migration. One entry, reason names the path, follow-up #417 (jest 30).
3. Client: one entry per new advisory, same format as today (`client <package> <version>, toolchain,
   #414` or `runtime, #413`); every client entry, old and new, gets the expiry decided in D2, under the `effectiveUntil` key (osv-scanner 2.7.1 deprecates `ignoreUntil`, same semantics).
4. Remove the server part of each reason; drop the joi entry (no client copy) and every entry left with
   no finding (`osv-scanner` reports unused ignores): GHSA-gcqx-w48m-w2h4 (deepmerge, cited in #411) and
   GHSA-86w9-cpqp-85rv (node-forge) are no longer reported.
6. HappiHub's own attest cases move to `scripts/test-attest-local.sh`, so the resynced `test-attest.sh`
   stays byte-identical to `~/.claude/scripts`.
5. Header comment updated: date of this review, counts, the rule that a waiver date is reviewed before
   it expires (HANDOVER next actions carry the date).

## Decision D1 — server fix strategy

| Criterion (weight) | A. bump node-pg-migrate + in-range update | B. `overrides` for glob/minimatch on 9.0.0 | C. re-date the server waivers |
|---|---|---|---|
| Removes the production advisories (40) | 5 — all fixed | 5 — all fixed | 0 — none fixed |
| Risk of breakage (25) | 4 — patch release of the runner, suite covers it | 2 — forces a major glob under a package built for 13 | 5 — nothing changes |
| Simplicity / maintenance (20) | 5 — plain ranges | 2 — overrides to remove later | 4 — one date edit |
| Matches #411 acceptance (15) | 5 | 4 | 0 |
| **Total /500** | **475** | **350** | **205** |

Sensitivity: with risk at 45 and advisories at 20 (others unchanged), A 455, C 305, B 290: A stays first.

## Decision D2 — new expiry of the client waivers

| Criterion (weight) | A. 2027-01-31 | B. 2027-03-31 | C. 2027-06-30 |
|---|---|---|---|
| Pressure to land #413/#414 (35) | 5 — six weeks | 4 — one quarter | 2 — half a year |
| Realistic for the CRA replacement #414 (30) | 2 — a toolchain migration rarely fits six weeks with conception first | 4 — conception + migration + gate | 5 |
| Gate stays green between reviews (20) | 2 — likely red again in February | 4 | 5 |
| Exposure (15) — development-only except 4 react-router advisories | 4 | 3 | 2 |
| **Total /500** | **335** | **385** | **350** |

Sensitivity (recomputed): pressure 50 / realism 25 / green 15 / exposure 10 gives A 370, B 390, C 320; realism 45 / pressure 30 / green 15 / exposure 10 gives A 310, B 390, C 380. B stays first.
New advisories still turn the gate red at any time, since waivers are per advisory.

## Acceptance criteria

- AC411-1: `osv-scanner` on the server lockfile reports only GHSA-c6wh-w8c3-cv3g on glob 7.2.3 (waived).
- AC411-2: `osv-scanner` on all three lockfiles is green with `osv-scanner.toml`; the output lists no unused ignore
  (checked by reading it: osv-scanner exits 0 on unused ignores).
- AC411-3: every entry names its issue and expires on the D2 date; the joi entry is gone.
- AC411-4: server unit and PostgreSQL integration suites, `npm run migrate` on an empty database and the
  E2E suite pass; `just gate` passes without waiver.
- AC411-5: HANDOVER next actions carry the new expiry date; a new issue tracks the jest 30 migration.

Known limit: waivers are per advisory across lockfiles, so a client waiver also hides the same advisory
on the server; locking the server fixes in needs a server-only config (follow-up issue).
