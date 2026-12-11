# WAS를 RDS Proxy + petclinic_app + IAM 인증으로 전환

<!-- [변경] : 파일 수정과 운영 배포를 구분하고 Proxy·전용 계정·IAM 인증 전환의 준비·적용·검증 순서를 제공한다. -->
## 0. 적용 전제 — 현재는 파일 수정만, 운영 미적용

현재 DR 사고번호는 DR-20261211-014406이다. 조회 당시 Azure Web·WAS와 Azure API는 정상이며, AWS RDS의 EKS·Proxy 접근 규칙은 차단 상태였다. 이 문서는 Failback이 아니다. Azure 변경 데이터 반영·단일 쓰기 대상 결정·AWS 복귀를 완료하기 전 SG 복원, 일반 Terraform apply, Argo CD Sync, WAS 배포를 실행하지 않는다. 먼저 자동 배포를 멈추고 변경을 검토한다. 문서의 운영 명령은 복귀 승인 후 담당자가 실행한다.

조회 당시 EKS Blue·Green 4개 Pod는 RDS 직접 주소와 petclinic 계정을 사용했다. Proxy 자체의 대상은 AVAILABLE이고 인증 Secret의 사용자명은 petclinic_app이었다. Proxy 정상과 WAS 연결 정상은 별개다.

변경 후 경로: EKS WAS → ServiceAccount의 IRSA 자격증명 → IAM 토큰으로 Proxy 접속 → Proxy가 기존 Secrets Manager 인증정보로 RDS 접속. 관리자 petclinic과 복제 petclinic_azure는 변경하지 않는다.

## 1. 기존 인프라·DB 권한 확인

IAM 역할은 새로 만들지 않는다. 아래 명령은 Windows PowerShell에서 읽기 전용이다.

```powershell
$env:AWS_PROFILE = 'my-prod-login'
$env:AWS_REGION = 'ap-northeast-2'
aws sts get-caller-identity
aws iam get-role --role-name petclinic-prod-eks-was-proxy --query 'Role.{Arn:Arn,Trust:AssumeRolePolicyDocument}' --output json
aws iam get-role-policy --role-name petclinic-prod-eks-was-proxy --policy-name petclinic-was-proxy-connect --query PolicyDocument --output json
aws rds describe-db-proxy-targets --db-proxy-name db-proxy --query 'Targets[].TargetHealth' --output json
```

확인할 값:

- 계정 723926525504 / 서울 리전, 현재 EKS OIDC Provider.
- 신뢰 조건 sub = system:serviceaccount:petclinic:was-proxy-iam, aud = sts.amazonaws.com.
- rds-db:connect 리소스는 DB 인스턴스 ID가 아니라 현재 Proxy의 prx-... ID / petclinic_app.
- Proxy 대상 AVAILABLE. Proxy가 사용하는 기존 앱 Secret은 유지한다.
- petclinic_app이 LOGIN 가능하고 petclinic DB CONNECT, public 스키마 USAGE, 업무 테이블 CRUD·시퀀스 사용 권한을 갖는지 DB 관리자가 확인한다. 현재 권한은 이번 코드 변경으로 검증·추가하지 않았다.

Proxy → DB는 현재 Secret/비밀번호 인증이다. WAS → Proxy IAM 인증과 혼동해서 petclinic_app에 rds_iam을 임의로 부여하지 않는다.

## 2. IAM JDBC 라이브러리를 포함한 이미지 준비

앱 저장소 petclinic-docker/backend/pom.xml에 아래 의존성이 이미 있다. 이번 작업에서는 기존 앱 workflow 수정분을 건드리지 않았다.

```xml
<dependency>
    <groupId>software.amazon.jdbc</groupId>
    <artifactId>aws-advanced-jdbc-wrapper</artifactId>
    <version>${aws.jdbc.wrapper.version}</version>
</dependency>
<dependency>
    <groupId>software.amazon.awssdk</groupId>
    <artifactId>rds</artifactId>
</dependency>
<dependency>
    <groupId>software.amazon.awssdk</groupId>
    <artifactId>sts</artifactId>
</dependency>
```

