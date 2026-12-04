fullnameOverride: cluster-autoscaler
cloudProvider: aws
awsRegion: ap-northeast-2

autoDiscovery:
  clusterName: ${CLUSTER_NAME}

image:
  repository: registry.k8s.io/autoscaling/cluster-autoscaler
  tag: v1.37.0

rbac:
  serviceAccount:
    create: true
    name: cluster-autoscaler
    annotations:
      eks.amazonaws.com/role-arn: ${CA_ROLE_ARN}

extraArgs:
  expander: least-waste
  scale-down-delay-after-add: 10m
  scale-down-unneeded-time: 10m

resources:
  requests:
    cpu: 100m
    memory: 256Mi
  limits:
    memory: 512Mi