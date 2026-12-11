# PetClinic EKS deployment

Production: petclinic-prod-eks / ap-northeast-2 / petclinic.

Helm charts: cluster-autoscaler 9.60.0, aws-load-balancer-controller 3.6.3.
Gateway API CRDs: v1.6.0. LBC Gateway CRDs: verified server snapshot.
WAS ConfigMap: apps/was/db-config.yaml. Apply it before the WAS Deployment.
<!-- [변경] : WAS의 DB 비밀번호 Secret 의존성을 제거하고 Proxy IAM 전환 절차를 안내한다. -->
Required existing Secret: ghcr-pull. WAS uses Proxy IAM authentication, not was-rds-db.

[WAS Proxy·petclinic_app 전환 절차](docs/was-proxy-iam.md): 현재 DR 종료·Failback 전에는 운영 적용하지 않는다.
# kubernetes
upload yaml
