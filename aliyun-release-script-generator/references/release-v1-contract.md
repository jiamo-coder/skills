# Release V1 deterministic contract

`scripts/release_v1.mjs` is a local, dependency-free validator. It does not deploy, grant permissions, or authenticate a human. The same registry and plan format can be consumed by a later CI/CD workflow.

## Registry

Store `deploy/release/project.json` in each project repository. It must contain no password, private key, token, or environment-file values. The top-level fields are `schemaVersion: 1`, `projectId`, `repository.url`, `artifact.format: "tgz"`, and `environments`. Each environment has `status: "candidate" | "ready"`. Candidate entries may be incomplete and cannot produce release plans.

Ready environments require `host`, `sshPort`, `deployUser`, `authMethod: "key" | "agent"`, a host Ed25519 public key and SHA-256 fingerprint verified out of band, `root`, `service`, `releaseEntry`, `allowedScopes`, `health`, `acceptance`, `rollback`, `backup`, and `history`. The `history` location must be outside the release directory, owned by the server administrator, and copied off-server. `allowedScopes` in the repository is a requested workflow limit, **not** authoritative permission; the administrator-owned entry independently enforces project, account, environment, directory, scope, and service.

Example of the checks portion of a ready environment:

```json
{
  "health": [{ "id": "api", "url": "https://staging.example.com/api/health", "expectedStatus": 200 }],
  "acceptance": [{ "id": "login-page", "url": "https://staging.example.com/login", "expectedStatus": 200 }],
  "rollback": { "strategy": "previous-release", "verifyHealthIds": ["api"] },
  "backup": { "kind": "sqlite", "databasePath": "/service/example/data/app.sqlite", "maxAgeHours": 48 },
  "history": { "kind": "server-owned", "path": "/var/log/project-releases/example.jsonl" }
}
```

`acceptance` lists the business-facing checks to perform, but an HTTP status alone is not business acceptance. The project executor must implement assertions appropriate to the route, authentication, and data. Schema validation does not prove that a check was run.

## Plan and receipt

`plan` binds a candidate release to one immutable version (`git:<40-character SHA>` or `vX.Y.Z-build.N`), project, environment, scope, identity reference, registry hash, artifact SHA-256, and size. It checks that the artifact is a readable `.tgz` without obvious out-of-root paths; the server must independently validate it. `verify-plan` catches local registry or artifact changes. The plan is a request, not an approval; the SSH identity and the administrator-owned entry make the final authorization decision.

A trusted server-side receipt has `schemaVersion: 1`, `releaseId`, `projectId`, `environment`, `version`, `artifactSha256`, verified `actor`, `status: success | failed | rolled-back`, `stages` with named results, `rollback.status`, and `completedAt`. Success requires successful `health` and `acceptance` stages; a rolled-back result requires verified rollback. The server stores this record even on failure, with old/new release IDs, backups, timestamps, error class, and evidence references as project-specific extensions. Do not put secrets in the receipt. The local `validate-receipt` command only validates shape; it does not prove a client-supplied receipt is authentic or durably stored.

`prepare-offsite-summary` produces a minimal, allowlisted JSON document with version, artifact hash, unique actor, stage outcomes, rollback status, completion time, and source receipt hash. It strips host, paths, raw diagnostics, and unknown fields. This is a **local preparation step only**: it does not upload, prove that the source came from the server, or prove Gitee is private. Do not push summaries to a public repository. Before enabling offsite sync, an administrator must verify that the destination is a company-controlled private repository, grant a dedicated least-privilege write identity, and check readback plus retention. The current public GitHub Skills repository is for Skill source, not operational history.

## Commands

```bash
RELEASE_SKILL="${CODEX_HOME:-$HOME/.codex}/skills/aliyun-release-script-generator"
node "$RELEASE_SKILL/scripts/release_v1.mjs" validate-registry --registry deploy/release/project.json --env staging --require-ready true
node "$RELEASE_SKILL/scripts/release_v1.mjs" plan --registry deploy/release/project.json --env staging --identity "$HOME/.config/aliyun-release/identities/my-id.json" --artifact /absolute/path/release.tgz --version 'git:<commit-sha>' --scope web --output /absolute/path/release-plan.json
node "$RELEASE_SKILL/scripts/release_v1.mjs" verify-plan --plan /absolute/path/release-plan.json --registry deploy/release/project.json --artifact /absolute/path/release.tgz
node "$RELEASE_SKILL/scripts/release_v1.mjs" check-access --registry deploy/release/project.json --env staging --identity "$HOME/.config/aliyun-release/identities/my-id.json" --scope web
node "$RELEASE_SKILL/scripts/release_v1.mjs" prepare-offsite-summary --receipt /absolute/path/server-receipt.json --output /absolute/path/private-summary.json
```

These commands do not replace the project's deterministic build, server-side preflight, backup, switch, health, business checks, rollback, or durable history. Until the project executor and administrator-owned entry implement those steps and pass an isolated release/rollback drill, the V1 foundation must report `not ready`, not `released`.
