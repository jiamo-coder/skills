# Environment readiness checklist

This checklist is generic; it is not evidence that any real environment is ready. Keep project-specific assessments in a private project repository, not the public Skill distribution.

Candidate environment checks:

- Sample target files alone do not prove that an isolated environment exists.
- Require a dedicated non-root release identity, a pinned host key, and an administrator-owned fixed entry. Do not accept default root accounts or password fallback for new targets.
- Inspect the actual release script for interactive sudo, unverified host identities, destructive frontend replacement, and missing rollback before permitting a release.
- A database/upload reset is not a harmless readiness probe. Never run one merely to check isolation.

Before changing the candidate registry entry to `ready`, the administrator and project owner must verify:

1. Staging host, domain, service, directory, database, uploads, and credentials are isolated from production. A shared ECS is acceptable only when each write target and service is separate and the release entry enforces those boundaries.
2. The shareholder has an individual SSH identity; the host public key and fingerprint are verified through a trusted channel; a project-specific non-root account and root-owned fixed entry are installed once.
3. The staging executor validates artifact SHA-256, target, account and scope; it never runs uploaded scripts as root. It checks disk/configuration and backup prerequisites before switching.
4. Failure after switch restores the previous backend and every served frontend, then verifies both service health and a business-facing route. SQLite restoration is a separate decision and must not be implemented as automatic overwrite of online data.
5. A trusted server-side release record is persisted on success and failure and copied off-server. A non-programmer completes an isolated release and failed-release rollback drill without the original developer's private configuration.

If any item cannot be verified without production changes, keep this entry `candidate` and use a separate no-production-data test application instead. Do not reuse the production host merely by changing a directory name.
