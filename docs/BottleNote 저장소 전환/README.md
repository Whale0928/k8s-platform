# BottleNote 배포 저장소 전환

이 절차의 필수·금지·권장 조건은 RFC 2119와 RFC 8174를 따른다. 이 문서와 패치 파일은 자동 동기화 대상에서 제외된다. 준비 변경을 병합하면 `argocd-config`가 AppProject에 저장소 하나를 추가한다. 두 ImageUpdater는 기존 저장소를 계속 사용한다. 실제 전환과 접근 권한 변경은 각각 별도 승인을 받아 진행한다.

## 관리 주체

- `argocd-config`가 [AppProject](<../../argocd/bottlenote-appproject.yaml>)를 관리한다. `platform`은 [개발](<../../platform/image-manager/50-bottlenote-development-imageupdater.yaml>)과 [운영](<../../platform/image-manager/51-bottlenote-production-imageupdater.yaml>) ImageUpdater를 관리한다. 변경은 Git 선언에 반영한다.
- 상위 앱의 등록 파일은 상위 앱이 읽는 디렉터리 밖에 있다. 등록 파일 병합만으로는 상위 앱의 소스가 바뀌지 않는다. 자식은 현재 상위 앱이 읽는 저장소에서 한 번에 하나씩 바꾼다.
- 시작 직전에 세 저장소의 `main`과 각 앱의 실제 리비전, 소유자, 자동 동기화 설정을 확인한다. 기준이 달라졌다면 차이를 먼저 검토한다.

## 전환 전 확인

1. `bottlenote` AppProject의 `sourceRepos`에 `https://github.com/bottle-note/environment-variables`와 `https://github.com/bottle-note/deploy`만 있는지 확인한다. 기존 프로젝트, 대상 namespace와 권한 범위를 유지한다. 기존 저장소는 전환 후에도 SOPS 공급에 필요하다.
2. **읽기 인증**을 따로 확인한다. 승인받은 관리자가 새 URL을 프로젝트에서 읽을 수 있게 등록한 뒤 두 저장소의 연결 성공과 각 소스의 실제 렌더 성공을 확인한다. 로컬 GitHub 접근이나 AppProject 허용만으로 판단하지 않는다.
3. **이미지 기록 권한**도 따로 확인한다. Image Updater의 `method: git`은 지정한 저장소와 앱 프로젝트로 Argo CD 인증을 조회한다. 담당자가 실제 기록 주체, `deploy/main` 쓰기 권한, 브랜치 규칙과 서명 조건을 확인한다. 권한 변경이 필요하면 승인을 받는다. 읽기 성공으로 쓰기 가능 여부를 판단하지 않는다. 저장소 쓰기 권한 자체는 경로를 제한하지 않으므로 기록 파일은 매번 확인한다.
4. 새 저장소의 두 overlay와 기존 저장소의 Secret 전용 경로가 각각 `main`에 있어야 한다. 각 overlay에는 인식 가능한 Kustomization 파일을 `kustomization.yaml` 하나만 둔다. 배포 선언과 이미지 digest를 기존 정상 리비전과 비교한다. ExternalSecret 경로는 연결하지 않는다.
5. 전환 전후에 각 앱이 관리할 `group/kind/namespace/name`의 집합과 소유자를 비교한다. 기존 SOPS Secret은 각각 한 번만 나타나야 한다. 누락, 추가, 중복, 소유권 변경, 예상 밖의 prune이나 `RepeatedResourceWarning`이 있으면 중단한다. Secret의 `/data`를 비교에서 제외한다면 Synced만으로 값의 일치를 증명할 수 없다. 값은 출력하지 않는다.
6. 기존 세 앱의 비밀 없는 spec과 리비전, 환경별 정상 digest, 서비스 응답과 Ready 수를 기록한다. 원복용 Git 변경, 승인 담당자와 기존 저장소 접근을 준비한다. 운영 담당자와 장애 허용 시간을 확인한다. 최초 이상 시각부터 시간을 재고 즉시 복구한다. 허용 시간 안에 정상 응답을 확인할 여유가 없으면 시작하지 않는다.

## 환경별 전환

개발에서 아래 순서를 끝내고 실제 복구를 검증한 뒤에만 운영에서 반복한다. 두 환경의 변경을 한 번에 반영하지 않는다. 아래 패치는 저장소 루트에서 한 번에 한 개만 선택한다. 예시는 개발 중지다.

