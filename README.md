# k8s-platform

Personal Kubernetes platform infrastructure for all projects.

## Cluster Architecture

```text
K3s Cluster v1.36.6+k3s1 (Tailscale VPN, flannel vxlan)
├── Control plane / etcd (Oracle Cloud, arm64, 2 vCPU / 12GiB)
│   ├── instance-node-1   # 공개 진입점 (edge-haproxy)
│   ├── instance-node-2   # 공개 진입점 (edge-haproxy)
│   ├── instance-node-3
│   └── instance-node-4
└── Workers (Proxmox Homelab, amd64)
    ├── pve-pod-1         # 4 vCPU / 12GiB, SeaweedFS 500GiB 전용 디스크
    └── pve-pod-2         # 16 vCPU / 24GiB, Postgres · ClickHouse
```

etcd voter가 4대이므로 quorum은 3이다. 서버 두 대를 동시에 중지하지 않는다.

## Components

| Component          | Version      | Purpose                                         | Node                                        |
|--------------------|--------------|-------------------------------------------------|---------------------------------------------|
| ArgoCD             | v3.5.7       | GitOps 배포 자동화 + Discord 알림               | arm64 (repo-server, redis는 pve-pod-1)      |
| HAProxy            | 3.2.21       | 원본 IP 보존용 TCP ingress (80/443/5432)        | instance-node-1, instance-node-2            |
| Envoy Gateway      | v1.9.3       | Gateway API 기반 TLS 종료와 라우팅              | arm64                                       |
| Cert-Manager       | v1.21.3      | SSL 인증서 자동 관리 (DNS-01)                   | -                                           |
| External-Secrets   | v1.1.0       | 1Password 시크릿 동기화                         | 1Password Connect는 amd64                   |
| Image Updater      | v1.0.2       | 컨테이너 이미지 자동 업데이트                   | amd64                                       |
| Container-Registry | Zot v2.1.11  | OCI 컨테이너 레지스트리                         | pve-pod-1                                   |
| SeaweedFS          | 4.45         | 공용 S3 스토리지와 Admin UI                     | pve-pod-1 (500GiB 전용 디스크)              |
| PostgreSQL         | 18.6         | 공용 PostgreSQL                                 | pve-pod-2 (50GiB local PV)                  |
| ClickHouse         | 26.7.3.19    | 공용 ClickHouse, SeaweedFS를 S3 디스크로 연결   | pve-pod-2 (100GiB local PV)                 |
| Warpgate           | 0.28.2       | 중앙 bastion (웹 UI, PostgreSQL 접근 관제)      | pve-pod-2                                   |
| microsocks         | v1.0.5       | 노드별 고정 출구 SOCKS5 프록시                  | 전 노드 (Tailscale IP:1080)                 |
| Redis Operator     | v0.24.0      | Redis Replication/Cluster/Sentinel 관리         | arm64/amd64 (멀티아치)                      |
| CoreDNS            | 1.12.3       | 클러스터 DNS 설정                               | -                                           |
| Access             | -            | 읽기 전용 ServiceAccount (`agent-access/hermes`) | -                                           |
| Monitoring         | -            | 통합 모니터링 (LGTM Stack)                      | 비활성화                                    |

### Redis Operator 참고사항

- **Opstree redis-operator v0.24.0** 기반, CRD: `RedisReplication`, `RedisCluster`, `RedisSentinel`
- bottlenote-development에 `RedisReplication` (master 1 + replica 2)과 Sentinel 3개를 배포했다.
- bottlenote-production에는 `RedisReplication` (master 1 + replica 2)만 배포했다.
- 2026.11.17 점검에서 Sentinel 3곳의 `CKQUORUM`과 Redis 복제 링크가 정상임을 확인했다. 실제 master 장애와 자동 승격 시나리오는 시험하지 않았다.

## Structure

