# PetClinic Kubernetes 작업 지침

## 한글로 설명한다

작업 설명, 커밋 제목·본문, PR, 리뷰 댓글, 새 코드 주석은 한글로 쓴다. 파일명, Kubernetes 리소스 이름, 명령어와 오류 메시지는 원문을 유지한다. “앱이 연결된다”라고만 쓰면 대상이 모호하다. 예를 들어 “내부 ALB가 API 요청을 `was` Service로 보내고, EKS의 WAS가 RDS에 접속한다”처럼 주체와 대상을 명시한다.

## 수정할 곳을 찾는다

- **API 요청 경로**를 바꿀 때는 Gateway의 `HTTPRoute`에서 시작한다. `backendRefs`가 가리키는 Service 이름·포트, Service의 `targetPort`와 `selector`, Deployment의 포트·Pod 라벨을 따라간다. 예를 들어 API 요청이 실패할 때는 `/petclinic/api`가 어느 Service로 가는지 PR에서 보여 준다. [Gateway](networking/internal/gateway.yaml) · [WAS Service](apps/was/service.yaml) · [WAS Deployment](apps/was/deployment.yaml)
- **DB 연결**을 바꿀 때는 WAS가 읽는 ConfigMap과 Secret 참조를 확인한다. 클러스터를 새로 만드는 경우에는 ConfigMap과 필요한 Secret이 WAS 시작 전에 준비되는지도 설명한다. 호스트·포트와 자격 증명을 구분하고 실제 비밀번호는 코드·로그·댓글에 넣지 않는다. [DB 설정](apps/was/db-config.yaml) · [배포 준비 사항](README.md)
- **재구축으로 바뀌는 AWS 값**은 인프라 저장소가 제공하는 SSM 경로와 이 저장소에서 실제로 값을 읽는 단계를 함께 확인한다. 예를 들어 Terraform이 새 서브넷 ID를 기록해도 Gateway에 예전 ID가 남아 있으면 내부 ALB는 새 서브넷을 사용하지 못한다. 조회·반영 단계가 아직 없으면 후속 작업이라고 적는다. [인프라의 SSM 항목](https://github.com/bespinglobal-finalproject-kdt5/petclinic-infra/blob/main/docs/kubernetes-ssm.md)
- 새 스크립트나 수동 배포 단계를 제안할 때는 실행 시점, 필요한 권한과 담당자를 함께 논의한다. 담당자가 정해지지 않았다면 PR에 그 사실을 남긴다.

## PR에 남길 내용

1. **왜** — 기존 설정으로 어떤 요청이나 배포가 실패하는지 한 가지 상황으로 설명한다.
2. **무엇을** — 변경 파일과 줄을 연결하고, 동작이 바뀌는 YAML 몇 줄을 전·후 또는 `diff`로 보여 준다.
3. **어떤 영향이 있는지** — 바뀌는 대상이 Pod, Service, ALB 중 무엇인지 적는다. 다음 배포나 재구축 때 다른 저장소에서 먼저 준비할 값이 있으면 이름을 적는다.
4. **어떻게 확인했는지** — 저장소 루트에서 CI와 같은 PyYAML 환경으로 `python3 scripts/check_manifests.py`를 실행한다. 이 검사는 매니페스트 기본 필드와 Helm values 형식을 확인한다. 이미지 조회, 실제 클러스터 적용, API 응답은 각각 확인한 범위만 보고한다. [검사 코드](scripts/check_manifests.py) · [GitHub Actions](.github/workflows/kubernetes.yml)