```sh
patch_file='docs/BottleNote 저장소 전환/development 1 중지.patch'
git apply --check "$patch_file" && git apply "$patch_file"
git diff -- platform/image-manager
```

각 단계는 별도 검토와 반영을 거친다. `platform`이 그 리비전을 동기화한 뒤 실제 ImageUpdater의 `namePattern`, `repository`, `branch`, `writeBackTarget`을 확인한다. 다음 단계는 앞 단계의 반영이 확인된 뒤 시작한다. 패치가 맞지 않으면 실제 선언을 다시 검토한다. 강제로 적용하지 않는다.

| 순서 | 개발 파일 | 운영 파일 | 반영 직후 |
|---|---|---|---|
| 1 | `development 1 중지.patch` | `production 1 중지.patch` | 기존 저장소, 일치하는 앱 0개 |
| 2 | `development 2 대상 변경.patch` | `production 2 대상 변경.patch` | 새 저장소, 일치하는 앱 0개 |
| 3 | `development 3 재개.patch` | `production 3 재개.patch` | 새 저장소, 지정한 앱 1개 |

1. 해당 환경의 이미지 발행과 수동 기록, 예약 작업을 멈추고 **1 중지**를 반영한다. v1.0.2에는 환경별 suspend 필드가 없다. `namePattern` 끝의 `/paused`는 Kubernetes 앱 이름과 매칭되지 않는다. 공용 컨트롤러와 다른 환경은 그대로 둔다.
2. 이미 시작한 작업이 끝났는지 확인한다. 최소 두 번의 조회 주기를 관찰하고 기존 경로의 마지막 커밋, 진행 중인 시도와 재시도, 다른 자동화의 쓰기 여부를 확인한다. 시간 경과만으로 완료를 판단하지 않는다. 늦게 들어온 기록이 있으면 새 overlay의 digest를 다시 맞추고 재검증한다. 해당 환경의 이전 경로에는 이후 쓰기가 없어야 한다.
3. **2 대상 변경**을 반영한다. `repository`는 `https://github.com/bottle-note/deploy`, `branch`는 `main`, `writeBackTarget`은 `kustomization:/deploy/overlays/<환경>`이다. 앞의 슬래시는 저장소 루트를 뜻한다. 이때도 앱 매칭은 0개다.
4. 기존 상위 앱이 읽는 자식 선언에서 단일 `spec.source`를 제거하고 아래처럼 `spec.sources` 두 개를 지정한다. 예시의 두 번째 경로를 검증한 실제 경로로 채운다. 운영은 `development`를 `production`으로 바꾼다. 앱 이름과 namespace, 대상, 기존 동기화 및 비교 설정을 보존한다.

```yaml
spec:
  sources:
    - repoURL: https://github.com/bottle-note/deploy
      targetRevision: main
      path: deploy/overlays/development
      kustomize:
        namespace: bottlenote-development
    - repoURL: https://github.com/bottle-note/environment-variables
      targetRevision: main
      path: <기존 저장소의 환경별 Secret 전용 경로>
```

5. 상위 앱이 자식 선언을 반영했는지 확인한다. 자식의 실제 소스 순서와 `status.sync.revisions` 두 값, `status.sourceTypes`, Synced와 Healthy, 이벤트, 관리 리소스 집합과 Secret 수를 확인한다. 서비스별 Ready 수와 실행 digest, API readiness, 프런트와 관리자 화면의 응답이 정상이어야 한다.
6. **3 재개**를 반영한다. 다음 승인된 이미지 변경에서 `deploy/main`의 해당 환경 `kustomization.yaml` 한 파일과 의도한 이미지 항목만 변경되는지 확인한다. 이전 경로와 반대 환경에 같은 변경이 없고 별도 `.argocd-source-*` 파일이 없어야 한다. 실제 Git 반영부터 앱 리비전, 실행 digest와 서비스 응답까지 추적한다. 기록할 변경이 없다면 실제 쓰기는 미검증으로 남긴다.
7. 개발에서 아래 절차로 원복하고 기존 앱과 서비스가 실제로 정상화되는지 확인한다. 소요 시간을 기록한다. 개발을 다시 전환한 뒤 같은 검증을 반복한다. 복구 확인과 재전환 검증이 끝날 때까지 운영은 시작하지 않는다.

## 상위 앱 전환과 잔여 쓰기 차단

