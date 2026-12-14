apiVersion: gateway.k8s.aws/v1
kind: LoadBalancerConfiguration
metadata:
  name: petclinic-internal-alb
  namespace: petclinic
spec:
  scheme: internal
  ipAddressType: ipv4
  loadBalancerSubnets:
  - identifier: ${APP_SUBNET_2A}
  - identifier: ${APP_SUBNET_2C}
  securityGroupPrefixes:
  - ${CLOUDFRONT_PREFIX_LIST_ID}
  listenerConfigurations:
  - protocolPort: HTTPS:443
    defaultCertificate: ${SEOUL_ALB_CERTIFICATE_ARN}
---
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: petclinic-internal
  namespace: petclinic
spec:
  gatewayClassName: petclinic-alb
  infrastructure:
    parametersRef:
      group: gateway.k8s.aws
      kind: LoadBalancerConfiguration
      name: petclinic-internal-alb
  listeners:
  - name: https
    protocol: HTTPS
    port: 443
    allowedRoutes:
      namespaces:
        from: Same
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: petclinic-internal
  namespace: petclinic
spec:
  parentRefs:
    - name: petclinic-internal
      sectionName: https
  rules:
    - matches:
        - path:
            type: PathPrefix
            value: /petclinic/api
      backendRefs:
        - name: was-green                # green 타깃 등록 및 헬스 체크
          port: 9966
          weight: 0
        - name: was-blue                 # Blue 타깃 등록 및 헬스 체크
          port: 9966
          weight: 100