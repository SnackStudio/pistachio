# State outside the repository

What the project believes about things the repository cannot test: hosted services, dashboard settings, domains,
billing, DNS, whether a secret is set. Each entry says where it was seen, by whom and when (`AGENTS.md`, Status
honesty). An entry is a claim. Older than 7 days it counts as unverified, and an agent checks the service itself,
or says "not checked" and asks the human, before advice or action that depends on it. Other notes link here
instead of restating these.

Kinds of source: **seen** (looked at the service or its dashboard), **reported** (the human said so), **inferred**
(worked out from something else; say from what). Never write an inference as seen. Record a human's decision and an
agent's reason for it apart.

| Claim | Source | Checked | By |
| --- | --- | --- | --- |
| App Review approved the first Mac App Store version, the 0.5 release | reported by the owner in a session | 2026-12-22 | owner |
| The App Review contact and the export compliance answer in App Store Connect are still correct for 0.8.0 (`reviewContactConfirmed`, `exportComplianceReviewed` in `packaging/app-store/readiness.json`) | reported by the owner in a session | 2026-12-22 | owner |