운영까지 검증한 뒤 새 저장소의 자식 선언이 기존 상위 앱이 관리 중인 두 선언과 같은지 비교한다. 상위의 첫 소스는 `deploy/main`의 `deploy/argocd/bottlenote`로 지정하고 두 번째는 기존 저장소에서 상위 앱의 Secret만 생성하는 검증된 경로로 지정한다. 기존 전체 디렉터리를 두 번째 소스로 쓰면 리소스가 중복된다. Secret 전용 경로가 준비되지 않았다면 상위 전환을 보류한다.

승인받은 등록 담당자가 기존 상위 Application 한 개의 spec을 검토한 등록 파일로 갱신한다. 새 상위 앱을 만들거나 기존 앱을 삭제하지 않는다. 상위 UID와 자식 tracking ID를 보존하고 관리 리소스 집합을 기존과 비교한다. 세 앱의 두 리비전과 Secret 목록을 다시 확인한다.

이전 저장소에 쓰는 별도 작업과 예약 실행이 남아 있지 않은지 확인한다. 복구 기간에는 이전 선언을 보존한다. 두 환경과 상위 앱의 복구 경로가 확보된 뒤 담당자가 기존 이미지 기록 주체의 불필요한 쓰기 권한 회수를 별도 승인받는다. SOPS 읽기와 다른 주체의 접근은 유지한다. 회수 후에는 이전 경로 쓰기 권한을 다시 확인하기 전까지 기존 updater를 재개하지 않는다.

## 원복

1. 증상이 나타나면 다음 단계와 발행을 멈춘다. 재개한 환경은 `3 재개` 패치를 역적용해 먼저 멈추고 진행 중인 쓰기가 끝났는지 확인한다. 패치 역적용은 `git apply -R --check "$patch_file" && git apply -R "$patch_file"`로 한 단계씩 준비한다. 반영은 정방향과 같은 검토 절차를 따른다.
2. 상위 전환 이후라면 기존 상위 경로의 자식 선언이 복구 목표와 일치하는지 확인한 뒤 기존 상위 앱 등록을 원래 spec으로 돌린다. 전환 전이면 현재 상위 앱을 유지한다. 상위 앱만 복구할 때는 이미 검증된 자식 선언과 updater를 유지한다.
3. 자식을 되돌릴 때는 현재 상위 앱이 읽는 선언에서 해당 자식만 기존 단일 소스로 복구한다. `sources`를 제거하고 `environment-variables/main`의 기존 overlay가 정상 digest와 기존 Secret을 모두 공급하는지 확인한다. 새 저장소의 마지막 기록과 이전 경로가 다르면 복구할 digest를 먼저 확정한다. 앱과 서비스의 정상화 시각을 기록한다.
4. `2 대상 변경`까지 적용했다면 역적용하고 중지 상태에서 이전 저장소와 경로를 확인한다. 쓰기 권한과 채널 digest가 정상일 때만 `1 중지`를 역적용한다. 완료하지 않은 단계는 건너뛴다. 상위와 자식 및 updater가 모두 새 저장소를 사용하지 않을 때만 AppProject의 추가 URL을 되돌린다.

## 호환성 검토에 사용한 소스

[Argo CD v3.5.7](https://github.com/argoproj/argo-cd/blob/v3.5.7/docs/user-guide/multiple_sources.md)은 각 소스를 따로 렌더하고 결과를 합친다. [정규화 코드](https://github.com/argoproj/argo-cd/blob/v3.5.7/util/argo/argo.go#L1033-L1058)가 빈 `kustomize: {}`를 제거한다. [Image Updater v1.0.2](https://github.com/argoproj-labs/argocd-image-updater/blob/v1.0.2/pkg/argocd/argocd.go#L926-L940)는 명시한 Helm 또는 Kustomize 중 첫 번째를 선택한다. 둘 다 없으면 첫 소스를 사용한다. 자동 선택을 피하려고 첫 소스에 overlay와 동일한 namespace를 지정한다. [저장소와 경로 해석](https://github.com/argoproj-labs/argocd-image-updater/blob/v1.0.2/pkg/argocd/update.go#L771-L816), [기록 파일 선택](https://github.com/argoproj-labs/argocd-image-updater/blob/v1.0.2/pkg/argocd/git.go#L362-L392), [인증 조회](https://github.com/argoproj-labs/argocd-image-updater/blob/v1.0.2/pkg/argocd/gitcreds.go#L20-L51)는 별도로 처리한다.
