# PetClinic EKS 배포

새 인프라에서 생성된 값을 읽어 WAS DB 연결, 내부 ALB, 두 컨트롤러의 IAM 역할을 설정한다. 원본 YAML에서 비어 있는 값은 렌더링 단계에서 채운다. Python 3와 PyYAML, 서울 EKS에 연결된 kubectl·Helm이 필요하다.

```bash
set -o pipefail
: "${INFRA_ROOT:?운영 backend에 연결된 infra/envs/aws-prod의 절대 경로}"
terraform -chdir="$INFRA_ROOT" output -json kubernetes_deploy | python3 scripts/render.py
kubectl apply -f bootstrap/namespace.yaml
kubectl apply --server-side -f addons/crds/gateway-api.yaml -f addons/crds/lbc-gateway.yaml
helm upgrade --install aws-load-balancer-controller eks/aws-load-balancer-controller --version 3.6.3 -n kube-system -f rendered/addons/aws-load-balancer-controller/values.yaml --wait
helm upgrade --install cluster-autoscaler autoscaler/cluster-autoscaler --version 9.60.0 -n kube-system -f rendered/addons/cluster-autoscaler/values.yaml --wait
kubectl apply -f rendered/apps/was/db-config.yaml -f apps/was/service.yaml -f apps/was/deployment.yaml
kubectl rollout restart deployment/was -n petclinic
kubectl rollout status deployment/was -n petclinic
kubectl apply -f scaling/was-hpa.yaml -f networking/shared/
kubectl apply -f rendered/networking/internal/gateway.yaml
```

새 계정에서는 대상 클러스터·kubectl context를 먼저 대조한다. Helm의 eks 및 autoscaler 저장소, petclinic 네임스페이스의 ghcr-pull·was-rds-db Secret을 준비한다. Gateway의 주소와 WAS 타깃 상태를 확인한 뒤 INFRA에서 CloudFront의 내부 ALB 연결을 활성화한다.
