# PetClinic WAS Application 설정

## 이름과 파일

| 구분 | 이름·위치 | 역할 |
| --- | --- | --- |
| Application | `petclinic-was` | Argo CD의 WAS 배포 관리 항목 |
| AppProject | `petclinic` | 허용할 Git·대상 namespace·리소스 종류를 제한 |
| 설정 보관 namespace | `argocd` | Application·AppProject 객체 위치 |
| 실제 배포 namespace | `petclinic` | 기존 WAS·Service·ConfigMap 위치 |

- [통합 설정](was-deploy.yaml) 하나에 AppProject와 Application을 `---`로 구분해 둔다.
- 위쪽 AppProject를 먼저 읽고, 아래쪽 Application의 `spec.project` 연결을 확인한다.
- Application의 `spec.project: petclinic`이 AppProject와 연결된다.
- Application이 읽는 배포 설정은 기존 `main / apps/was`이며 변경하지 않는다.

기존 Application과 AppProject 이름을 유지한다. 삭제하거나 새 이름으로 만들지 않는다.
Git 반영만으로 이 설정 파일이 클러스터에 자동 적용되는 것은 아니다.
Argo CD 자체의 Terraform·Helm 설치, AWS 인프라, 실제 WAS 이미지·namespace는 변경하지 않는다.

<!-- [변경] : 새 WAS IRSA ServiceAccount를 배포할 수 있도록 허용 범위와 사전 적용 순서를 설명한다. -->
## 프로젝트의 권한 범위

기존 UI 프로젝트의 권한을 복제했다고 가정하지 않는다. 이 AppProject 설정은 현재 WAS 관리에 필요한
저장소 한 곳, 기존 EKS의 `petclinic` namespace, ConfigMap·Service·ServiceAccount·Deployment만 허용한다.
이미지 다운로드 Secret ghcr-pull은 기존 것을 참조한다. DB 비밀번호 Secret은 더 이상 주입하지 않으며, WAS 전용 IRSA ServiceAccount만 추가한다. Secret·HPA·네트워크·애드온은 새 관리 대상으로 추가하지 않는다.
추가 종류가 필요해지면 별도 검토 후 허용한다. AppProject 설정이 Kubernetes RBAC 권한을 부여하지는 않는다.

## 기존 설정과 비교 후 적용 — 아직 적용하지 않음

1. 현재 `petclinic` AppProject와 `petclinic-was` Application 설정을 읽기 전용으로 확인한다.
2. 기존 프로젝트를 사용하는 다른 Application이 있는지 확인한다. 이 파일의 권한 제한이
   다른 Application에 영향을 준다면 그대로 적용하지 않고 담당자와 조정한다.
3. 코드 PR을 검토·병합하고, 기존 설정과 이 파일의 차이를 검토한 뒤 승인된 경우에만 적용한다.
   같은 이름의 객체를 갱신하므로 기존 Application을 삭제할 필요가 없다.
4. 자동 Sync 활성화 전 현재 main과 실제 상태의 Diff를 확인한다. 활성화 시 이미 존재하는
   차이도 배포될 수 있으므로 이미지·DB 설정·Pod template을 검토한다.
   Force·Replace·Prune은 별도 검토 없이 선택하지 않는다.
5. 적용 후 자동 Sync 정책, Synced / Healthy, Pod와 업무 기능을 확인한다.

이 파일은 자동 Sync를 활성화하고 자동 Prune·Self Heal은 비활성화한다.
삭제 finalizer는 추가하지 않았다. 기존 객체의 정책·finalizer는 실제 적용 전 확인한다.
코드 검사는 YAML 문법·정적 참조 확인이며, 실제 클러스터 적용 완료를 의미하지 않는다.

## 승인과 자동 배포

1. WAS 소스 변경은 GitHub Actions에서 이미지 빌드·게시 후 배포 YAML의 이미지 변경 PR로 연결한다.
   배포 설정을 직접 변경하는 경우에도 PR을 만든다.
2. Kubernetes 저장소의 PR에서 변경을 검토·승인하고 main에 병합한다.
3. Argo CD는 main의 apps/was 변경을 감지하면 자동 Sync한다. 별도 Sync 버튼 승인은 두지 않는다.
4. 배포 후 Synced / Healthy와 실제 Pod 이미지·업무 기능을 확인한다.

PR 승인은 이 YAML만으로 강제되지 않는다. GitHub main 브랜치의 Ruleset 또는 보호 규칙에서
PR 필수, 승인 필수, 필수 CI 검사를 설정하고 직접 push·우회 권한을 제한해야 한다.
현재 GitHub 보호 규칙과 이미지 변경 PR 자동 생성 연결의 실제 동작은 별도 확인이 필요하다.

| UI 옵션 | 코드 | 의미 |
| --- | --- | --- |
| ENABLE AUTO-SYNC | `enabled: true` | Git 변경을 자동으로 반영 |
| PRUNE RESOURCES | `prune: false` | Git에서 제거된 리소스를 자동 삭제하지 않음 |
| SELF HEAL | `selfHeal: false` | 클러스터에서만 발생한 변경으로 자동 Sync하지 않음 |

Self Heal을 꺼도 이후 Git 변경에 따른 Sync에서 수동 변경이 덮어써질 수 있다.
Git에서 리소스를 삭제하는 변경은 자동 Prune이 꺼져 있으므로 별도 삭제 검토가 필요하다.
Application은 apps/was만 읽으므로 이 폴더의 통합 설정 파일 자체는 스스로 적용하지 않는다.
정책 변경은 검토 후 별도로 등록하고, UI에서 설정했다면 Git의 설정과 일치하는지 확인한다.

## 로컬 검사

저장소 최상위에서 실행한다. 클러스터에 적용하는 명령이 아니다.

```bash
python3 scripts/check_manifests.py
```

## 공식 참고

- [Argo CD AppProject](https://argo-cd.readthedocs.io/en/stable/user-guide/projects/)
- [자동 Sync 정책](https://argo-cd.readthedocs.io/en/stable/user-guide/auto_sync/)
- [Application 삭제와 리소스 보존](https://argo-cd.readthedocs.io/en/stable/user-guide/app_deletion/)


## WAS Proxy IAM 전환

[전환 절차](../docs/was-proxy-iam.md)를 먼저 확인한다. AppProject에 ServiceAccount 허용을 먼저 반영하고 이미지·Role·DB 권한을 준비한 뒤 apps/was를 Sync한다. DR 중에는 main 병합으로 자동 Sync가 발생하지 않도록 중단한다.
