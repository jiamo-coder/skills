#!/usr/bin/env node
import fs from 'node:fs';
import crypto from 'node:crypto';
import path from 'node:path';
import os from 'node:os';
import { spawnSync } from 'node:child_process';

const die = (message) => { console.error(`Release V1: ${message}`); process.exit(1); };
const readJson = (file) => {
  try { return JSON.parse(fs.readFileSync(file, 'utf8')); }
  catch (error) { die(`无法读取 JSON ${file}: ${error.message}`); }
};
const hashFile = (file) => crypto.createHash('sha256').update(fs.readFileSync(file)).digest('hex');
const isObject = (value) => value !== null && typeof value === 'object' && !Array.isArray(value);
const assert = (condition, message) => { if (!condition) die(message); };
const slug = (value) => typeof value === 'string' && /^[a-z][a-z0-9-]{1,48}$/.test(value);
const account = (value) => typeof value === 'string' && /^[a-z_][a-z0-9_-]{1,48}$/.test(value) && value !== 'root';
const absolutePath = (value) => typeof value === 'string' && /^\/(?:[A-Za-z0-9_.-]+\/)*[A-Za-z0-9_.-]+$/.test(value) && !value.split('/').includes('..');
const fingerprint = (value) => typeof value === 'string' && /^SHA256:[A-Za-z0-9+/]{43}$/.test(value);
const hostPublicKey = (value) => typeof value === 'string' && /^ssh-ed25519 [A-Za-z0-9+/=]+$/.test(value);
const sha256 = (value) => typeof value === 'string' && /^[a-f0-9]{64}$/.test(value);
const statusCode = (value) => Number.isInteger(value) && value >= 200 && value <= 399;
const url = (value) => {
  try { const parsed = new URL(value); return parsed.protocol === 'https:' && !!parsed.hostname && !parsed.username && !parsed.password && !parsed.search && !parsed.hash; }
  catch { return false; }
};
const repositoryUrl = (value) => {
  if (typeof value !== 'string') return false;
  if (/^git@[A-Za-z0-9.-]+:[A-Za-z0-9._/-]+\.git$/.test(value)) return true;
  try {
    const parsed = new URL(value);
    return parsed.protocol === 'https:' && !!parsed.hostname && !parsed.username && !parsed.password && !parsed.search && !parsed.hash;
  } catch { return false; }
};

function rejectSecretKeys(value, location = 'registry') {
  if (Array.isArray(value)) {
    value.forEach((item, index) => rejectSecretKeys(item, `${location}[${index}]`));
  } else if (isObject(value)) {
    for (const [key, item] of Object.entries(value)) {
      assert(!/(password|privatekey|token|secret|credential|apikey)/i.test(key), `${location}.${key}: 注册表不得包含凭据字段`);
      rejectSecretKeys(item, `${location}.${key}`);
    }
  }
}

function checkList(items, label) {
  assert(Array.isArray(items) && items.length > 0, `${label} 至少需要一项`);
  const ids = new Set();
  for (const item of items) {
    assert(isObject(item) && slug(item.id) && url(item.url) && statusCode(item.expectedStatus), `${label} 项无效`);
    assert(!ids.has(item.id), `${label} ID 重复: ${item.id}`);
    ids.add(item.id);
  }
  return ids;
}

