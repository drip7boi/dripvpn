# AWS EC2 节点部署建议

本仓库的 Docker Reality 方案适合在单台 EC2 上运行一个或少量节点。`shell/aws_node.sh` 只做主机预检、依赖安装和独立的 sysctl 调优，不调用 AWS API，也不会自动修改 Security Group。

## 1. 先配置 AWS Security Group

- SSH `22/tcp` 只允许你的固定公网 IP/CIDR。
- 按实际协议放行节点端口：Reality Vision/XHTTP 通常是 TCP；Hysteria2/TUIC 需要 UDP。
- 只有申请证书时才放行 `80/tcp`，并在证书签发后按需收紧。
- 不要把 Docker API、订阅端口或管理端口对 `0.0.0.0/0` 开放。
- 如果使用 IPv6，另行配置 IPv6 入站规则；否则在客户端配置中优先使用 IPv4。

AWS 安全组是有状态防火墙，但它不会替代实例内的 UFW/firewalld。两层都要确认，且只开放实际使用的端口。

## 2. 主机预检与调优

支持 Ubuntu/Debian、Amazon Linux 2023 以及常见 RHEL 系发行版，x86_64 与 aarch64 均可检查：

```bash
git clone --depth=1 https://github.com/drip7boi/dripvpn.git /opt/dripvpn
cd /opt/dripvpn
chmod 700 shell/aws_node.sh

# 先只检查，不改主机
bash shell/aws_node.sh --check --node-port 443 --node-protocol tcp

# 安装依赖、安装并启动 Docker、应用 AWS sysctl 调优
bash shell/aws_node.sh --all --node-port 443 --node-protocol tcp
```

调优只写入 `/etc/sysctl.d/99-v2ray-agent-aws.conf`，包含队列调度、连接队列、同步 Cookie 和本地端口范围；内核没有 BBR 时会跳过 BBR，不强行加载模块。需要回滚时，移除该文件后重新执行 `sysctl --system` 即可。

## 3. 生成并启动 Docker Reality 节点

建议先生成配置，再启动容器；不要在命令行传入私钥，避免进入 shell 历史和进程列表：

```bash
# <SNI_DOMAIN> 替换为你确认可用的 Reality 目标域名
bash shell/docker_reality.sh \
  --skip-self-install \
  --non-interactive \
  --install-mode vision \
  --port 443 \
  --server-name <SNI_DOMAIN>
```

脚本会在 `/etc/v2ray-agent/docker/` 保存权限为 `600` 的配置和客户端摘要，并使用固定的 Xray 镜像标签。需要显式刷新已缓存镜像时：

```bash
V2RAY_AGENT_REFRESH_IMAGES=1 bash shell/docker_reality.sh --skip-self-install --start-only
```

如需使用 XHTTP，可改为 `--install-mode xhttp --xhttp-port 443 --xhttp-path <随机路径>`；若同时部署 Vision 与 XHTTP，使用 `--install-mode all` 并给两个协议提供不同端口。

## 4. 运行检查

```bash
docker ps --filter name=v2ray-agent-docker
docker logs --tail=100 v2ray-agent-docker
ss -lntup
```

Docker Reality 容器已加入 no-new-privileges、能力裁剪、进程数限制、文件描述符上限和日志轮转；这些限制只作用于该容器，不会改动其他 Docker 服务。

订阅功能仍是明文 HTTP，默认只在用户主动进入管理菜单查看订阅时生成。若要启用订阅，请单独评估 TLS、访问控制和 Security Group，切勿直接把订阅端口公开到公网。

## 5. 费用与稳定性边界

- 给实例绑定 Elastic IP，避免重启后节点地址变化；DNS 记录使用实际 EIP。
- 观察 CloudWatch 的 CPU、网络流量和磁盘空间；节点流量可能很快触发 AWS 费用。
- 不要在没有确认实例规格、系统、架构和带宽上限前承诺吞吐量。Graviton/aarch64 需要确认所选镜像和客户端都支持。

