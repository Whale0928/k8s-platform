# 홈랩 OpenBao 운영

병합해도 설치되지 않는다. `apps/kustomization.yaml`과 `platform/kustomization.yaml`에서 제외했다.
[전용 Application](../../apps/openbao.yaml)을 등록한 뒤 수동으로 동기화해야 한다. 자동 동기화와 prune은 꺼져 있다.
Argo CD는 공식 차트 0.30.9(OpenBao 2.7.4)와 이 디렉터리의 인증서·네트워크 정책만 관리한다.
기존 Argo CD 로그인, BottleNote 배포와 시크릿은 그대로 둔다.

## 1. 비공개 설치

저장소 루트에서 시작한다. k3s에 스케줄 가능한 노드 3대, 노드별 여유 디스크 10Gi 이상,
`local-path`, cert-manager, NetworkPolicy 집행, Gateway API v1 BackendTLSPolicy 지원을 확인한다.
서로 다른 노드에 복제본을 하나씩 둔다. 노드 2대와 그 디스크를 동시에 잃으면 정족수를 잃는다.
영어 UI 0.2.0 이미지는 linux/amd64만 지원한다. amd64 노드 한 대에 UI 설정용 PVC 1Gi를 별도로 둔다.
local-path는 요청 용량을 강제하지 않으므로 실제 디스크 사용량을 감시한다.

```sh
kubectl apply -f apps/openbao.yaml
# Argo CD에서 openbao의 main 리비전과 차트 버전을 확인하고 한 번 Sync한다.
cd platform/openbao
kubectl -n openbao get certificate,pod,pvc,networkpolicy,httproute
```

인증서가 Ready이고 PVC 3개가 Bound인지 확인한다. 초기에는 Pod 3개 모두 Running이지만 Ready가 아니어야 한다.
외부 Route가 없고 다른 namespace에서 8200·8201로 연결되지 않는지 확인한다.
동일 namespace의 서버끼리만 연결을 허용한다. 노드와 Pod 생성·exec·port-forward 권한은 운영자만 가져야 한다.
이 조건이 맞지 않으면 초기화를 중단한다.

## 2. 초기화와 unseal

관리자 PC에서 OpenBao CLI 2.7.4를 쓴다. 저장소 밖에서 관리자만 접근하는 암호화 디렉터리를
`SAFE`로 지정한다. 터미널 녹화와 셸 추적을 끈다. 공개 CA 인증서만 복사한다.

```sh
umask 077
: "${SAFE:?보안 디렉터리를 지정하세요}"
kubectl -n openbao exec openbao-0 -- cat /openbao/tls/ca.crt > "$SAFE/ca.crt"
kubectl -n openbao port-forward pod/openbao-0 18200:8200
```

다른 터미널에 같은 `SAFE`를 지정한다. 기존 Bao/Vault 환경 변수가 없는 세션에서 실행한다.
서로 다른 보관자가 관리하는 PGP 공개키 파일 세 개와 초기 root 토큰용 공개키를 준비한다.
**새 클러스터의 0번 Pod에서만 한 번** 실행한다. 오류나 시간 초과가 나면 먼저 `bao status`로 초기화 여부를 확인한다.

```sh
umask 077
export BAO_ADDR=https://127.0.0.1:18200 BAO_CACERT="$SAFE/ca.crt"
bao status
bao operator init -key-shares=3 -key-threshold=2 \
  -pgp-keys="$SAFE/a.gpg,$SAFE/b.gpg,$SAFE/c.gpg" \
  -root-token-pgp-key="$SAFE/operator.gpg" -format=json > "$SAFE/init.json"
bao operator unseal
bao operator unseal
```

암호화된 조각은 각각 따로 보관한다. 서로 다른 조각 2개를 복호화해 숨김 프롬프트에 하나씩 입력한다.
0번이 active가 되면 1·2번은 `retry_join`으로 합류한다. 각 Pod에서 `bao status`로 Initialized를 확인하고
`kubectl -n openbao exec -it openbao-1 -- bao operator unseal`을 두 번 실행한다. 2번도 같은 순서로 푼다.
재시작한 Pod마다 다시 unseal한다. 초기화를 반복하지 않는다.

0번 포트 포워딩을 유지하고 Bash에서 `read -rs BAO_TOKEN; export BAO_TOKEN`으로 초기 root 토큰을 입력한다.
`bao operator raft list-peers`에서 voter 3개와 leader 1개를 확인한다. 아래 초기 설정은 처음 한 번 실행한다.
OpenBao 공간은 `bottlenote`, GitHub 조직은 `bottle-note`다. 기존 공간과 마운트는 재사용한다.
이전 설정으로 `bottle-note` 공간을 이미 만들었다면 여기서 멈춘다. 이름 변경과 데이터 이관은 별도로 판단한다.

