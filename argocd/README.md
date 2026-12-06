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

## 프로젝트의 권한 범위

기존 UI 프로젝트의 권한을 복제했다고 가정하지 않는다. 이 AppProject 설정은 현재 WAS 관리에 필요한
저장소 한 곳, 기존 EKS의 `petclinic` namespace, ConfigMap·Service·Deployment만 허용한다.
기존 Secret 참조는 유지하며 Secret·HPA·네트워크·애드온을 새 관리 대상으로 추가하지 않는다.
추가 종류가 필요해지면 별도 검토 후 허용한다. AppProject 설정이 Kubernetes RBAC 권한을 부여하지는 않는다.

## 기존 설정과 비교 후 적용 — 아직 적용하지 않음

1. 현재 `petclinic` AppProject와 `petclinic-was` Application 설정을 읽기 전용으로 확인한다.
2. 기존 프로젝트를 사용하는 다른 Application이 있는지 확인한다. 이 파일의 권한 제한이
   다른 Application에 영향을 준다면 그대로 적용하지 않고 담당자와 조정한다.
3. 코드 PR을 검토·병합하고, 기존 설정과 이 파일의 차이를 검토한 뒤 승인된 경우에만 적용한다.
   같은 이름의 객체를 갱신하므로 기존 Application을 삭제할 필요가 없다.
4. Application에서 이미지·DB 설정·Pod template 등의 Diff를 검토한 뒤 승인된 수동 Sync를 진행한다.
   Force·Replace·Prune은 별도 검토 없이 선택하지 않는다.
5. Synced / Healthy, Pod와 업무 기능을 확인한다. 자동 동기화는 별도 검토 후 설정한다.

이 파일에는 자동 Sync와 삭제 finalizer를 추가하지 않았다. 기존 객체에 별도로 설정된
자동 Sync·finalizer가 있다면 실제 적용 전 확인한다.
코드 검사는 YAML 문법·정적 참조 확인이며, 실제 클러스터 적용 완료를 의미하지 않는다.

## 로컬 검사

저장소 최상위에서 실행한다. 클러스터에 적용하는 명령이 아니다.

```bash
python3 scripts/check_manifests.py
```

## 공식 참고

- [Argo CD AppProject](https://argo-cd.readthedocs.io/en/stable/user-guide/projects/)
- [Application 삭제와 리소스 보존](https://argo-cd.readthedocs.io/en/stable/user-guide/app_deletion/)
