---
name: aliyun-multi-app-deploy
description: 为阿里云 ECS 上的 Node API + SQLite + 静态前端项目生成可直接使用的部署配置，并在项目首次调用时创建本机私有服务器连接文件。用户确认域名、端口、项目名后，输出独立 Nginx HTTP/HTTPS 配置、全局 include、API env、systemd 和部署变量；有项目目录时还会记录服务器 IP、SSH 账号、端口和认证方式。用户提到阿里云、ECS、Nginx、Certbot、systemd、env、服务器配置、同机多项目、SSL 或上线配置时优先使用。
---

# Aliyun Multi-App Deploy

为同一台阿里云 ECS 上的多个项目生成一套统一的服务器侧部署配置。

这个 skill 的目标很窄也很明确：

- 只处理服务器侧配置
- 只收集 `domain`、`port`、`project_name`
- 输出用户可以直接复制的独立 Nginx、env、systemd 和本机变量配置
- 在当前项目中首次调用时，自动创建并保护 `deploy/aliyun/.deploy.local.sh`

不要替用户发明项目自己的构建命令、打包目录或启动方式。如果用户需要完整的 `package_release.sh` 或 `deploy_release.sh`，先说明这需要读取当前项目的真实目录结构和启动命令，不能只靠这 3 个值安全推断。

## Inputs

始终围绕这 3 个值工作：

- `domain`: 对外域名，例如 `app.example.com`
- `port`: 后端服务监听端口，例如 `8001`
- `project_name`: 阿里云上的项目路径名，例如 `sample-app`

把 `project_name` 直接视为部署 slug，用它派生目录名、服务名和配置文件名，不做自动改写。

## Interaction

1. 先从用户消息、当前对话和项目配置中确定这 3 个值。
2. 缺什么只问什么，不要追问其他偏好。
3. 值齐全后，用一小段摘要说明采用的值并直接继续，不等待二次确认：
   - 域名
   - 端口
   - 项目名
4. 然后一次性输出完整配置。

除非用户明确缩小范围，否则默认输出完整服务器侧配置，而不是只给 Nginx。

## First-Run Local Server Config

如果当前上下文有明确的项目根目录，且 `deploy/aliyun/.deploy.local.sh` 不存在，拿到 `domain`、`port`、`project_name` 后还要初始化这份本机连接配置。

- 非敏感连接信息尚未提供时，一次询问服务器 IP/Host、独立发布账号、SSH 端口（默认 `22`）和认证方式。新环境仅使用 `key | agent`；`password` 仅用于显式标记的旧环境。
- 不要让用户在聊天中提供真实密码或私钥内容。
- 使用 `scripts/init_deploy_config.sh` 创建文件。密码认证由脚本隐藏输入；无法交互时先落完整字段并保持密码为空，提醒用户在本机补齐。
- 文件必须位于 `<project_root>/deploy/aliyun/.deploy.local.sh`，权限为 `600`。
- 自动将 `/deploy/aliyun/.deploy.local.sh` 加入项目根 `.gitignore`，并确认它未被 Git 跟踪。
- 文件已存在时只复用，不覆盖用户原配置。
- 如果用户只要求输出文本、没有项目目录，则继续输出 `.deploy.local.sh` 模板，不虚构已经写入文件。

初始化命令：

```bash
bash "${CODEX_HOME:-$HOME/.codex}/skills/aliyun-multi-app-deploy/scripts/init_deploy_config.sh" \
  "<project_root>" "<project_name>" \
  --domain "<domain>" --app-port "<port>" \
  --host "<server_ip>" --user "<ssh_user>" --port "22" --auth "<key|agent>"
```

## Derived Values

拿到 `project_name` 后，固定按下面的规则派生：

- `REMOTE_ROOT=/service/<project_name>`
- `REMOTE_CURRENT_DIR=/service/<project_name>/current`
- `REMOTE_RELEASES_DIR=/service/<project_name>/releases`
- `REMOTE_SHARED_DIR=/service/<project_name>/shared`
- `REMOTE_DATA_DIR=/service/<project_name>/data`
- `REMOTE_UPLOADS_DIR=/service/<project_name>/uploads`
- `REMOTE_LOG_DIR=/service/<project_name>/logs`
- `REMOTE_WEB_DIR=/service/<project_name>/web`
- `REMOTE_ADMIN_WEB_DIR=/service/<project_name>/admin-web`
- `REMOTE_ENV_DIR=/etc/<project_name>`
- `REMOTE_ENV_FILE=/etc/<project_name>/<project_name>.env`
- `REMOTE_SERVICE_NAME=<project_name>.service`
- `REMOTE_NGINX_SITES_DIR=/etc/nginx/projects.d`
- `REMOTE_NGINX_INCLUDE_CONF=/etc/nginx/conf.d/00-managed-projects.conf`
- `REMOTE_NGINX_CONF=/etc/nginx/projects.d/<project_name>.conf`
- `CERTBOT_WEBROOT=/var/www/certbot`
- `APP_PORT=<port>`