```sh
bao namespace create bottlenote
bao secrets enable -namespace=bottlenote -path=kv kv-v2
bao policy write -namespace=bottlenote reader access/reader.hcl
bao policy write owner access/owner.hcl
```

## 3. GitHub 로그인 준비

제안 호스트 `openbao.dead-whale.org`를 기존 HTTPS 진입점에 연결한다. `main-gateway`의
`https-dead-whale` 리스너와 DNS-01 와일드카드 인증서를 확인한다. Envoy는 내부 CA로 OpenBao, Dex,
UI의 TLS 인증서를 검증한다. UI Pod의 HAProxy가 TLS를 종료하고 같은 Pod의 HTTP 3000으로 전달한다.
UI가 OpenBao에 보낼 때도 내부 CA로 `https://openbao.openbao.svc:8200`을 검증한다.
호스트 변경 시 values, Route, UI의 두 URL, Dex, 두 역할의 callback과 아래 issuer를 함께 변경한다.

1. 전용 GitHub OAuth App을 만든다. 홈페이지는 `https://openbao.dead-whale.org`, callback은
`https://openbao.dead-whale.org/dex/callback`이다. 조직의 OAuth App 승인과 `read:org` 허용 여부를 확인한다.
2. `$SAFE`에 줄바꿈 없이 파일 세 개를 준비한다. `github-id`, `github-secret`에는 각각 Client ID와 Client Secret을,
`oidc-secret`에는 별도로 생성한 32바이트 이상의 난수 문자열을 넣는다. 파일을 Git이나 로그에 남기지 않는다.
3. 아래 명령으로 전용 Dex 2.46.1 한 개와 `/dex` 경로만 연다. Dex 재시작 시 진행 중인 로그인은 다시 시작한다.
   Dex와 두 역할에는 영어 UI callback `https://openbao.dead-whale.org/ui2/api/auth/oidc/callback`과 기본 UI callback만 등록한다.

```sh
kubectl -n openbao create configmap openbao-trust --from-file=ca.crt="$SAFE/ca.crt"
kubectl -n openbao create secret generic openbao-login \
  --from-file=GITHUB_CLIENT_ID="$SAFE/github-id" \
  --from-file=GITHUB_CLIENT_SECRET="$SAFE/github-secret" \
  --from-file=OIDC_CLIENT_SECRET="$SAFE/oidc-secret"
kubectl apply -k login
kubectl -n openbao get httproute,backendtlspolicy -o yaml
curl -fsS https://openbao.dead-whale.org/dex/.well-known/openid-configuration
```