```
k8s-platform/
├── apps/                    # ArgoCD Applications
│   ├── argocd.yaml         # ArgoCD 자체 관리
│   └── platform.yaml       # 플랫폼 인프라 통합
├── argocd/                  # ArgoCD 설정 (OAuth, RBAC, Notifications, AppProject)
├── docs/                    # 운영 기록과 ADR
└── platform/                # 플랫폼 인프라
    ├── access/             # 읽기 전용 ClusterRole과 ServiceAccount
    ├── cert-manager/       # SSL 인증서 (DNS-01 ClusterIssuer)
    ├── clickhouse/         # 공용 ClickHouse
    ├── container-registry/ # Zot OCI Registry
    ├── coredns/            # CoreDNS 설정
    ├── external-secrets/   # External Secrets, 1Password Connect
    ├── gateway/            # HAProxy, Envoy Gateway (리스너, 인증서, 패치)
    ├── image-manager/      # ArgoCD Image Updater
    ├── microsocks/         # 노드별 SOCKS5 egress 프록시
    ├── monitoring/         # LGTM Stack (비활성화)
    ├── postgres/           # 공용 PostgreSQL
    ├── redis-operator/     # Redis Operator (Opstree v0.24.0)
    ├── seaweedfs/          # 공용 S3 스토리지와 Admin UI
    ├── storage/            # local-disk StorageClass와 SeaweedFS PV
    └── warpgate/           # 중앙 bastion
```

## Traffic Flow

```
Client -> DNS -> Public IP (instance-node-1, instance-node-2)
  -> HAProxy (hostNetwork, TCP passthrough + PROXY Protocol v2, IP 차단 목록)
    ├── 80 -> Envoy Gateway -> 같은 주소의 HTTPS로 308 리다이렉트
    ├── 443 -> Envoy Gateway (ClusterIP, TLS termination)
    │     -> HTTPRoute matching
    │       -> Backend Service (ClusterIP)
    ├── 443 (SNI warpgate.dead-whale.org) -> Warpgate 웹 UI
    └── 5432 -> Warpgate PostgreSQL (소스 IP별 연결 빈도 제한)
```

80 포트 리스너는 `envoy-gateway-system`의 리다이렉트 route만 받는다. 애플리케이션 HTTPRoute는 HTTPS 리스너에만 붙는다.

상세 설정은 [Gateway 구성](platform/gateway/README.md)과 [Warpgate 구성](platform/warpgate/README.md)을 참고한다.

## Gateway Listeners & Certificates

모든 인증서는 `letsencrypt-dns` ClusterIssuer가 DNS-01로 발급한다.

| Listener | Hostname | Certificate | DNS Provider |
|----------|----------|-------------|--------------|
| https-bottle-note | 지정 없음 (bottle-note.com, *.bottle-note.com) | wildcard-bottle-note-tls | Route53 |
| https-bottle-note-dev | *.development.bottle-note.com | wildcard-dev-bottle-note-tls | Route53 |
| https-cheese-lake | *.cheese-lake.com | wildcard-cheese-lake-tls | Cloudflare |
| https-dead-whale | *.dead-whale.org | wildcard-dead-whale-tls | Cloudflare |
| https-kr-filter | *.kr-filter.com | wildcard-kr-filter-tls | Cloudflare |
| https-profanity-kr-filter | *.profanity.kr-filter.com | wildcard-profanity-kr-filter-tls | Cloudflare |

`https-bottle-note` 리스너는 HTTP/2 connection coalescing에서 발생하는 404를 피하려고 hostname을 생략했다. `warpgate.dead-whale.org`는 Gateway를 거치지 않고 별도 인증서 `warpgate-tls`를 사용한다.

## Managed Services

| Service | Domain | Namespace |
|---------|--------|-----------|
| Bottlenote Frontend (prod) | bottle-note.com | bottlenote-production |
| Bottlenote Admin Dashboard (prod) | admin.bottle-note.com | bottlenote-production |
| Bottlenote Frontend (dev) | development.bottle-note.com | bottlenote-development |
| Bottlenote Admin Dashboard (dev) | admin.development.bottle-note.com | bottlenote-development |
| Bottlenote API Docs (dev 스펙) | docs.bottle-note.com | bottlenote-development |
| Profanity Filter API | api.profanity.kr-filter.com, api.kr-filter.com | profanity-production |
| Profanity Filter Developers UI | developers.kr-filter.com | profanity-production |
| Cheese Lake Admin UI | lab.cheese-lake.com | cheese-lake-development |
| Cheese Lake Recap UI | recap.cheese-lake.com | cheese-lake-development |
| Docker Registry | docker-registry.bottle-note.com, docker-registry.dead-whale.org | container-registry |
| SeaweedFS Admin UI | seaweed.dead-whale.org | seaweedfs |
| Warpgate | warpgate.dead-whale.org (443, 5432) | warpgate |

## ArgoCD Applications

