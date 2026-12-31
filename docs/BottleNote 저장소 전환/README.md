# BottleNote 배포 저장소 전환

필수·금지·권장 조건은 RFC 2119와 RFC 8174를 따른다. 전환 중에도 각 Application은 `spec.source` 하나만 사용한다. 배포 선언과 SOPS 생성 규칙은 함께 이동한다. 기존 저장소는 원복을 위해 읽기 전용으로 유지한다.

## 병합 전과 병합 직후

병합 전에 두 자식 Application에 `bottlenote.io/gitops-write` 라벨이 없는지 확인한다. 기존 이미지 발행과 승격, 직접 기록, 수동 실행, 예약 실행과 이전 버전의 재시도를 동결한다. 다른 변경의 병합이 개발 이미지 발행을 시작할 수도 있다. 실행 중이거나 대기 중인 작업을 확인한다.

병합 뒤 두 관리 앱이 각각 동기화한다. 순서가 보장되지 않으므로 두 앱이 모두 대상 리비전을 반영할 때까지 상위 앱을 전환하지 않는다.

- [argocd-config](../../apps/argocd.yaml)가 [AppProject](../../argocd/bottlenote-appproject.yaml)에 `https://github.com/bottle-note/deploy`를 추가한다. 기존 저장소 허용은 유지한다. 새 저장소 읽기 인증과 `main` 쓰기 권한, 브랜치 규칙은 따로 확인한다.
- [platform](../../apps/platform.yaml)이 [개발](../../platform/image-manager/50-bottlenote-development-imageupdater.yaml)과 [운영](../../platform/image-manager/51-bottlenote-production-imageupdater.yaml) ImageUpdater의 기록 대상을 각각 `deploy/main`의 `deploy/overlays/<환경>/kustomization.yaml`로 바꾼다. `writeBackTarget`의 슬래시는 저장소 루트를 뜻한다. 각 환경에서 앱 이름과 라벨이 모두 일치해야 갱신한다. 두 환경의 이미지 목록, 태그 정책과 공용 컨트롤러는 유지한다.

**각 Updater가 새 선언으로 앱을 다시 조회할 때부터** 라벨이 없는 앱은 새 갱신 대상에서 빠진다. 병합 시점이나 첫 번째 관리 앱의 동기화 시점에 두 작업이 모두 멈췄다고 판단하지 않는다. 이미 시작한 작업은 이전 설정으로 기록할 수 있다. 양쪽 Updater의 실제 설정과 재조회 결과를 확인하고 이전 작업의 종료, 재시도 유무, 두 저장소의 마지막 기록을 대조한다. 조회 주기가 지났다는 사실만으로 판단하지 않는다. 늦은 쓰기가 있으면 중단하고 정상 이미지와 새 overlay를 다시 맞춘다.

## 상위 앱이 읽는 경로와 재개 순서

기존 상위 앱 하나의 `spec.source`를 등록 담당자가 단계별로 갱신한다. 등록 파일은 상위 앱이 읽는 디렉터리 밖에 둔다. 자식 앱을 직접 수정하면 상위 앱의 자동 복구가 이전 선언으로 되돌릴 수 있다. 각 단계에서 같은 두 자식 선언과 알림 리소스를 한 번씩만 생성한다. 기존 앱을 삭제하거나 같은 리소스를 관리하는 앱을 추가하지 않는다.

표의 기존 저장소는 `bottle-note/environment-variables`, 새 저장소는 `bottle-note/deploy`다. 모두 `main`을 읽는다. 라벨 열은 자식 Application의 `metadata.labels["bottlenote.io/gitops-write"]` 값이다. ‘없음’은 키를 생략한다는 뜻이다.

| 검사 단계 | 상위 저장소와 경로 | 개발 소스 / 라벨 | 운영 소스 / 라벨 |
|---|---|---|---|
| `original` | 기존 `deploy/argocd/bottlenote` | 기존 / 없음 | 기존 / 없음 |
| `argocd` | 새 `deploy/transition/argocd` | 기존 / 없음 | 기존 / 없음 |
| `development` | 새 `deploy/transition/development` | 새 / 없음 | 기존 / 없음 |
| `developmentActive` | 새 `deploy/transition/developmentActive` | 새 / development | 기존 / 없음 |
| `production` | 새 `deploy/transition/production` | 새 / development | 새 / 없음 |
| `final` | 새 `deploy/argocd/bottlenote` | 새 / development | 새 / production |

