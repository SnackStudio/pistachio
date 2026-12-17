# Digital presence record

Pistachio's records under the Digital Presence Protocol (DPP 0.3.0, a proposed specification): what Pistachio is,
what its public surfaces say and on what evidence, where each surface lives, what has been checked, and what is
measured. It's the source for the site's claims; `docs/site.md` has the page rules that apply them.

## Conformance declaration

| Field | Value |
|---|---|
| Protocol | DPP 0.3.0 (CORE, PRP, DAP, DIS, AEP, OIP, OEP, MPF) |
| Entity scope | Pistachio and its planned editions; the Developer Credential Migration service; Snack Studio as publisher |
| Surface scope | The surfaces listed below |
| Observation window | Availability observed on 2026-11-18 and 2026-11-30 (see Observation) |
| Level | **Documented** for every module. The DAP checks below are **Tested** on a local preview only |
| Exclusions | Measurement (OIP, MPF) covers availability only; experiments (OEP) have no data. Every unobserved state is `GRAY` |
| Evaluator, evidence | The owner; this file and the receipts it names |

Nothing here claims indexing, citation, reach or any effect of a change. A check that passes locally says nothing
about how a search engine or AI system treats the site.

## Entities (PRP)

| ID | Entity | Type | Controller | Canonical source | Identifiers |
|---|---|---|---|---|---|
| `lk:latchkey` | Pistachio | Mac app and command-line tool | Snack Studio | https://secretsinashell.com/ | Bundle `io.snackstud.latchkey`; Safari extension `io.snackstud.latchkey.safari`; tools `latchkey` and `lk`; repository github.com/SnackStudio/pistachio; Homebrew cask `latchkey` in the `zachshallbetter/latchkey` tap |
| `lk:pro` | Pistachio Pro | Planned one-time in-app purchase | Snack Studio | https://secretsinashell.com/pricing.html#pro | Product `io.snackstud.latchkey.pro` |
| `lk:teams` | Pistachio Teams | Proposed product, in design | Snack Studio | https://secretsinashell.com/teams.html#teams | None yet |
| `lk:migration` | Developer Credential Migration | Fixed-scope service | Snack Studio | https://secretsinashell.com/teams.html | None |
| `lk:snack-studio` | Snack Studio | Organization, publisher | Snack Studio | https://www.snackstud.io | JSON-LD `https://www.snackstud.io/#organization` (shared with Snack Studio's other sites); info@snackstud.io |
| `lk:maker` | Zach Shallbetter | Person, designer and builder of Pistachio; founder of Snack Studio | Himself | https://zachshallbetter.com/ | JSON-LD `https://zachshallbetter.com/#person` (shared with his other sites); github.com/zachshallbetter |

The GitHub repository's description matches the site and links to it (owner updated it on 2026-11-13; it had read
"Secrets manager for one person and their agents (working name)").

## Claims (PRP, AEP)

Every claim below is published by Snack Studio itself. None has an independent reference yet, so none may be
presented as independently verified. Repeating a claim on another surface doesn't change that.

