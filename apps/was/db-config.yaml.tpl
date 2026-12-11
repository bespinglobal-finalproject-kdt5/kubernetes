apiVersion: v1
kind: ConfigMap
metadata:
  name: was-db-config
  namespace: petclinic
  # [변경] : WAS Pod보다 먼저 DB 연결 설정을 준비해 초기 기동 실패를 줄인다.
  annotations:
    argocd.argoproj.io/sync-wave: "-1"
data:
  # [변경] : Proxy 주소와 IAM 플러그인을 사용해 비밀번호 대신 연결 시 인증 토큰을 생성한다.
  SPRING_DATASOURCE_URL: "jdbc:aws-wrapper:postgresql://${RDS_PROXY_ENDPOINT}:${RDS_PORT}/${RDS_DB_NAME}?sslmode=require&wrapperPlugins=iam&iamRegion=${AWS_REGION}"
  # [변경] : 일반 PostgreSQL 드라이버를 감싸는 IAM 지원 Wrapper 드라이버로 연결한다.
  SPRING_DATASOURCE_DRIVER_CLASS_NAME: software.amazon.jdbc.Driver
  SPRING_DATASOURCE_HIKARI_MAXIMUM_POOL_SIZE: '5'
  SPRING_DATASOURCE_HIKARI_MINIMUM_IDLE: '1'
  SPRING_SQL_INIT_PLATFORM: postgres
  SPRING_SQL_INIT_MODE: never
  # [변경] : 동기화 후에도 운영 스키마를 자동 변경하지 않도록 기존 실파일의 validate와 일치시킨다.
  SPRING_JPA_HIBERNATE_DDL_AUTO: validate
