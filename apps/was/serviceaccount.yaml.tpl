# [변경] : WAS 전용 ServiceAccount를 추가해 기존 IRSA Role의 신뢰 대상과 연결한다.
apiVersion: v1
kind: ServiceAccount
metadata:
  name: was-proxy-iam
  namespace: petclinic
  annotations:
    # [변경] : 현재 EKS OIDC의 sub와 일치하는 계정에 기존 IAM Role을 연결한다.
    eks.amazonaws.com/role-arn: ${WAS_PROXY_ROLE_ARN}
    # [변경] : Deployment보다 먼저 계정을 준비해 ServiceAccount 미존재로 인한 기동 실패를 막는다.
    argocd.argoproj.io/sync-wave: "-1"
# [변경] : 불필요한 Kubernetes API 토큰 자동 마운트는 끄고 별도 IRSA 토큰만 사용한다.
automountServiceAccountToken: false