1. 각 단계의 후보 선언을 먼저 검사한다. 기존 리소스의 종류·이름·namespace, 소유자, 앱 UID와 추적 관계를 보존한다. SOPS 생성 결과와 알림을 별도로 대조한다. 누락, 중복, 환경 혼입, 예상 밖 삭제나 인증 실패가 있으면 멈춘다. Secret의 `/data`를 비교에서 제외한다면 Synced만으로 값의 일치를 판단할 수 없다.
2. `argocd`에서 두 자식이 기존 저장소를 계속 읽고 두 Updater가 멈춘 상태인지 확인한다. `development`에서 개발 앱만 새 저장소로 전환한다. 소스 리비전, Synced와 Healthy, 실행 이미지, Ready 수, 서비스 응답을 확인한다.
3. 재개 조건을 확인한 뒤 `developmentActive`에서 개발만 재개한다. 승인된 변경으로 새 저장소의 개발 파일 한 곳에만 기록되고 실제 서비스에 반영되는지 확인한다. 기존 경로와 운영 파일에는 같은 변경이 없어야 한다.
4. 개발을 `development`로 돌려 기록을 멈춘 뒤 `argocd`로 복구한다. 실제 정상 응답까지 걸린 시간을 기록한다. 장애 허용 시간 안에 복구할 여유가 없거나 실제 복구를 확인하지 못하면 운영으로 넘어가지 않는다. 개발 전환과 재개를 다시 검증한다.
5. `production`에서 개발은 유지하고 운영 소스만 전환한다. 같은 검증을 마친 뒤 `final`에서 운영을 재개한다. 세 앱이 모두 새 저장소 하나만 읽고 두 Updater와 직접 기록 작업이 각 환경의 새 경로만 사용하는지 확인한다.

## 적용 전 검사

[verify.jq](verify.jq)는 상위 등록 선언 한 개, 자식 Application 두 개와 ImageUpdater 두 개를 검사한다. 비밀을 제외한 다섯 객체를 각각 JSON으로 표준 입력에 전달한다. 배열이나 Kubernetes List는 먼저 개별 객체로 펼친다. 아래 예시에서 `applications.json`은 세 Application만 담은 JSON 스트림이다. 실제 환경 자료를 이 저장소에 저장하지 않는다.

```sh
set -o pipefail
{
  cat applications.json &&
  yq -o=json '.' platform/image-manager/5[01]-bottlenote-*-imageupdater.yaml
} | jq -se --arg stage development -f 'docs/BottleNote 저장소 전환/verify.jq'
```

각 단계에 맞게 `stage`를 지정한다. `original`은 새 Updater 설정과 기존 앱 세 개를 함께 검사하는 단계다. 병합 전에는 현재 앱과 변경 예정인 두 Updater를 대조한다. 병합 뒤에는 실제 반영된 다섯 객체를 다시 검사한다.

기존·신규 소스 모두 `kustomize.namespace`는 비워 두거나 대상 namespace와 같아야 한다. Application에서 이미지를 덮어쓰거나 패치·컴포넌트 등으로 렌더 경로를 바꾸면 검사를 거부한다. Updater는 환경별 세 이미지의 채널, 태그 조건, 갱신 전략, 플랫폼과 `manifestTargets`를 선언과 대조한다. 목록 순서와 `forceUpdate: false`의 생략 여부는 무시한다. Git에 기록하는 digest와 실행 이미지 상태는 별도로 확인한다.