| Application | Project | Source | Destination |
|-------------|---------|--------|-------------|
| argocd-config | default | 이 저장소 `argocd/` | argocd |
| platform | default | 이 저장소 `platform/` | 구성 요소별 네임스페이스 |
| bottlenote-argocd-config | bottlenote | bottle-note/environment-variables `deploy/argocd/bottlenote` | bottlenote |
| bottlenote-development | bottlenote | bottle-note/environment-variables `deploy/overlays/development` | bottlenote-development |
| bottlenote-production | bottlenote | bottle-note/environment-variables `deploy/overlays/production` | bottlenote-production |
| profanity-filter | profanity | Whale0928/profanity-filter-api `deploy/overlays/production` | profanity-production |
| cheese-lake | cheese-lake | Whale0928/deploy.cheese-lake `base` | cheese-lake-development |

## Storage

| StorageClass | Provisioner | Reclaim | 용도 |
|--------------|-------------|---------|------|
| local-path (default) | rancher.io/local-path | Delete | Redis, Warpgate 등 소용량 볼륨 |
| local-disk | no-provisioner | Retain | SeaweedFS 500GiB, ClickHouse 100GiB, PostgreSQL 50GiB |

`local-disk` PV는 노드의 전용 디스크나 경로에 고정된다. 디스크 구성은 [공용 스토리지 디스크](platform/storage/README.md)를 참고한다.

## Secrets

- 저장소에 두는 시크릿은 SOPS로 암호화하고(`*.sops.yaml`) ArgoCD repo-server의 KSOPS가 복호화한다.
- 런타임 시크릿은 External Secrets가 1Password Connect에서 읽어 동기화한다.

## Node Workload Distribution

### arm64 nodes (Oracle Cloud)

- HAProxy (instance-node-1, instance-node-2의 외부 진입점)
- Envoy Gateway
- ArgoCD 핵심 컴포넌트 (server, controller, dex, notifications)
- BottleNote, Profanity Filter 애플리케이션 대부분

### amd64 nodes (Proxmox Homelab)

- ArgoCD repo-server, redis, Image Updater
- 1Password Connect
- Zot Container Registry
- SeaweedFS, PostgreSQL, ClickHouse
- Warpgate
- Cheese Lake 애플리케이션

## Usage

Deploy via ArgoCD:

```bash
kubectl apply -k apps/
```

[홈랩 OpenBao](platform/openbao/README.md)는 위 명령에서 제외했다. 전용 Application을 수동으로 등록하고 초기화를 마친 뒤 외부 경로를 연다.

## New Node Setup (Homelab)

Tailscale VPN 환경에서 새 노드 추가 시 설정한다. 아래 예시는 설정 파일이 없는 신규 노드 전용이다. 기존 노드에서는 `config.yaml`을 덮어쓰거나 netfilter 모드를 일괄 변경하지 않는다. pve-pod-1처럼 인터페이스에서 IPv4·IPv6를 자동 선택하는 노드에 IPv4 전용 `node-ip`를 추가하지 않는다.

[K3s 업그레이드 경로와 네트워크 보존 사항](<docs/2026.11.17 K3s 업그레이드 기록.md>)을 확인한다. 신규 agent 설치 버전은 `v1.36.6+k3s1`로 고정한다.

```bash
# 1. config.yaml 생성
sudo mkdir -p /etc/rancher/k3s
echo "flannel-iface: tailscale0" | sudo tee /etc/rancher/k3s/config.yaml

# 2. Tailscale netfilter 설정
sudo tailscale set --netfilter-mode=nodivert

# 3. k3s-agent 설치 (Tailscale IP 사용)
curl -sfL https://get.k3s.io | K3S_URL=https://<server>:6443 K3S_TOKEN=<token> \
  INSTALL_K3S_VERSION="v1.36.6+k3s1" INSTALL_K3S_EXEC="agent --node-ip=<tailscale-ip>" sh -
```

## Docs

- [K3s 업그레이드 기록](<docs/2026.11.17 K3s 업그레이드 기록.md>)
- [BottleNote 배포 운영 가이드](<docs/BottleNote 배포 운영 가이드.md>)
- [Warpgate 접근 기록 관리](<docs/2026.09.30 Warpgate 접근 기록 관리.md>)
- [Warpgate 접근 차단 재검토](<docs/2026.10.28 Warpgate 접근 차단 재검토.md>)
- [Architecture Decision Records](docs/adr/README.md)

## Managed Projects

- [bottle-note](https://github.com/bottle-note/environment-variables)
- [profanity-filter](https://github.com/Whale0928/profanity-filter-api)
- [cheese-lake](https://github.com/Whale0928/deploy.cheese-lake)