| ID | Claim | Where | Evidence | State |
|---|---|---|---|---|
| `c-free` | Pistachio is free to download and use, and the core is meant to stay free | Home, Pricing, Features, llms.txt | Owner decision (softened from a promise on 2026-11-14); Terms keep that storing, reading and exporting never depend on Pro | Stated intent |
| `c-notarized` | The download is notarized by Apple | Home, Pricing, Roadmap | `scripts/release.sh`; anyone can check a copy with `spctl -a -vv` | Verifiable |
| `c-storage` | Values are kept in iCloud Keychain, in Pistachio's own access group | Home, Security, API | `docs/security.md`, `Sources/PistachioCore` | Verifiable in source |
| `c-no-server` | No Pistachio server or account | Home, Privacy | Source; Privacy | Verifiable in source |
| `c-macos` | The app needs macOS 15 or later | Home, Teams, llms.txt, README | `App/project.yml` deployment target | Verifiable |
| `c-intel` | Intel Macs are supported | Home, Features | Built universal; not tried on an Intel Mac | `GRAY`, labelled Pending |
| `c-second-mac` | An environment restores on a second Mac | Home, Features, Security, Roadmap | Design; not tried end to end | `GRAY`, labelled pending |
| `c-license` | Source-available under FSL-1.1-ALv2 | Home (JSON-LD), Pricing, Terms | `LICENSE` | Verifiable |
| `c-proxy` | With `--proxy`, OpenAI and Anthropic keys never reach the command | Home, Features, Security | `Sources/PistachioCore/KeyProxy.swift`, `docs/cli.md` | Verifiable in source |
| `c-output` | Scenes show what Pistachio prints and shows, with example data | Every scene caption | `print` calls in `Sources/pistachio`, panel text in `App/Latchkey` | Verifiable in source |
| `c-name` | Pistachio is a Mac secrets manager from Snack Studio, made by Zach Shallbetter, and isn't related to the Pistachio Fi finance app | Home, README, llms.txt | Publisher and maker records above | Verifiable |
| `c-pro` | Pro is planned as a $79 one-time Mac App Store purchase | Home, Pricing | Owner decision; purchase built, not on sale | Proposed price |
| `c-teams` | Teams is planned at $15 per user a month | Pricing | Owner decision | Proposed price |
| `c-migration` | Migration from $2,500 | Teams, Pricing | Owner decision | Offered |
| `c-maker` | Designed and built by Zach Shallbetter, a systems engineer in Spokane, Washington; published by Snack Studio | Every footer, Home, guides, `humans.txt`, `llms.txt`, JSON-LD | The owner; the repository's sole author | Verifiable |

A claim that changes is corrected on every surface that carries it (the Where column), and the correction is noted
in `CHANGELOG.md`.

## Surfaces (PRP, DAP)

| Surface | Location | Discovery | Correction route |
|---|---|---|---|
| Product site | secretsinashell.com | Links, `sitemap.xml`, `robots.txt` | Support › Report a mistake (email or GitHub issue) |
| 404 page | `site/404.html` | Served for missing paths; `noindex`, not in the sitemap | Same |
| `llms.txt` | secretsinashell.com/llms.txt | Direct reference | Same |
| Social cards | `site/og.png` (home) and `site/social/` (one per page), from `scripts/og-image.html` | `og:image`, `twitter:image`, JSON-LD `primaryImageOfPage` | Same |
| Editorial articles | `site/articles/` | Header, footer, Home, Guides, sitemap, `llms.txt` | Same |
| Guides | `site/guides/` | Footer, home page, sitemap, `llms.txt` | Same |
| `humans.txt`, `llms-full.txt` | Site root | Direct reference; `llms-full.txt` from `llms.txt` | Same |
| IndexNow key | `site/<key>.txt` | Read by IndexNow when the owner submits URLs | Owner |
| Update feed | secretsinashell.com/appcast.xml | Read by the app (Sparkle); not in the sitemap | Same |
| Repository and README | github.com/SnackStudio/pistachio | Links from every footer and the docs | GitHub issues |
| Releases | github.com/SnackStudio/pistachio/releases | Download buttons | GitHub issues |
| Homebrew tap | `snackstudio/tap` (SnackStudio/homebrew-tap; `zachshallbetter/latchkey` migrates to it) | Install steps | That repository's issues |
| Mac App Store listing | `packaging/app-store/listing.md` (draft, not published) | Not live | Owner |
| App Help menu | Links to Help, Privacy, Terms and security reporting | In the app | Support |

## Access checks (DAP)

Receipt, 2026-11-13: local preview (`reg serve latchkey-site`, `127.0.0.1:3200`), Chrome, 14 pages at 320, 375,
1024 and 1440 pixels in light and dark.

| Check | Result |
|---|---|
| Each page has a title, description, canonical URL, Open Graph image and one `h1` | Passed |
| JSON-LD parses; `@id`s consistent (`#latchkey`, `#website`, `#snack-studio`); breadcrumbs on every page but the home page | Passed |
| Main content is in the HTML without scripts; scenes and the app window have static fallbacks | Passed |
| Internal links and in-page anchors resolve | Passed |
| `robots.txt` allows everything and names the sitemap; no page is `noindex` except the 404 | Passed |
| Sitemap lists every canonical page (32 on 2026-11-14) with dates from Git (`scripts/discovery.py`) | Passed |
| Every page names its author (meta, `rel="author"`, JSON-LD) and has its own social card | Passed |