function validateRegistry(registry, envName, requireReady = false) {
  assert(isObject(registry) && registry.schemaVersion === 1, '注册表 schemaVersion 必须为 1');
  rejectSecretKeys(registry);
  assert(slug(registry.projectId), 'projectId 无效');
  assert(isObject(registry.repository) && repositoryUrl(registry.repository.url), 'repository.url 无效或包含凭据');
  assert(isObject(registry.artifact) && registry.artifact.format === 'tgz', '目前仅支持 tgz 制品契约');
  assert(isObject(registry.environments) && Object.keys(registry.environments).length > 0, '缺少 environments');
  const names = envName ? [envName] : Object.keys(registry.environments);
  for (const name of names) {
    assert(slug(name), `环境名无效: ${name}`);
    const env = registry.environments[name];
    assert(isObject(env) && ['candidate', 'ready'].includes(env.status), `${name}: status 必须为 candidate 或 ready`);
    if (requireReady) assert(env.status === 'ready', `${name}: 仍是候选环境，不允许生成发布计划`);
    if (env.status === 'candidate' && !requireReady) continue;
    assert(typeof env.host === 'string' && /^[A-Za-z0-9][A-Za-z0-9.-]*$/.test(env.host), `${name}: host 无效`);
    assert(Number.isInteger(env.sshPort) && env.sshPort >= 1 && env.sshPort <= 65535, `${name}: sshPort 无效`);
    assert(account(env.deployUser), `${name}: deployUser 无效或为 root`);
    assert(env.authMethod === 'key' || env.authMethod === 'agent', `${name}: V1 新环境只能使用 key/agent`);
    assert(fingerprint(env.hostKeyFingerprint), `${name}: 缺少经独立渠道核实的主机指纹`);
    assert(hostPublicKey(env.hostPublicKey), `${name}: 缺少经独立渠道核实的主机公钥`);
    const wireKey = Buffer.from(env.hostPublicKey.split(' ')[1], 'base64');
    const derivedFingerprint = `SHA256:${crypto.createHash('sha256').update(wireKey).digest('base64').replace(/=+$/, '')}`;
    assert(derivedFingerprint === env.hostKeyFingerprint, `${name}: 主机公钥与指纹不一致`);
    assert(absolutePath(env.root) && absolutePath(env.releaseEntry), `${name}: root/releaseEntry 必须为安全绝对路径`);
    assert(typeof env.service === 'string' && /^[A-Za-z0-9_.@-]+\.service$/.test(env.service), `${name}: service 无效`);
    assert(Array.isArray(env.allowedScopes) && env.allowedScopes.length > 0 &&
      env.allowedScopes.every((s) => ['web', 'backend', 'data'].includes(s)) &&
      new Set(env.allowedScopes).size === env.allowedScopes.length, `${name}: allowedScopes 无效`);
    const healthIds = checkList(env.health, `${name}.health`);
    checkList(env.acceptance, `${name}.acceptance`);
    assert(isObject(env.rollback) && env.rollback.strategy === 'previous-release' &&
      Array.isArray(env.rollback.verifyHealthIds) && env.rollback.verifyHealthIds.length > 0 &&
      env.rollback.verifyHealthIds.every((id) => healthIds.has(id)), `${name}: rollback 验证无效`);
    assert(isObject(env.backup) && ['none', 'sqlite'].includes(env.backup.kind), `${name}: backup.kind 无效`);
    if (env.allowedScopes.includes('data')) assert(env.backup.kind !== 'none', `${name}: data 范围必须有备份策略`);
    if (env.backup.kind === 'sqlite') {
      assert(absolutePath(env.backup.databasePath) && Number.isInteger(env.backup.maxAgeHours) &&
        env.backup.maxAgeHours > 0, `${name}: SQLite 备份策略无效`);
    }
    assert(isObject(env.history) && env.history.kind === 'server-owned' &&
      absolutePath(env.history.path) && !env.history.path.startsWith(`${env.root}/`),
      `${name}: 发布历史必须在发布目录外，由服务器受控保存`);
  }
  return names.map((name) => `${name}:${registry.environments[name].status}`);
}

function parseFlags(args) {
  const result = {};
  while (args.length) {
    const name = args.shift();
    assert(name.startsWith('--') && args.length > 0, `参数无效: ${name}`);
    assert(!Object.hasOwn(result, name), `重复参数: ${name}`);
    result[name] = args.shift();
  }
  return result;
}

function validateIdentity(profile) {
  assert(isObject(profile) && profile.schemaVersion === 1 && slug(profile.identityId) &&
    absolutePath(profile.keyFile) && absolutePath(profile.publicKeyFile) &&
    fingerprint(profile.fingerprint), '个人身份引用无效');
  assert(fs.existsSync(profile.keyFile) && fs.existsSync(profile.publicKeyFile), '个人密钥文件不存在');
}

function checkAccess(registry, envName, identity, scope) {
  const env = registry.environments[envName];
  assert(env.allowedScopes.includes(scope), '环境不允许此发布范围');
  const stateDir = fs.mkdtempSync(path.join(os.tmpdir(), 'release-v1-ssh-'));
  try {
    const alias = `release-${registry.projectId}-${envName}`;
    const knownHosts = path.join(stateDir, 'known_hosts');
    fs.writeFileSync(knownHosts, `${alias} ${env.hostPublicKey}\n`, { mode: 0o600 });
    const sshArgs = [
      '-T', '-p', String(env.sshPort),
      '-o', `HostKeyAlias=${alias}`, '-o', `UserKnownHostsFile=${knownHosts}`,
      '-o', 'GlobalKnownHostsFile=/dev/null', '-o', 'StrictHostKeyChecking=yes',
      '-o', 'UpdateHostKeys=no', '-o', 'BatchMode=yes', '-o', 'IdentitiesOnly=yes',
      '-o', 'PreferredAuthentications=publickey', '-o', 'PasswordAuthentication=no',
      '-o', 'KbdInteractiveAuthentication=no', '-o', 'ConnectTimeout=10',
      '-i', env.authMethod === 'agent' ? identity.publicKeyFile : identity.keyFile,
      `${env.deployUser}@${env.host}`,
    ];
    if (env.authMethod === 'agent') {
      const agent = spawnSync('ssh-add', ['-L'], { encoding: 'utf8', timeout: 10000 });
      const selected = fs.readFileSync(identity.publicKeyFile, 'utf8').trim().split(/\s+/).slice(0, 2).join(' ');
      assert(agent.status === 0 && agent.stdout.split('\n').some((line) => line.split(/\s+/).slice(0, 2).join(' ') === selected),
        'ssh-agent 中没有已解锁的指定个人密钥');
    }
    const run = (remoteCommand, label) => {
      const result = spawnSync('ssh', [...sshArgs, remoteCommand], { encoding: 'utf8', timeout: 20000 });
      assert(result.status === 0 && !result.error, `${label}失败：密钥、主机身份或服务器权限不满足要求`);
      return result.stdout.trim();
    };
    assert(run('id -un', '登录检查') === env.deployUser, '登录账号与项目注册表不一致');
    run(`sudo -n -- ${env.releaseEntry} preflight ${registry.projectId} ${scope} ${env.root} ${env.service}`, '固定入口只读预检');
    console.log(`只读连接和权限检查通过: ${registry.projectId}/${envName}/${scope}`);
  } finally {
    fs.rmSync(stateDir, { recursive: true, force: true });
  }
}