## Output Contract

最终回答固定顺序如下：

1. 配置摘要
2. Nginx 全局 include
3. Nginx HTTP-bootstrap 项目配置
4. Nginx HTTPS 最终项目配置
5. `api.env.example`
6. `systemd service`
7. `.deploy.local.sh` 变量块

要求：

- 三段 Nginx 配置必须分别是完整代码块，可直接复制粘贴，不要在代码块内夹杂解释。
- 所有 secrets 一律使用占位符，例如 `replace_me`、`cli_xxx`。
- `.deploy.local.sh` 必须包含 `PO_SSH_AUTH_METHOD`、`PO_SSH_PASSWORD`、`PO_SSH_KEY_FILE`，但文本输出不得包含真实密码。
- 不生成项目专属 `package_release.sh` 或 `deploy_release.sh`。
- `.deploy.local.sh` 必须包含 `PO_PROJECT_DOMAIN`、`PO_APP_PORT`、`PO_REMOTE_NGINX_SITES_DIR`、`PO_REMOTE_NGINX_INCLUDE_CONF`、`PO_CERTBOT_WEBROOT` 和 `PO_NGINX_SETUP_MODE=auto`。
- 在配置之后，用一句话提醒：`构建脚本需按当前项目结构单独维护。`

## Nginx Shape And Prerequisites

每个新项目使用 `/etc/nginx/projects.d/<project_name>.conf`，统一入口 `/etc/nginx/conf.d/00-managed-projects.conf` 只能包含：

```nginx
include /etc/nginx/projects.d/*.conf;
```

不要修改或迁移现有 `/etc/nginx/conf.d/*.conf` 项目。HTTP-bootstrap 固定监听 80，仅开放 `/.well-known/acme-challenge/`，其余请求返回 503。HTTPS 最终配置固定包含：

- 80 端口 ACME challenge 与 HTTPS 跳转
- `listen 443 ssl;`
- `server_name <domain>;`
- `ssl_certificate /etc/letsencrypt/live/<domain>/fullchain.pem;`
- `ssl_certificate_key /etc/letsencrypt/live/<domain>/privkey.pem;`
- `.env` 与隐藏文件拦截
- `/api/` 反代到 `http://127.0.0.1:<port>/`
- `/media/` 反代到 `http://127.0.0.1:<port>/media/`
- `/` 下的 `root /service/<project_name>/web;`
- `try_files $uri $uri/ /index.html;`

本 skill 不操作阿里云 DNS。执行证书初始化前，必须确认域名 A 记录已经指向服务器、安全组和防火墙已开放 80/443、服务器已有 Nginx、Certbot 和可由 `certbot show_account` 读取的账户。证书路径固定为 `/etc/letsencrypt/live/<domain>`。

## Scripted Rendering

如果本 skill 目录下存在 `scripts/render_configs.sh`，优先调用它生成配置，减少手写替换时的遗漏。

命令格式：

```bash
bash "${CODEX_HOME:-$HOME/.codex}/skills/aliyun-multi-app-deploy/scripts/render_configs.sh" "<domain>" "<port>" "<project_name>"
```

如果无法运行脚本，再按 [templates.md](./references/templates.md) 的模板手动替换。

## References

- 读取 [templates.md](./references/templates.md) 获取全部可粘贴模板
- 读取 [evals.json](./evals/evals.json) 获取推荐 smoke test 提示

## Guardrails

- 不输出真实密钥、证书内容或 `.env` 实值。
- 生成的 systemd `User` 和本机发布账号必须由管理员确认；不得默认以 root 运行应用或发布。
- 不在聊天、命令参数、日志、模板或 Git 中暴露真实 SSH 密码和私钥内容。
- 不改动用户的路径规则，除非用户明确要求偏离默认约定。
- 不把 `/srv/apps/...` 和 `/service/...` 混用；默认始终使用 `/service/<project_name>`。
- 不额外发明 PM2、Docker、Supervisor 或 CI/CD 方案，除非用户明确要求。
- 不声称已经操作 DNS、签发证书或 reload 服务器，除非确实执行并验证过。