Production states (fetchable, renderable, index-eligible, indexed, retrievable by AI systems) are `GRAY` until checked
on the published site, and indexed or cited states need Search Console, Bing Webmaster Tools or a sampled answer
panel to observe.

## Distribution ledger (DIS)

| Date | Asset | Destination | Kind | Rights | Notes |
|---|---|---|---|---|---|
| 2026-11 | Releases | GitHub Releases | Owned | FSL-1.1-ALv2 | Notarized disk images |
| 2026-11 | Cask | Homebrew tap | Owned | Same | Installs the release |

No earned, partner or paid distribution yet. None may use paid links, fake personas, undisclosed sponsorship or
automated outreach.

## Observation (OIP, MPF)

The site makes no third-party requests and sets no cookies. It counts page views with Vercel Web Analytics, served from the site itself. Each metric
below is defined; only availability has been observed. Every other value is `GRAY`, not zero.

| Metric | Numerator / denominator | Source | Needs |
|---|---|---|---|
| Availability (MPF-AV) | Sitemap URLs answering 200 with their canonical / sitemap URLs fetched | A dated fetch of the published site | A publish |
| Indexed coverage | Indexed pages / sitemap pages | Search Console, Bing Webmaster Tools | The owner's verification |
| Downloads | Release asset downloads per release | GitHub API (first-party, no visitor data) | Nothing |
| Referrals | Visits by source | Analytics | A privacy decision; none is planned |
| AI answers (MPF-RT is out of reach; answers are observed mentions only) | Answers that describe Pistachio correctly / queries asked | The panel below, by hand | A dated run |

### Observations

| Date | Metric | Value | Source |
|---|---|---|---|
| 2026-11-18 | Availability (MPF-AV) | 32 / 32: every URL in `sitemap.xml` answered 200 and named itself as canonical | A fetch of https://secretsinashell.com after the production deploy of `405a51c` (Vercel `dpl_wjFmjByJT2JhUZCDbgrahSxTk9dj`) |
| 2026-11-30 | Availability (MPF-AV) | 45 / 45: every sitemap URL answered 200 and named itself as canonical. All 10 article covers and social images matched the release. | Fetch of https://secretsinashell.com after the production deploy of `30fa8b0` (Vercel `dpl_859ZiQikSeHgWpq1tsmJmo66z3ry`) |

This says the published pages are reachable and self-consistent. It says nothing about indexing, ranking or answers.

### Query panel v0 (MPF-03)

Not yet run. Each run records the product and model (or "unknown"), date, answer, cited URLs and whether the
answer matches the claims above. Answers are a sample, not a census, and say nothing about which page was retrieved.

| ID | Query | Branded | Intent | Expected facts |
|---|---|---|---|---|
| q01 | What is Pistachio for Mac? | Yes | Identify | `c-storage`, `c-free`, `c-macos` |
| q02 | Is Pistachio free? | Yes | Evaluate | `c-free`, `c-pro` |
| q03 | How do I keep secrets out of .env files on a Mac? | No | Solve | references in files, values in Keychain |
| q04 | How can a coding agent use API keys without seeing them? | No | Solve | `c-proxy`, approvals and grants |
| q05 | Sync development environment variables between Macs | No | Solve | `c-storage`, `c-second-mac` (pending) |
| q06 | MCP server for secrets on macOS | No | Find | Pistachio's MCP server |
| q07 | Is Pistachio open source? | Yes | Evaluate | `c-license` (source-available, not open source) |
| q08 | Pistachio `lk run` | Yes | Use | what `lk run` does |

## Experiments (OEP)

None registered. The site changes made so far are preflight conformance, not measured effects; none is claimed to
improve discovery. An experiment needs a registered hypothesis, cohort and control, primary outcome, guardrails,
observation window, decision rule and rollback before it starts.

## Authority

Publishing the site, robots or canonical changes, Search Console and Bing verification, IndexNow submissions,
outreach, and public profile edits such as the repository description are the owner's to approve. Automated checks can
block a release; they can't approve a claim.
