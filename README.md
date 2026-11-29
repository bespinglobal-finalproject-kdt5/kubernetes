# PetClinic EKS deployment

Production: petclinic-prod-eks / ap-northeast-2 / petclinic.

Helm charts: cluster-autoscaler 9.60.0, aws-load-balancer-controller 3.6.3.
Gateway API CRDs: v1.6.0. LBC Gateway CRDs: verified server snapshot.
WAS ConfigMap: apps/was/db-config.yaml. Apply it before the WAS Deployment.
Required existing Secrets: ghcr-pull and was-rds-db.
# kubernetes
upload yaml