앱 CI에서 이 소스를 빌드·게시하고, 생성된 이미지에 위 라이브러리와 PostgreSQL 드라이버가 포함됐는지 확인한다. 검증한 이미지 주소를 배포 대상 deployment.yaml / deployment-blue.yaml / deployment-green.yaml의 image에 반영한다. 기존 이미지 v5·digest에 라이브러리가 들어 있다고 가정하지 않는다. 이번 작업에서는 새 이미지를 게시하거나 기존 image 값을 추측해 바꾸지 않았다. 운영 배포 전 필수 후속 작업이다.

## 3. ServiceAccount와 Argo CD 허용 범위

파일: apps/was/serviceaccount.yaml. 기존 Role을 WAS에 연결한다.

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: was-proxy-iam
  namespace: petclinic
  annotations:
    eks.amazonaws.com/role-arn: arn:aws:iam::723926525504:role/petclinic-prod-eks-was-proxy
    argocd.argoproj.io/sync-wave: "-1"
automountServiceAccountToken: false
```

Pod의 serviceAccountName도 was-proxy-iam으로 바꾼다. Kubernetes API용 기본 토큰은 자동 마운트하지 않으며, IRSA용 STS audience 토큰은 EKS 웹훅이 별도 projected volume으로 주입한다. 교체된 Pod에 AWS_ROLE_ARN / AWS_WEB_IDENTITY_TOKEN_FILE이 있는지 확인한다. STS에 접근할 네트워크 경로도 필요하다.

argocd/was-deploy.yaml의 AppProject namespaceResourceWhitelist에 다음 종류를 추가했다. 기존 ConfigMap·Service·Deployment 허용은 보존한다. AppProject 허용은 IAM 또는 Kubernetes RBAC 권한을 새로 부여하는 것이 아니다.

```yaml
- group: ""
  kind: ServiceAccount
```

## 4. Proxy 주소와 IAM 드라이버 설정

파일: apps/was/db-config.yaml. DB 초기 적재 never와 스키마 validate는 유지한다.

```yaml
SPRING_DATASOURCE_URL: "jdbc:aws-wrapper:postgresql://db-proxy.proxy-ctxvni2x7reb.ap-northeast-2.rds.amazonaws.com:5432/petclinic?sslmode=require&wrapperPlugins=iam&iamRegion=ap-northeast-2"
SPRING_DATASOURCE_DRIVER_CLASS_NAME: "software.amazon.jdbc.Driver"
```

IAM 플러그인이 새 DB 연결에 사용할 인증 토큰을 생성한다. 고정 토큰을 Secret에 저장하지 않는다. sslmode=require는 기존처럼 TLS 암호화를 요구하지만 서버 인증서·호스트 이름 검증까지 의미하지 않는다.

## 5. WAS 사용자명과 기존 비밀번호 참조 변경

파일: apps/was/deployment.yaml, deployment-blue.yaml, deployment-green.yaml 공통.

```yaml
spec:
  template:
    spec:
      serviceAccountName: was-proxy-iam
      automountServiceAccountToken: false
      containers:
        - name: was
          env:
            - name: SPRING_DATASOURCE_USERNAME
              value: petclinic_app
            - name: SPRING_DATASOURCE_PASSWORD
              value: ""
            - name: AWS_REGION
              value: ap-northeast-2
            - name: AWS_STS_REGIONAL_ENDPOINTS
              value: regional
