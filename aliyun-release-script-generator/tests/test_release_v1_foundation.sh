#!/usr/bin/env bash
set -euo pipefail
SKILLS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TOOL="$SKILLS_ROOT/aliyun-release-script-generator/scripts/release_v1.mjs"
IDENTITY="$SKILLS_ROOT/aliyun-release-script-generator/scripts/init_release_identity.sh"
INSTALLER="$SKILLS_ROOT/scripts/install_release_skills.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

expect_failure() {
  if "$@" >/dev/null 2>&1; then
    echo "预期失败却成功: $*" >&2
    exit 1
  fi
}

CODEX_HOME="$TMP/codex" bash "$INSTALLER" --check >/dev/null
CODEX_HOME="$TMP/codex" bash "$INSTALLER" --install >/dev/null
[[ -L "$TMP/codex/skills/aliyun-multi-app-deploy" ]]
[[ -L "$TMP/codex/skills/aliyun-release-script-generator" ]]
CODEX_HOME="$TMP/codex" bash "$INSTALLER" --install >/dev/null

mkdir -p "$TMP/keys"
ssh-keygen -q -t ed25519 -N '' -f "$TMP/keys/test-release" >/dev/null
bash "$IDENTITY" --identity shareholder-one --key-file "$TMP/keys/test-release" --profile-dir "$TMP/profiles" > "$TMP/handoff"
bash "$IDENTITY" --identity shareholder-one --profile-dir "$TMP/profiles" --check >/dev/null
[[ "$(stat -f %Lp "$TMP/profiles/shareholder-one.json" 2>/dev/null || stat -c %a "$TMP/profiles/shareholder-one.json")" == 600 ]]
expect_failure bash "$IDENTITY" --identity shareholder-one --key-file "$TMP/keys/test-release" --profile-dir "$TMP/profiles"

candidate="$SKILLS_ROOT/aliyun-release-script-generator/references/sample-project.candidate.json"
node "$TOOL" validate-registry --registry "$candidate" >/dev/null
expect_failure node "$TOOL" validate-registry --registry "$candidate" --env staging --require-ready true

host_public_key="$(awk '{print $1 " " $2}' "$TMP/keys/test-release.pub")"
host_fingerprint="$(ssh-keygen -lf "$TMP/keys/test-release.pub" -E sha256 | awk '{print $2}')"
cat > "$TMP/registry.json" <<JSON
{
  "schemaVersion": 1,
  "projectId": "sample-app",
  "repository": { "url": "git@example.com:company/sample-app.git" },
  "artifact": { "format": "tgz" },
  "environments": {
    "staging": {
      "status": "ready", "host": "staging.example.com", "sshPort": 22,
      "deployUser": "release_sample", "authMethod": "key",
      "hostKeyFingerprint": "$host_fingerprint", "hostPublicKey": "$host_public_key",
      "root": "/service/sample-app", "service": "sample-app.service",
      "releaseEntry": "/usr/local/sbin/sample-app-release",
      "allowedScopes": ["web"],
      "health": [{ "id": "api", "url": "https://staging.example.com/api/health", "expectedStatus": 200 }],
      "acceptance": [{ "id": "login-page", "url": "https://staging.example.com/login", "expectedStatus": 200 }],
      "rollback": { "strategy": "previous-release", "verifyHealthIds": ["api"] },
      "backup": { "kind": "none" },
      "history": { "kind": "server-owned", "path": "/var/log/project-releases/sample-app.jsonl" }
    }
  }
}
JSON
node "$TOOL" validate-registry --registry "$TMP/registry.json" --env staging --require-ready true >/dev/null
node - "$TMP/registry.json" "$TMP/bad-registry.json" <<'NODE'
const fs=require('node:fs'), r=JSON.parse(fs.readFileSync(process.argv[2],'utf8'));
r.environments.staging.password='must-not-appear'; fs.writeFileSync(process.argv[3],JSON.stringify(r));
NODE
expect_failure node "$TOOL" validate-registry --registry "$TMP/bad-registry.json"
node - "$TMP/registry.json" "$TMP/bad-registry.json" <<'NODE'
const fs=require('node:fs'), r=JSON.parse(fs.readFileSync(process.argv[2],'utf8'));
r.environments.staging.hostKeyFingerprint='SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'; fs.writeFileSync(process.argv[3],JSON.stringify(r));
NODE
expect_failure node "$TOOL" validate-registry --registry "$TMP/bad-registry.json"
node - "$TMP/registry.json" "$TMP/bad-registry.json" <<'NODE'
const fs=require('node:fs'), r=JSON.parse(fs.readFileSync(process.argv[2],'utf8'));
r.repository.url='https://user:token@example.com/repo.git'; fs.writeFileSync(process.argv[3],JSON.stringify(r));
NODE
expect_failure node "$TOOL" validate-registry --registry "$TMP/bad-registry.json"
mkdir -p "$TMP/bin"
cat > "$TMP/bin/ssh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$TEST_SSH_CALLS"
case "${*: -1}" in
  'id -un') echo release_sample ;;
  'sudo -n -- /usr/local/sbin/sample-app-release preflight sample-app web /service/sample-app sample-app.service') ;;
  *) exit 1 ;;
esac
SH
chmod +x "$TMP/bin/ssh"
export TEST_SSH_CALLS="$TMP/ssh-calls"
PATH="$TMP/bin:$PATH" node "$TOOL" check-access --registry "$TMP/registry.json" --env staging \
  --identity "$TMP/profiles/shareholder-one.json" --scope web >/dev/null
