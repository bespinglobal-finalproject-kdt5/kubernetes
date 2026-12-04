apiVersion: v1
kind: ConfigMap
metadata:
  name: was-db-config
  namespace: petclinic
data:
  SPRING_DATASOURCE_URL: jdbc:postgresql://${RDS_ENDPOINT}:${RDS_PORT}/${RDS_DB_NAME}?sslmode=require
  SPRING_DATASOURCE_DRIVER_CLASS_NAME: org.postgresql.Driver
  SPRING_DATASOURCE_HIKARI_MAXIMUM_POOL_SIZE: '5'
  SPRING_DATASOURCE_HIKARI_MINIMUM_IDLE: '1'
  SPRING_SQL_INIT_PLATFORM: postgres
  SPRING_SQL_INIT_MODE: never
  SPRING_JPA_HIBERNATE_DDL_AUTO: update