```

위 코드는 변경 부분이다. 기존 이미지·포트·readiness·ConfigMap 참조와 합쳐 사용하며 전체 Deployment를 이 조각으로 덮어쓰지 않는다. 기존 was-rds-db의 username/password 참조는 제거했다. 기존 Secret 자체는 삭제하지 않으며, Proxy가 사용하는 Secrets Manager Secret도 삭제하지 않는다.

## 6. 재구축·동기화 때 직접 RDS로 되돌아가지 않도록 연결

인프라 kubernetes-parameters.tf에 현재 모듈 출력 기반 SSM 경로를 추가했다.

```hcl
"db/proxy-host"         = module.seoul_vpc1.db_proxy_endpoint
"db/proxy-user"         = module.seoul_vpc1.db_proxy_username
"workloads/was-role-arn" = module.eks.was_proxy_role_arn
```

접두사: /petclinic/prod/kubernetes. 기존 db/host는 관리·다른 소비자를 위해 보존한다. 새 세 SSM 값은 아직 AWS에 적용하지 않았다. 승인된 복귀·인프라 변경 시 plan을 검토하고 반영한다. DR 중 일반 apply를 실행하지 않는다.

scripts/sync-infra-and-apply.sh는 새 Proxy 호스트·Role·사용자명·리전을 읽고 db-config.yaml.tpl과 serviceaccount.yaml.tpl에 반영한다. DB 드라이버도 동기화하며, WAS의 계정·ServiceAccount·드라이버가 아직 전환되지 않았다면 URL만 바꾸는 부분 적용을 거부한다. 최초 전환은 이 문서에 따라 관련 파일을 함께 적용한 뒤 정상적인 동기화를 재개한다. 없는 새 SSM 경로를 직접 RDS 주소로 조용히 대체하지 않는다.

## 7. 실제 반영 순서 — 현재 실행하지 않음

클러스터 API가 사설 전용이므로 kubectl은 VPC 내부 관리 EC2에서 실행한다. 아래는 Bash 명령이다. Windows PowerShell에서 직접 실행하는 명령과 구분한다.

1. Failback·데이터 동기화·AWS 단일 쓰기 대상 복귀를 먼저 승인하고 완료한다. 이 변경 자체로 복귀시키지 않는다.
2. 새 IAM 지원 이미지·현재 Proxy 호스트·Role·DB 권한·네트워크를 준비한다. 관리자가 새 SSM 값도 반영한다.
3. 기존 Argo CD 자동 Sync를 통제한 상태에서 AppProject에 ServiceAccount 허용을 먼저 반영한다. 같은 프로젝트를 쓰는 다른 Application 영향도 확인한다.
4. 검토한 ServiceAccount·ConfigMap을 먼저 반영하고, Gateway HTTPRoute가 가리키지 않는 비활성 색상을 확인해 그 색상부터 배포한다. Green이 비활성이라고 가정하지 않는다.
5. 비활성 색상의 Ready·DB 연결을 확인하고 나머지 실제 사용 Deployment에 같은 설정·이미지를 반영한다. 미사용 deployment/was를 임의로 scale up하지 않는다. 트래픽 색상 전환은 별도 승인 절차다.
6. 검증 후 Git과 클러스터 차이를 확인하고 자동 Sync·일반 배포를 재개한다.

```bash
# Kubernetes 저장소 루트 / VPC 내부 관리 EC2 / 복귀 승인 후에만
kubectl --context petclinic-prod-eks -n petclinic get httproute petclinic-internal -o yaml
kubectl --context petclinic-prod-eks diff -f argocd/was-deploy.yaml
kubectl --context petclinic-prod-eks apply -f argocd/was-deploy.yaml
kubectl --context petclinic-prod-eks apply -f apps/was/serviceaccount.yaml
kubectl --context petclinic-prod-eks apply -f apps/was/db-config.yaml
# 실제 비활성 색상과 검증된 이미지가 준비된 후 해당 Deployment만 적용한다.
```

공유 ConfigMap을 바꿔도 기존 Pod 환경변수는 즉시 바뀌지 않는다. 동시에 다른 자동 재배포가 일어나지 않도록 통제한다. Recreate 배포 전략이므로 서비스 중 교체하면 중단이 발생할 수 있다. Argo CD 전체 Sync는 비활성 색상부터 순차 검증하는 절차와 동일하지 않다.

## 8. 확인 — 자동 API 쓰기는 실행하지 않음

```bash
kubectl --context petclinic-prod-eks -n petclinic get pods
kubectl --context petclinic-prod-eks -n petclinic get serviceaccount was-proxy-iam -o yaml
# 아래는 확인한 실제 Pod 이름으로 바꾼 뒤 실행한다. 비밀번호·토큰은 조회하지 않는다.
kubectl --context petclinic-prod-eks -n petclinic exec POD_NAME -c was -- printenv SPRING_DATASOURCE_URL SPRING_DATASOURCE_USERNAME AWS_ROLE_ARN AWS_WEB_IDENTITY_TOKEN_FILE
```

DB 관리자는 AWS 원본 DB에서 다음 읽기 전용 SQL로 실제 사용자 세션을 확인한다. Proxy 풀에는 유휴 세션이 남을 수 있으므로 세션 존재만으로 현재 요청 전체를 증명하지는 않는다.

```sql
SELECT usename, client_addr, state, count(*)
FROM pg_stat_activity
WHERE datname = 'petclinic' AND usename IN ('petclinic', 'petclinic_app')
GROUP BY usename, client_addr, state
ORDER BY usename, client_addr, state;
```

WAS Ready, Service endpoint, API 조회를 확인한다. 원하면 담당자가 화면에서 직접 데이터를 등록해 표시 여부를 확인한다. 자동 POST·PUT·DELETE 테스트는 추가하지 않았다.

## DR 코드와의 관계

이번 변경은 WAS 연결 전환 준비다. DB DR Lambda의 SG 차단을 NOLOGIN 방식으로 교체하거나 source_workload_user 기본값을 petclinic_app으로 바꾸지는 않았다. 실제 WAS 전환 검증이 끝난 뒤 별도 변경한다. 기존 세션 종료 SQL의 VPC 주소 필터에 Proxy 경로가 포함되는지도 확인해야 한다. 신규 로그인 차단뿐 아니라 Proxy의 기존 DB 풀 세션 종료·잔여 세션 검증이 필요하다.

## 참고

- [AWS IRSA ServiceAccount 연결](https://docs.aws.amazon.com/eks/latest/userguide/associate-service-account-role.html)
- [AWS JDBC IAM 플러그인](https://github.com/aws/aws-advanced-jdbc-wrapper/blob/main/docs/using-the-jdbc-driver/using-plugins/UsingTheIamAuthenticationPlugin.md)


## 2026-12-11 운영 복구 후속 기록

<!-- [변경] : 운영 이미지와 IAM 설정 불일치로 같은 장애가 재발하지 않도록 검증한 digest와 복구 범위를 기록한다. -->

기존 Blue·Green 이미지는 software.amazon.jdbc.Driver가 없어 CrashLoopBackOff가 발생했다. 게시된 v6 이미지의 실제 JAR에서 aws-advanced-jdbc-wrapper 4.4.0, RDS/STS SDK 2.51.1, PostgreSQL 드라이버 42.7.14를 확인했다.

검증한 이미지: ghcr.io/bespinglobal-finalproject-kdt5/petclinic-was@sha256:142d8a331024808758a57b2217277c6ea8099c8adddaf5227ae4496415c03fce.

운영에서는 비활성 Green을 먼저 교체해 2/2 Ready를 확인한 뒤 Blue를 교체해 2/2 Ready를 확인했다. 이 후속 변경은 운영에 먼저 반영한 이미지와 GitOps 선언을 일치시키기 위한 것이다. 기본 deployment/was의 v6 태그는 이번 변경에서 건드리지 않았다.

DR 복귀에서는 Azure 앱을 중단하고 양쪽 DB를 백업한 뒤 Azure에만 있던 owners.id=24 한 건을 AWS에 복귀했다. 복귀 직후 9개 테이블 일치와 시퀀스 7개를 검증했다. Terraform은 EKS·Proxy RDS 인바운드 규칙 두 개만 복원했으며 전체 apply는 하지 않았다. Azure 앱과 복제 구독은 중단 상태를 유지한다. 복제 재개·다음 DR 초기화·자동 Failback 구현은 별도 검토 대상이다. 앞 절의 미적용 안내는 변경 준비 당시 기록이며 이 후속 기록의 운영 복구 범위와 구분한다.