grep -Fq 'StrictHostKeyChecking=yes' "$TEST_SSH_CALLS"
grep -Fq 'PasswordAuthentication=no' "$TEST_SSH_CALLS"
expect_failure node "$TOOL" check-access --registry "$candidate" --env staging \
  --identity "$TMP/profiles/shareholder-one.json" --scope web
expect_failure env PATH="$TMP/bin:$PATH" node "$TOOL" check-access --registry "$TMP/registry.json" --env staging \
  --identity "$TMP/profiles/shareholder-one.json" --scope data
mkdir -p "$TMP/payload"
printf 'test artifact\n' > "$TMP/payload/index.html"
tar -czf "$TMP/release.tgz" -C "$TMP/payload" .
printf 'not a tgz\n' > "$TMP/bad.tgz"
expect_failure node "$TOOL" plan --registry "$TMP/registry.json" --env staging \
  --identity "$TMP/profiles/shareholder-one.json" --artifact "$TMP/bad.tgz" \
  --version "git:$(printf 'a%.0s' {1..40})" --scope web --output "$TMP/bad-plan.json"
node "$TOOL" plan --registry "$TMP/registry.json" --env staging \
  --identity "$TMP/profiles/shareholder-one.json" --artifact "$TMP/release.tgz" \
  --version "git:$(printf 'a%.0s' {1..40})" --scope web --output "$TMP/plan.json" >/dev/null
node "$TOOL" verify-plan --plan "$TMP/plan.json" --registry "$TMP/registry.json" --artifact "$TMP/release.tgz" >/dev/null
expect_failure node "$TOOL" plan --registry "$TMP/registry.json" --env staging \
  --identity "$TMP/profiles/shareholder-one.json" --artifact "$TMP/release.tgz" \
  --version "git:$(printf 'a%.0s' {1..40})" --scope data --output "$TMP/denied.json"
printf 'changed\n' >> "$TMP/release.tgz"
expect_failure node "$TOOL" verify-plan --plan "$TMP/plan.json" --registry "$TMP/registry.json" --artifact "$TMP/release.tgz"

node - "$TMP/plan.json" "$TMP/receipt.json" <<'NODE'
const fs = require('node:fs');
const [planFile, receiptFile] = process.argv.slice(2);
const p = JSON.parse(fs.readFileSync(planFile, 'utf8'));
fs.writeFileSync(receiptFile, JSON.stringify({
  schemaVersion: 1, releaseId: p.releaseId, projectId: p.projectId, environment: p.environment,
  version: p.version, artifactSha256: p.artifactSha256, actor: 'release_sample',
  status: 'success', stages: [{id:'health',status:'success'},{id:'acceptance',status:'success'}],
  rollback: {status:'not-needed'}, completedAt: new Date().toISOString()
}));
NODE
node "$TOOL" validate-receipt --receipt "$TMP/receipt.json" >/dev/null
node - "$TMP/receipt.json" <<'NODE'
const fs=require('node:fs'),f=process.argv[2],r=JSON.parse(fs.readFileSync(f,'utf8'));
r.host='private-server.example';r.diagnostic='do-not-export';fs.writeFileSync(f,JSON.stringify(r));
NODE
node "$TOOL" prepare-offsite-summary --receipt "$TMP/receipt.json" --output "$TMP/private-summary.json" >/dev/null
node - "$TMP/private-summary.json" "$TMP/receipt.json" <<'NODE'
const fs=require('node:fs'),crypto=require('node:crypto');
const s=fs.readFileSync(process.argv[2],'utf8'),r=fs.readFileSync(process.argv[3]);
const d=JSON.parse(s);
if(s.includes('private-server.example')||s.includes('do-not-export')||d.actor!=='release_sample'||d.sourceReceiptSha256!==crypto.createHash('sha256').update(r).digest('hex'))process.exit(1);
NODE
expect_failure node "$TOOL" prepare-offsite-summary --receipt "$TMP/receipt.json" --output "$TMP/private-summary.json"
node - "$TMP/receipt.json" <<'NODE'
const fs=require('node:fs'), f=process.argv[2], r=JSON.parse(fs.readFileSync(f,'utf8'));
r.stages=r.stages.filter(s=>s.id!=='acceptance'); fs.writeFileSync(f,JSON.stringify(r));
NODE
expect_failure node "$TOOL" validate-receipt --receipt "$TMP/receipt.json"

mkdir -p "$TMP/project"
expect_failure bash "$SKILLS_ROOT/aliyun-multi-app-deploy/scripts/render_configs.sh" 'bad;domain.example' 8018 sample-app
expect_failure bash "$SKILLS_ROOT/aliyun-multi-app-deploy/scripts/render_configs.sh" sample.example.com 70000 sample-app
expect_failure bash "$SKILLS_ROOT/aliyun-multi-app-deploy/scripts/render_configs.sh" sample.example.com 8018 '../escape'
expect_failure bash "$SKILLS_ROOT/aliyun-multi-app-deploy/scripts/render_configs.sh" 'sample.example.com.' 8018 sample-app
expect_failure bash "$SKILLS_ROOT/aliyun-multi-app-deploy/scripts/init_deploy_config.sh" "$TMP/project" sample-app \
  --auth password --non-interactive
expect_failure bash "$SKILLS_ROOT/aliyun-multi-app-deploy/scripts/init_deploy_config.sh" "$TMP/project" sample-app \
  --auth key --user root --non-interactive
echo 'Release V1 foundation tests passed'