실제 반영을 확인할 때는 `jq`에 `--argjson live true`를 추가한다. 비교 결과, 동기화 작업 또는 이력이 입력에 있으면 같은 검사를 실행한다. 세 앱 모두 Synced·Healthy이고 마지막 작업이 성공해야 한다. 비교 결과, 마지막 성공 결과와 최신 이력의 저장소·경로·브랜치가 선언과 일치해야 한다. 리비전만 다르면 해당 환경과 공통 경로의 변경 여부를 별도로 대조한다.

소스를 바꿔도 렌더 결과가 같으면 이전 소스의 성공 이력이 남을 수 있다. 이때나 적용 근거가 부족할 때는 `verification incomplete`로 중단한다. 자동으로 강제 동기화하거나 다음 단계로 진행하지 않는다.

상위 앱의 경로를 변경하기 전에 현재 단계의 실제 설정과 바로 다음 단계의 후보 선언을 각각 검사한다. 변경 뒤에는 새 단계의 실제 설정을 다시 검사한다. 매번 `true`와 종료 코드 0을 모두 확인한다. 검사 실패 시 진행을 멈춘다. 단계 건너뛰기, 이전 작업의 종료와 서비스 정상 여부는 검사기가 판정하지 않는다.

이 검사는 자동으로 실행되지 않는다. [Image Updater v1.0.2의 선택 조건](https://github.com/argoproj-labs/argocd-image-updater/blob/v1.0.2/pkg/argocd/argocd.go#L264-L282)은 앱 이름과 라벨만 대조한다. **기존 저장소를 읽는 앱에 올바른 재개 라벨이 남아도 새 저장소에 쓸 수 있다.** 검사기는 이 조합을 거부하지만 실행 중인 컨트롤러를 차단하지는 않는다. 소스 전환과 라벨 추가를 분리하고 실제 반영 상태까지 확인한다.

## 재개 조건과 고정 태그

기존에도 [digest 갱신 판단](https://github.com/argoproj-labs/argocd-image-updater/blob/v1.0.2/pkg/argocd/update.go#L280-L293)은 같은 이미지의 현재 digest가 없거나 채널 digest와 다르면 갱신 대상으로 분류한다. 웹이나 관리자 릴리스가 고정 태그만 기록하면 다음 조회에서 허용된 채널 태그와 digest가 그 항목을 덮을 수 있다. 저장소를 바꿔도 이 동작은 유지된다.

전환 중 밀린 채널 변경이 재개 직후 새 저장소에 기록될 수 있다. 재개 전에 대상 환경의 모든 채널 digest를 승인한 이미지와 대조한다. 고정 태그 자체를 유지해야 하거나 서로 다른 이미지를 가리키면 해당 환경의 라벨을 붙이지 않는다. 이미 재개했다면 직전 중지 단계로 돌아간다. 같은 이미지를 가리켜도 태그 표기는 바뀔 수 있다. 이 조치는 같은 환경의 다른 자동 갱신도 멈춘다. 직접 기록과 채널 승격은 별도로 동결한다. 전환 후에도 고정 태그를 쓸 때는 동일한 조건을 확인한다.

## 원복

최초 이상 시각부터 시간을 재고 즉시 발행과 직접 기록을 멈춘다. 영향을 받은 환경부터 표를 역순으로 진행한다. 운영은 `final → production → developmentActive`, 개발은 `developmentActive → development → argocd` 순서다. **먼저 라벨을 제거하고 남은 쓰기가 끝난 뒤** 기존 단일 소스로 돌아간다. 상위 앱까지 복구해야 하면 `argocd → original`로 되돌린다.

기존 경로가 마지막 정상 이미지와 SOPS 리소스를 그대로 공급하는지 확인한다. 다르면 이전 경로에 기록하지 말고 검증한 정상 리비전으로 복구할 수 있는지 먼저 판단한다. 기록 실패 시 발행 성공과 Git 반영 여부를 구분하고 재시도 전에 양쪽 기록을 대조한다. 서비스 응답과 알림, 실행 이미지까지 다시 확인한다. 플랫폼 변경을 통째로 되돌리면 이전 기록이 재개될 수 있으므로 두 Updater의 새 설정은 유지한다. 기존 저장소의 허용과 원본 정리는 복구 검증 뒤 별도로 판단한다.
