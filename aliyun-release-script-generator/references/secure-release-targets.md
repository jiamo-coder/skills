# 项目化 SSH 发布目标

在每个项目选择一份本机私有目标文件，用 `PO_DEPLOY_ENV_FILE=/absolute/path/to/production.local.sh` 或预览文件明确选择。Agent 在发布摘要中写出环境、主机、账号、目录、服务、发布入口和发布范围，再把六项目标参数传给 `manage_git_release_commit.mjs approve`；生成的审批文件为本机私有文件。不要把目标环境作为脚本的隐式默认值。参考 [脱敏配置](deploy-target.example.sh)。

新目标只支持 `key` 或明确选定公钥的 `agent`。管理员经可信渠道提供主机 Ed25519 公钥和 SHA-256 指纹，操作者将其写入私有目标文件；首次连接与轮换都不能从连接失败提示、`ssh-keyscan` 或 `accept-new` 自行采信。`ssh_transport.sh` 先比较配置中的公钥与指纹，再使用专用 `known_hosts`、`StrictHostKeyChecking=yes`、禁用密码回退。旧口令目标必须同时写 `PO_SSH_AUTH_METHOD=password` 和 `PO_LEGACY_PASSWORD_AUTH=1`；不能由密钥失败自动回退。

## 管理员维护的发布入口

普通发布账号不得改写 `PO_REMOTE_RELEASE_ENTRY`、其父目录、sudoers、systemd 单元或运行时环境文件。管理员在服务器上安装 root 持有、组/其他不可写的固定入口，并以最小 sudoers 规则只授权该入口。入口必须自己把项目、账号、环境、根目录、服务和发布范围与管理员持有的 allowlist 比较，不相信上传包内的脚本、命令或任意路径参数；拒绝越权。`preflight <project> <scope> <root> <service>` 必须只读验证目标目录、文件替换与服务操作权限。未通过时在上传前拒绝。

`install_release_access.sh` 只处理最后的 sudoers 授权：管理员先审核入口实现、所属项目和 allowlist，再运行 `--render` 看规则；安装到服务器的可信 root 管理目录后，以 root 运行 `--install`。它会拒绝缺失或可被发布账号改写的入口及父目录，拒绝覆盖已有不同规则；重跑相同授权是幂等的。规则只有 `<release_user> ALL=(root) NOPASSWD: <fixed_entry>`，但 sudoers 不负责校验参数，**入口自身必须严格拒绝非 allowlist 参数**。完成后，用发布账号运行固定入口的 `preflight`，确认 `sudo -n` 无密码提示，再尝试隔离环境发布/健康检查/回退。不要为了省去密码而授权 `bash`、`sh`、`env` 或临时上传路径。

旧脚本迁移顺序：识别全部正式发布、预览、静态文件、备份拉取和回退入口；保持现有范围门禁；把每次生成并提权运行的脚本改为非特权制品或由固定入口内的已审核逻辑处理；统一改用按环境固定的密钥和主机指纹；完成一次性管理员入口及 sudoers 安装；最后在隔离环境验证上传、切换、健康失败回退。未完成固定入口和 allowlist 时只能预览授权规则，不可声称已经实现生产一键发布。

应用入口调用形态为 `deploy <project> <web|backend|data> <root> <service> <artifact> <sha256> <env-file> <service-file> <tag> <domain>`。入口验证 SHA-256、允许的目标和输入后，按原项目的备份/迁移/健康/回退策略操作；成功时只输出 `PO_RELEASE_OK:<tag>:<sha256>:healthy:rollback-not-needed`。失败时必须回退并给出可核对状态；不允许执行上传的 `.sh` 文件，也不允许给发布账号泛化的 `sudo bash`/`sudo env`。数据库迁移的回退仍以项目的兼容方案为准，不能自动用旧库覆盖在线数据。

文件入口调用形态为 `deploy-static <project> <target-dir> <stage-dir> <apk-name> <apk-sha256> <manifest-name> <manifest-sha256> <release-id>`，须只允许核准的两个上传文件及目录：先校验两份哈希，保留旧 APK 与旧清单，原子替换 APK，最后原子替换清单，验证下载入口。若业务另需带版本号的 APK 副本，只能由管理员入口按经校验的清单元数据推导固定文件名并复制，不能接受客户端任意第三个路径。成功输出 `PO_STATIC_OK:<release-id>:<apk-sha256>:<manifest-sha256>:healthy`。`rollback-static <project> <target-dir> <release-id>` 必须恢复旧下载入口，验证后输出 `PO_STATIC_ROLLBACK_OK:<release-id>`。客户端上传的文件和脚本一律不能作为 root 可执行内容。

静态发布由 Agent 根据本次授权先写本机 `deploy/aliyun/.static-release-approval.local.json`，权限 `600`，24 小时有效。字段为 `schemaVersion:1`、`confirmed:true`、`action:deploy|rollback`、`releaseId`、`target:{env,host,user,port,root,entry,auth,keyRef,hostFingerprint}`、`apkName`、`manifestName`、`apkSha256`、`manifestSha256`、`approvedAt`（ISO 时间）；回退时两个哈希为空字符串。脚本先比对目标、文件名和实际文件哈希，缺失或变化时连接前停止。APK-only 不套用应用的 `web/backend/data` 审批；仍需展示目标与拟替换文件，不自动扩大生产授权。

## 项目兼容复核

- 检查正式发布、预览、备份拉取和回退是否统一使用指定密钥及可信主机身份；仅改 SSH 的 `-i` 参数不能解决权限隔离。
- 若旧项目把上传内容通过 `sudo bash -s` 或临时脚本执行，先由管理员提供固定入口，再迁移调用方；不公开各业务项目的账号、路径或审计结果。
- APK/清单独立发布只替换核准文件，清单最后生效，不顺带重启应用或操作数据库。保留项目未提交的定制修改，禁止用通用生成器直接覆盖。

这些项目不得直接用通用生成器覆盖现有定制脚本。管理员入口、可信主机身份、项目账户和允许目录未确认前，只能完成只读分析与本机测试，不得上传或生产发布。

## 首次成功发布后的飞书登记

公司登记文档是项目级可选配置，不应在共享 Skill 中写死个人文档地址。只有生产发布获得独立授权、服务器侧成功回执，且项目注册表明确配置登记目的地时，才按项目权限更新，并读回核对。文档不得含任何凭据；staging 发布不改生产条目。登记失败不应伪装为发布失败或成功，而应作为独立待补阶段记录。

## 本机隔离验证回执（2026-11-25）

- `bash -n` 检查生成器、全部 Shell 模板和测试脚本：通过。
- `test_git_release_confirmation.sh`：旧审批目标拒绝在上传前继续；目标和密钥引用不一致拒绝；失败不推进版本和 tag。
- `test_configure_nginx_site.sh`：已有 Nginx/Certbot 状态矩阵通过。
- `test_sqlite_release_scope.sh`：SQLite 备份、拉取校验、三类范围及回退桩通过。
- `test_ssh_release_targets.sh`：固定主机指纹、指定密钥、登录、权限拒绝、APK/清单顺序、静态回退和证据文件通过。
- 未连接真实 ECS；未验证管理员入口的实际 allowlist/sudoers、真实域名健康检查或飞书写入。以上回执不能替代各项目的隔离环境验收。