function checkArtifact(file) {
  const stat = fs.lstatSync(file);
  assert(stat.isFile() && !stat.isSymbolicLink() && stat.size > 0, '制品须为非空普通文件且不可为软链接');
  const listing = spawnSync('tar', ['-tzf', file], { encoding: 'utf8', timeout: 20000, maxBuffer: 8 * 1024 * 1024 });
  assert(listing.status === 0 && !listing.error, '制品不是可读取的 tgz 归档');
  for (const entry of listing.stdout.split('\n').filter(Boolean)) {
    assert(!entry.startsWith('/') && !entry.split('/').includes('..'), '制品包含越界路径');
  }
  return { sha256: hashFile(file), bytes: stat.size };
}

function validatePlan(plan) {
  assert(isObject(plan) && plan.schemaVersion === 1 && typeof plan.releaseId === 'string' &&
    /^[0-9a-f-]{36}$/.test(plan.releaseId), '发布计划 ID 无效');
  assert(slug(plan.projectId) && slug(plan.environment) && slug(plan.identityId), '发布计划身份或目标无效');
  assert(typeof plan.version === 'string' && /^(git:[0-9a-f]{40}|v[0-9]+\.[0-9]+\.[0-9]+-build\.[1-9][0-9]*)$/.test(plan.version), '版本必须为不可变 Git SHA 或发布 tag');
  assert(['web', 'backend', 'data'].includes(plan.scope) && sha256(plan.artifactSha256) &&
    sha256(plan.registrySha256) && fingerprint(plan.identityFingerprint), '发布计划范围或哈希无效');
  assert(Number.isInteger(plan.artifactBytes) && plan.artifactBytes > 0, '制品大小无效');
  assert(typeof plan.createdAt === 'string' && !Number.isNaN(Date.parse(plan.createdAt)), '计划时间无效');
}

function validateReceipt(receipt) {
  assert(isObject(receipt) && receipt.schemaVersion === 1, '回执版本无效');
  assert(typeof receipt.releaseId === 'string' && /^[0-9a-f-]{36}$/.test(receipt.releaseId), '回执 releaseId 无效');
  assert(slug(receipt.projectId) && slug(receipt.environment) && sha256(receipt.artifactSha256), '回执目标或制品无效');
  assert(typeof receipt.version === 'string' && /^(git:[0-9a-f]{40}|v[0-9]+\.[0-9]+\.[0-9]+-build\.[1-9][0-9]*)$/.test(receipt.version), '回执版本无效');
  assert(typeof receipt.actor === 'string' && receipt.actor.length > 0 && receipt.actor.length <= 128, '回执缺少服务器核实的操作主体');
  assert(['success', 'failed', 'rolled-back'].includes(receipt.status), '回执状态无效');
  assert(Array.isArray(receipt.stages) && receipt.stages.length > 0 &&
    receipt.stages.every((item) => isObject(item) && slug(item.id) && ['success', 'failed', 'skipped'].includes(item.status)), '回执阶段无效');
  assert(isObject(receipt.rollback) && ['not-needed', 'verified', 'failed', 'not-attempted'].includes(receipt.rollback.status), '回执回退状态无效');
  if (receipt.status === 'success') {
    assert(receipt.rollback.status === 'not-needed' &&
      ['health', 'acceptance'].every((id) => receipt.stages.some((stage) => stage.id === id && stage.status === 'success')),
    '成功回执必须包含健康及业务验收通过，且无需回退');
  }
  if (receipt.status === 'rolled-back') assert(receipt.rollback.status === 'verified', '已回退回执必须核实回退结果');
  assert(typeof receipt.completedAt === 'string' && !Number.isNaN(Date.parse(receipt.completedAt)), '回执完成时间无效');
}