Route의 Accepted·ResolvedRefs와 TLS 정책의 Accepted가 True여야 한다. issuer는 아래 URL과 일치해야 한다.
OpenBao Pod에서도 이 공개 주소로 연결돼야 한다. GitHub [사용자 API](https://api.github.com/users/Whale0928)에서
Whale0928의 ID가 `75371249`인지 다시 확인한 뒤 두 namespace에 OIDC를 각각 설정한다.

```sh
(
  set -eu
  for ns in '' bottlenote; do
    bao auth enable -namespace="$ns" oidc
    bao write -namespace="$ns" auth/oidc/config \
      oidc_discovery_url=https://openbao.dead-whale.org/dex \
      oidc_client_id=openbao namespace_in_state=true \
      oidc_client_secret=- < "$SAFE/oidc-secret"
  done
  bao write -namespace=bottlenote auth/oidc/role/reader - < access/reader.json
  bao write auth/oidc/role/owner - < access/owner.json
)
```

## 4. 외부 공개와 권한 확인

세 Pod의 초기화·unseal, 정족수와 두 역할을 확인한 뒤에만 공개한다.

```sh
kubectl apply -f ui-storage.yaml
kubectl apply -k public
kubectl -n openbao get httproute,backendtlspolicy -o yaml
```

Route와 TLS 정책의 승인 상태를 확인한다. `/`는 `/ui2`로 이동하고 `/v1`, `/ui/`, `/dex`는 기존 경로를 유지한다.
[영어 UI](https://openbao.dead-whale.org/ui2)에서 **Choose a namespace…**를 누르고 **OIDC / JWT**를 선택한다.
Mount path는 `oidc`다. 각 계정은 별도 브라우저 프로필에서 검증한다.

| 계정 | Namespace | Role | Dex 선택 | 확인할 결과 |
|---|---|---|---|---|
| 팀이 없는 조직 정회원 | `bottlenote` | `reader` | GitHub (bottle-note) | Secrets에서 기존 kv 목록과 Show values 조회 성공 |
| 비회원 | `bottlenote` | `reader` | GitHub (bottle-note) | 회원 확인 실패, 세션 발급 거부 |
| Whale0928 | 빈칸 | `owner` | GitHub (owner) | 전체 공간 접근 허용 |

[Dex GitHub 커넥터](https://github.com/dexidp/dex/blob/v2.46.1/connector/github/github.go#L430-L463)는 `orgs`에 지정한 조직의
회원 확인 API가 204를 반환해야 통과시킨다. 팀이 없으면 `groups`가 비어도 된다. 조직 제한 커넥터의 ID를
조직명에 연결하고 `reader`가 `federated_claims.connector_id=bottle-note`를 검사한다. 이 커넥터에는 다른 조직을 추가하지 않는다.
`owner`는 별도 커넥터 `github`와 숫자 ID `75371249`를 모두 검사한다.

일반 사용자의 쓰기·삭제, 타 공간 값·목록 조회, 역할 사칭과 커넥터 교차 선택은 거부돼야 한다.
비회원이나 조직 승인 누락 시 Dex가 500을 표시할 수 있다. 세션 발급 여부를 확인한다.
격리 환경에서 거부 검사를 하고 운영 데이터는 바꾸지 않는다. 예상과 다르면 `kubectl delete -k public`으로 닫는다.
검증이 끝나면 초기 root 세션에서 `bao token revoke -self` 후 `unset BAO_TOKEN`을 실행한다.

[UI 0.2.0](https://github.com/hasdfa/openbao-ui/tree/v0.2.0/app/api/auth/oidc)은 state별 쿠키로 nonce와 mount, namespace를 연결한다.
로그인 후 같은 프로필의 탭은 HttpOnly 세션 쿠키 하나를 공유한다. `bao_ns`는 화면 선택값이며 로그아웃 후에도 남는다.
계정 전환 전 로그아웃하고 기존 탭을 닫는다. 로그아웃은 쿠키만 지운다. 탈퇴 후에도 발급된 토큰은 최대 15분간 유효하다.
reader의 갱신 요청은 거부된다. 즉시 차단하려면 관리자가 기존 토큰을 폐기한다.

UI는 `managed`와 `hardened`로 실행한다. 기존 KV 마운트와 폴더가 환경과 프로젝트로 표시된다.
조회에 새 환경이나 프로젝트를 만들 필요가 없다. 관리 버튼이 보여도 권한은 OpenBao가 검사한다.
UI 설정과 표시 이름은 별도 SQLite PVC에 저장한다. Raft 스냅샷에는 포함되지 않으므로 UI를 중지한 뒤 따로 백업한다.

## 5. 백업·복구와 중지

- 정기 백업과 변경 전 백업에는 `owner` 세션의 토큰을 사용한다. 2절처럼 포트 포워딩과 숨김 입력으로 CLI를 준비하고 `bao operator raft snapshot save "$SAFE/$(date +%Y%m%d%H%M%S).snap"`을 실행한다. 스냅샷은 별도 암호화 저장소로 옮기고 원래 unseal 조각과 분리한다. Dex 앱 정보와 OIDC 비밀값도 별도로 보관한다.
- 복구는 외부 경로가 없는 격리 환경에서 먼저 시험한다. 대상의 최신 상태를 백업한다. 같은 봉인 키라면 `bao operator raft snapshot restore "$SAFE/backup.snap"`을 사용한다. 새 클러스터는 빈 단일 노드에서 임시 초기화·unseal 후 원본 조각과 백업을 확인한 경우에만 `restore -force`를 사용한다. 복구 시점 이후의 변경은 사라진다. 원본 조각으로 다시 unseal하고 빈 후속 노드를 합류시킨다. 정족수, 키, 로그인과 거부 검사를 다시 확인한다.
- 내부 인증서 만료를 감시한다. 갱신된 파일이 마운트되면 OpenBao 프로세스에 SIGHUP을 보내고 Dex와 UI Deployment를 재시작한다. CA 교체 전에는 신구 CA를 `openbao-trust`와 클라이언트가 함께 신뢰하도록 준비하고 인증서를 재발급한다.
- 중지할 때는 최신 백업을 확인한 뒤 `kubectl delete -k public`, `kubectl delete -k login` 순서로 닫는다. 포트 포워딩으로 접근 가능한 상태에서 필요하면 토큰을 폐기한다. 수동 Sync를 멈추고 `kubectl -n openbao scale statefulset/openbao --replicas=0`을 실행한다. PVC 3개가 Bound인지 확인한다. **namespace, PVC, PV와 인증서·Secret은 삭제하지 않는다.** local-path는 PVC를 삭제하면 데이터를 지운다. 재개 시 복제본을 3개로 복원하고 unseal·정족수 확인 후 로그인과 공개 경로를 차례로 복원한다.

[공식 차트](https://openbao.org/docs/platform/k8s/helm/) · [Raft](https://openbao.org/docs/configuration/storage/raft/) · [namespace](https://openbao.org/docs/concepts/namespaces/) · [OIDC 역할](https://openbao.org/docs/api/auth/jwt/) · [Dex 클레임](https://dexidp.io/docs/configuration/custom-scopes-claims-clients/) · [스냅샷](https://openbao.org/docs/commands/operator/raft/)
