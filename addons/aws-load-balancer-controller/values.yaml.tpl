clusterName: ${CLUSTER_NAME}
region: ap-northeast-2
vpcId: ${SERVICE_VPC_ID}

replicaCount: 2

image:
  tag: v3.6.3

serviceAccount:
  create: true
  name: aws-load-balancer-controller
  annotations:
    eks.amazonaws.com/role-arn: ${LBC_ROLE_ARN}

resources:
  requests:
    cpu: 100m
    memory: 128Mi
  limits:
    memory: 512Mi