function prepareOffsiteSummary(receiptFile, output) {
  const receipt = readJson(receiptFile);
  validateReceipt(receipt);
  assert(path.isAbsolute(output) && !fs.existsSync(output), '脱敏摘要输出须为尚不存在的绝对路径');
  const summary = {
    schemaVersion: 1,
    releaseId: receipt.releaseId,
    projectId: receipt.projectId,
    environment: receipt.environment,
    version: receipt.version,
    artifactSha256: receipt.artifactSha256,
    actor: receipt.actor,
    status: receipt.status,
    stages: receipt.stages.map(({ id, status }) => ({ id, status })),
    rollback: { status: receipt.rollback.status },
    completedAt: receipt.completedAt,
    sourceReceiptSha256: hashFile(receiptFile),
  };
  fs.writeFileSync(output, `${JSON.stringify(summary, null, 2)}\n`, { mode: 0o600, flag: 'wx' });
  console.log(`已准备私有异地存档摘要（尚未上传）: ${output}`);
}

const [command, ...rest] = process.argv.slice(2);
const args = parseFlags(rest);
if (command === 'validate-registry') {
  const file = args['--registry'];
  assert(file, '缺少 --registry');
  const results = validateRegistry(readJson(file), args['--env'], args['--require-ready'] === 'true');
  console.log(`注册表有效: ${results.join(', ')}`);
} else if (command === 'plan') {
  const registryFile = args['--registry'], artifactFile = args['--artifact'];
  const envName = args['--env'], identityFile = args['--identity'], output = args['--output'];
  assert(registryFile && artifactFile && envName && identityFile && output, 'plan 缺少必填参数');
  const registry = readJson(registryFile), identity = readJson(identityFile);
  validateRegistry(registry, envName, true);
  validateIdentity(identity);
  assert(/^(git:[0-9a-f]{40}|v[0-9]+\.[0-9]+\.[0-9]+-build\.[1-9][0-9]*)$/.test(args['--version'] ?? ''), '版本必须为不可变 Git SHA 或发布 tag');
  const scope = args['--scope'];
  assert(registry.environments[envName].allowedScopes.includes(scope), '环境不允许此发布范围');
  assert(path.isAbsolute(output) && !fs.existsSync(output), '输出计划须为尚不存在的绝对路径');
  const artifact = checkArtifact(artifactFile);
  const plan = {
    schemaVersion: 1, releaseId: crypto.randomUUID(), projectId: registry.projectId,
    environment: envName, identityId: identity.identityId, identityFingerprint: identity.fingerprint,
    version: args['--version'], scope, artifactSha256: artifact.sha256, artifactBytes: artifact.bytes,
    registrySha256: hashFile(registryFile), createdAt: new Date().toISOString(),
  };
  fs.writeFileSync(output, `${JSON.stringify(plan, null, 2)}\n`, { mode: 0o600, flag: 'wx' });
  console.log(`已生成待授权计划: ${output}`);
} else if (command === 'verify-plan') {
  const plan = readJson(args['--plan']), registryFile = args['--registry'], artifactFile = args['--artifact'];
  assert(registryFile && artifactFile, 'verify-plan 缺少参数');
  validatePlan(plan);
  const registry = readJson(registryFile);
  validateRegistry(registry, plan.environment, true);
  assert(plan.projectId === registry.projectId && registry.environments[plan.environment].allowedScopes.includes(plan.scope), '计划与环境配置不一致');
  assert(plan.registrySha256 === hashFile(registryFile), '注册表在计划后发生变化');
  const artifact = checkArtifact(artifactFile);
  assert(plan.artifactSha256 === artifact.sha256 && plan.artifactBytes === artifact.bytes, '制品在计划后发生变化');
  console.log(`计划和制品一致: ${plan.releaseId}`);
} else if (command === 'validate-receipt') {
  validateReceipt(readJson(args['--receipt']));
  console.log('回执结构有效；真实性仍须以服务器受控记录为准');
} else if (command === 'prepare-offsite-summary') {
  assert(args['--receipt'] && args['--output'], 'prepare-offsite-summary 缺少参数');
  prepareOffsiteSummary(args['--receipt'], args['--output']);
} else if (command === 'check-access') {
  const registry = readJson(args['--registry']), envName = args['--env'], identity = readJson(args['--identity']);
  assert(envName && args['--scope'], 'check-access 缺少环境或发布范围');
  validateRegistry(registry, envName, true);
  validateIdentity(identity);
  checkAccess(registry, envName, identity, args['--scope']);
} else {
  die('命令: validate-registry | plan | verify-plan | validate-receipt | prepare-offsite-summary | check-access');
}
