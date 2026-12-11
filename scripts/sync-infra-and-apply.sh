#!/usr/bin/env bash
set -euo pipefail
umask 077

# 스크립트 위치를 기준으로 배포 루트에서 템플릿을 읽는다.
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
export AWS_PAGER="" AWS_CLI_AUTO_PROMPT=off

exec python3 - "$@" <<'PYTHON'
import argparse
import hashlib
import io
import json
import os
import re
import stat
import subprocess
import sys
import tempfile
from pathlib import Path

try:
    from ruamel.yaml import YAML
    from ruamel.yaml.error import YAMLError
except ImportError:
    sys.exit("ruamel.yaml이 필요합니다. Ubuntu 패키지: python3-ruamel.yaml")

REGION = "ap-northeast-2"
ACCOUNT = "723926525504"
CONTEXT = "petclinic-prod-eks"
PREFIX = "/petclinic/prod/kubernetes"
NAMESPACE = "petclinic"
DB_KEY = "SPRING_DATASOURCE_URL"
DB_HASH = "petclinic.io/ssm-db-url-sha256"
ROLE = "eks.amazonaws.com/role-arn"
ALB_TYPE = "loadbalancerconfigurations.gateway.k8s.aws/petclinic-internal-alb"
KUBE = ["kubectl", "--context", CONTEXT, "-n", NAMESPACE]
HELM = ["helm", "--kube-context", CONTEXT, "-n", "kube-system"]
AWS = ["aws", "--region", REGION, "--output", "json"]
SSM_KEYS = {
    "CLUSTER_NAME": "eks/cluster-name",
    "SERVICE_VPC_ID": "network/vpc-id",
    "SUBNET_IDS": "gateway/subnet-ids",
    "CLOUDFRONT_PREFIX_LIST_ID": "gateway/prefix-list-id",
    "SEOUL_ALB_CERTIFICATE_ARN": "gateway/certificate-arn",
    "LBC_ROLE_ARN": "controllers/lbc-role-arn",
    "CA_ROLE_ARN": "controllers/ca-role-arn",
    # [변경] : 재구축된 Proxy·계정·Role을 SSM에서 읽어 RDS 직접 접속으로 되돌아가지 않게 한다.
    "RDS_PROXY_ENDPOINT": "db/proxy-host",
    "RDS_PROXY_USER": "db/proxy-user",
    "WAS_PROXY_ROLE_ARN": "workloads/was-role-arn",
    "AWS_REGION": "aws/region",
    "RDS_PORT": "db/port",
    "RDS_DB_NAME": "db/name",
}
LBC_FILE = Path("addons/aws-load-balancer-controller/values.yaml")
CA_FILE = Path("addons/cluster-autoscaler/values.yaml")
DB_FILE = Path("apps/was/db-config.yaml")
GATEWAY_FILE = Path("networking/internal/gateway.yaml")
LBC_FIELDS = (("clusterName",), ("vpcId",), ("serviceAccount", "annotations", ROLE))
CA_FIELDS = (("autoDiscovery", "clusterName"), ("rbac", "serviceAccount", "annotations", ROLE))
# [변경] : IAM URL과 드라이버를 함께 동기화해 서로 다른 드라이버 설정이 섞이지 않게 한다.
DB_FIELDS = (("data", DB_KEY), ("data", "SPRING_DATASOURCE_DRIVER_CLASS_NAME"))
# [변경] : ServiceAccount의 Role ARN도 재구축된 인프라 값으로 갱신한다.
SA_FILE = Path("apps/was/serviceaccount.yaml")
SA_FIELDS = (("metadata", "annotations", ROLE),)
FILES = (LBC_FILE, CA_FILE, DB_FILE, SA_FILE, GATEWAY_FILE)
PLACEHOLDER = re.compile(r"\$\{([A-Za-z_][A-Za-z_0-9]*)\}")


def run(command, *, read=False, stdin=None):
    result = subprocess.run(command, input=stdin, text=True, stdout=subprocess.PIPE if read else None)
    if result.returncode:
        raise RuntimeError(f"{command[0]} 실행 실패 (종료 코드 {result.returncode})")
    return result.stdout


def read_json(command):
    return json.loads(run(command, read=True))


def get_parameters():
    # 기존 관리 EC2 정책에서 사용하던 ssm:GetParameter로 각 키를 조회한다.
    params = {}
    for variable, key in SSM_KEYS.items():
        path = f"{PREFIX}/{key}"
        value = read_json(AWS + ["ssm", "get-parameter", "--name", path])["Parameter"]["Value"]
        if not re.fullmatch(r"[A-Za-z0-9._:/+=,@-]+", value) or value == "None":
            raise ValueError(f"비어 있거나 잘못된 SSM 값: {path}")
        params[variable] = value

    # [변경] : 다른 사용자·리전으로 잘못 연결되는 SSM 입력을 적용 전에 거부한다.
    if params["RDS_PROXY_USER"] != "petclinic_app" or params["AWS_REGION"] != REGION:
        raise ValueError("WAS Proxy 사용자 또는 리전이 검토된 설정과 다릅니다.")
    subnets = params["SUBNET_IDS"].split(",")
    if len(subnets) != 2 or len(set(subnets)) != 2 or not all(
        re.fullmatch(r"subnet-[0-9a-f]+", subnet) for subnet in subnets
    ):
        raise ValueError("gateway/subnet-ids에 서로 다른 서브넷 ID 2개가 필요합니다.")
    params["APP_SUBNET_2A"], params["APP_SUBNET_2C"] = subnets
    if not params["RDS_PORT"].isdigit() or not 1 <= int(params["RDS_PORT"]) <= 65535:
        raise ValueError("db/port에는 1~65535 사이의 포트가 필요합니다.")
    if params["CLUSTER_NAME"] != CONTEXT:
        raise ValueError("SSM의 eks/cluster-name이 운영 EKS와 일치하지 않습니다.")
    return params


def confirm_target():
    identity = read_json(AWS + ["sts", "get-caller-identity"])
    if identity["Account"] != ACCOUNT:
        raise ValueError("AWS 계정이 운영 계정과 일치하지 않습니다.")
    cluster = read_json(AWS + ["eks", "describe-cluster", "--name", CONTEXT])["cluster"]
    config = read_json(KUBE + ["config", "view", "--minify", "-o", "json"])
    if config["clusters"][0]["cluster"]["server"] != cluster["endpoint"]:
        raise ValueError("kubeconfig의 EKS API 주소가 운영 EKS와 일치하지 않습니다.")


def load_documents(files, parser):
    documents = {}
    for path, text in files.items():
        docs = list(parser.load_all(text))
        count = 3 if path == GATEWAY_FILE else 1
        if len(docs) != count or not all(isinstance(doc, dict) for doc in docs):
            raise ValueError(f"예상 YAML 문서 수 또는 형식이 다릅니다: {path}")
        documents[path] = docs

    for path, expected in (
        (DB_FILE, [("v1", "ConfigMap", "was-db-config")]),
        # [변경] : 템플릿이 다른 계정·namespace를 덮어쓰지 않도록 리소스 신원을 검증한다.
        (SA_FILE, [("v1", "ServiceAccount", "was-proxy-iam")]),
        (GATEWAY_FILE, [
            ("gateway.k8s.aws/v1", "LoadBalancerConfiguration", "petclinic-internal-alb"),
            ("gateway.networking.k8s.io/v1", "Gateway", "petclinic-internal"),
            ("gateway.networking.k8s.io/v1", "HTTPRoute", "petclinic-internal"),
        ]),
    ):
        actual = [(doc["apiVersion"], doc["kind"], doc["metadata"]["name"]) for doc in documents[path]]
        if actual != expected or any(doc["metadata"]["namespace"] != NAMESPACE for doc in documents[path]):
            raise ValueError(f"예상 리소스 종류, 이름 또는 네임스페이스가 다릅니다: {path}")
    return documents


def render(params):
    rendered = {}
    for path in FILES:
        template = path.with_suffix(".yaml.tpl")
        text = PLACEHOLDER.sub(lambda match: params[match.group(1)], template.read_text(encoding="utf-8"))
        if "${" in text:
            raise ValueError(f"치환되지 않은 변수가 있습니다: {template}")
        rendered[path] = text
    return load_documents(rendered, YAML(typ="safe"))


def field_parent(document, path):
    for key in path[:-1]:
        document = document[key]
    return document


def field_changes(current, desired, fields):
    changes = []
    for path in fields:
        key = path[-1]
        value = field_parent(desired, path)[key]
        if field_parent(current, path).get(key) != value:
            changes.append((path, value))
    return changes


def file_changes(desired):
    # [변경] : ServiceAccount를 포함한 다섯 파일을 먼저 검증하고 변경할 필드만 메모리에 준비한다.
    for path in FILES:
        if path.is_symlink() or not path.is_file():
            raise ValueError(f"기존 일반 YAML 파일이 필요합니다: {path}")
    originals = {path: path.read_bytes() for path in FILES}
    parser = YAML()
    parser.preserve_quotes = True
    parser.indent(mapping=2, sequence=4, offset=2)
    documents = load_documents({path: data.decode("utf-8") for path, data in originals.items()}, parser)
    changes = {}

    # [변경] : 기존 리소스 설정은 보존하고 새 ServiceAccount의 Role ARN도 선택적으로 갱신한다.
    for path, fields in ((LBC_FILE, LBC_FIELDS), (CA_FILE, CA_FIELDS), (DB_FILE, DB_FIELDS), (SA_FILE, SA_FIELDS)):
        target = documents[path][0]
        updates = field_changes(target, desired[path][0], fields)
        for field, value in updates:
            field_parent(target, field)[field[-1]] = value
        if updates:
            changes[path] = [".".join(field) for field, _ in updates]

    target = documents[GATEWAY_FILE][0]["spec"]
    updates = alb_fields(target, desired[GATEWAY_FILE][0]["spec"])
    if updates:
        target.update(updates)
        changes[GATEWAY_FILE] = [f"spec.{key}" for key in updates]

    replacements = {}
    for path, fields in changes.items():
        output = io.StringIO()
        parser.dump_all(documents[path], output)
        text = output.getvalue()
        if b"\r\n" in originals[path]:
            text = text.replace("\n", "\r\n")
        replacements[path] = text.encode("utf-8")
        print(f"[파일 변경] {path} / {', '.join(fields)}", flush=True)

    # [변경] : 다섯 파일 모두 저장 전 다시 파싱해 일부 파일만 잘못 저장되는 일을 막는다.
    load_documents(
        {path: replacements.get(path, originals[path]).decode("utf-8") for path in FILES},
        YAML(typ="safe"),
    )
    return originals, replacements


def overwrite_files(originals, replacements):
    staged = {}
    try:
        for path, contents in replacements.items():
            # 같은 디렉터리에서 쓰기를 끝낸 뒤 원래 파일 경로에 원자적으로 교체한다.
            with tempfile.NamedTemporaryFile(dir=path.parent, prefix=f".{path.name}.", delete=False) as temp:
                staged[path] = Path(temp.name)
                temp.write(contents)
            os.chmod(staged[path], stat.S_IMODE(path.stat().st_mode))
        for path in FILES:
            if path.is_symlink() or path.read_bytes() != originals[path]:
                raise ValueError(f"확인 중 파일이 바뀌었습니다. 다시 실행하세요: {path}")
        for path, temporary in staged.items():
            os.replace(temporary, path)
            print(f"[파일 저장] {path}", flush=True)
    finally:
        for temporary in staged.values():
            temporary.unlink(missing_ok=True)


def helm_change(release, repository, desired):
    # 차트에 이미 적용된 값과 SSM 관리 필드만 비교한다.
    metadata = read_json(HELM + ["get", "metadata", release, "-o", "json"])
    if metadata["status"] != "deployed" or metadata["chart"] != release:
        raise ValueError(f"예상 차트가 deployed 상태여야 합니다: {release}")
    version = metadata["version"]
    effective = read_json(HELM + [
        "get", "values", release, "--revision", str(metadata["revision"]), "--all", "-o", "json",
    ])
    overrides = {}

    for path, value in desired:
        node = effective
        for key in path:
            node = node.get(key, {}) if isinstance(node, dict) else {}
        if node == value:
            continue
        node = overrides
        for key in path[:-1]:
            node = node.setdefault(key, {})
        node[path[-1]] = value
        print(f"[변경] {release} / {'.'.join(path)}", flush=True)

    if not overrides:
        return None
    command = HELM + [
        "upgrade", release, release, "--repo", repository, "--version", version,
        "--reuse-values", "-f", "-", "--wait", "--timeout", "5m",
    ]
    return command, json.dumps(overrides)


def read_resource(resource):
    return read_json(KUBE + ["get", resource, "-o", "json"])


def patch(resource, change):
    return KUBE + ["patch", resource, "--type=merge", "-p", json.dumps(change)]


def https_listener(listeners):
    matches = [listener for listener in listeners if listener["protocolPort"] == "HTTPS:443"]
    if len(matches) != 1:
        raise ValueError("LoadBalancerConfiguration에 HTTPS:443 리스너 설정 1개가 필요합니다.")
    return matches[0]


def alb_fields(current, desired):
    change = {}
    current_subnets = {item["identifier"]: item for item in current.get("loadBalancerSubnets", [])}
    wanted_subnets = [item["identifier"] for item in desired["loadBalancerSubnets"]]
    if current_subnets.keys() != set(wanted_subnets):
        change["loadBalancerSubnets"] = [
            current_subnets.get(identifier, {"identifier": identifier})
            for identifier in wanted_subnets
        ]
    if set(current.get("securityGroupPrefixes", [])) != set(desired["securityGroupPrefixes"]):
        change["securityGroupPrefixes"] = desired["securityGroupPrefixes"]
    listeners = current["listenerConfigurations"]
    listener = https_listener(listeners)
    certificate = https_listener(desired["listenerConfigurations"])["defaultCertificate"]
    if listener.get("defaultCertificate") != certificate:
        listener["defaultCertificate"] = certificate
        change["listenerConfigurations"] = listeners
    return change


def gateway_change(desired):
    live = read_resource(ALB_TYPE)
    change = alb_fields(live["spec"], desired)
    if not change:
        return []
    print(f"[변경] {ALB_TYPE} / {', '.join(change)}", flush=True)
    return [patch(ALB_TYPE, {
        "metadata": {"resourceVersion": live["metadata"]["resourceVersion"]},
        "spec": change,
    })]


def database_changes(config, render_role):
    # [변경] : IAM 계정·Role·드라이버가 준비되지 않은 상태의 URL 단독 변경을 차단한다.
    # ServiceAccount·드라이버·전용 계정은 문서의 전환 절차로 먼저 함께 적용한다.
    account = read_resource("serviceaccount/was-proxy-iam")
    if account["metadata"].get("annotations", {}).get(ROLE) != render_role:
        raise ValueError("먼저 WAS ServiceAccount의 IRSA Role을 전환 절차에 맞춰 적용하세요.")
    # [변경] : 기본 WAS뿐 아니라 Blue·Green 배포도 전용 계정·IRSA 연결을 확인한다.
    deployments = read_resource("deployments")["items"]
    for item in deployments:
        if item["metadata"]["name"] not in ("was", "was-blue", "was-green"):
            continue
        spec = item["spec"]["template"]["spec"]
        env = {e["name"]: e for c in spec["containers"] if c["name"] == "was" for e in c.get("env", [])}
        if (spec.get("serviceAccountName") != "was-proxy-iam" or
                env.get("SPRING_DATASOURCE_USERNAME", {}).get("value") != "petclinic_app" or
                env.get("SPRING_DATASOURCE_PASSWORD", {}).get("value") != ""):
            raise ValueError("먼저 WAS의 IRSA·계정·비밀번호 참조를 전환 절차에 맞춰 적용하세요.")
    live = read_resource("configmap/was-db-config")
    if live["data"].get("SPRING_DATASOURCE_DRIVER_CLASS_NAME") != "software.amazon.jdbc.Driver":
        raise ValueError("먼저 IAM Wrapper 드라이버를 전환 절차에 맞춰 적용하세요.")
    targets = [item for item in deployments if item["metadata"]["name"] in ("was", "was-blue", "was-green")]
    if not targets:
        raise ValueError("전환할 기존 WAS Deployment가 없습니다.")
    url = config["data"][DB_KEY]
    fingerprint = hashlib.sha256(url.encode("utf-8")).hexdigest()
    staged = live["metadata"].get("annotations", {}).get(DB_HASH)
    commands = []
    url_changed = live["data"].get(DB_KEY) != url

    if url_changed or staged == fingerprint:
        for deployment in targets:
            containers = deployment["spec"]["template"]["spec"]["containers"]
            env_vars = next((container.get("env", []) for container in containers if container["name"] == "was"), [])
            reference = next(
                (entry.get("valueFrom", {}).get("configMapKeyRef") for entry in env_vars if entry["name"] == DB_KEY),
                None,
            )
            if not reference or reference.get("name") != "was-db-config" or reference.get("key") != DB_KEY:
                raise ValueError("WAS의 JDBC 환경변수가 was-db-config의 대상 키를 참조해야 합니다.")

    if url_changed:
        print(f"[변경] configmap/was-db-config / {DB_KEY}", flush=True)
        commands.append(patch("configmap/was-db-config", {
            "metadata": {
                "resourceVersion": live["metadata"]["resourceVersion"],
                "annotations": {DB_HASH: fingerprint},
            },
            "data": {DB_KEY: url},
        }))
    # [변경] : 공유 ConfigMap을 읽는 Blue·Green도 교체해 이전 DB 호스트가 Pod 환경변수에 남지 않게 한다.
    wait_targets = []
    if url_changed or staged == fingerprint:
        for deployment in targets:
            name = deployment["metadata"]["name"]
            deployed = deployment["spec"]["template"]["metadata"].get("annotations", {}).get(DB_HASH)
            if deployed != fingerprint:
                print(f"[변경] deployment/{name} / 새 JDBC 주소로 Pod 교체", flush=True)
                commands.append(patch("deployment/" + name, {
                    "spec": {"template": {"metadata": {"annotations": {DB_HASH: fingerprint}}}},
                }))
            wait_targets.append(name)
    return commands, wait_targets


def main():
    parser = argparse.ArgumentParser(description="PetClinic SSM 운영 변경분 적용")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--plan", action="store_true", help="기존 YAML과 운영 리소스의 변경 항목 확인")
    mode.add_argument("--apply-changed", action="store_true", help="기존 YAML 덮어쓰기 및 운영 변경분 적용")
    args = parser.parse_args()

    confirm_target()
    docs = render(get_parameters())
    originals, replacements = file_changes(docs)
    if not replacements:
        print("[확인] 기존 YAML에 덮어쓸 내용이 없습니다.", flush=True)

    helm_commands = [
        helm_change(
            release, repository, [(field, field_parent(docs[path][0], field)[field[-1]]) for field in fields],
        )
        for path, fields, release, repository in (
            (LBC_FILE, LBC_FIELDS, "aws-load-balancer-controller", "https://aws.github.io/eks-charts"),
            (CA_FILE, CA_FIELDS, "cluster-autoscaler", "https://kubernetes.github.io/autoscaler"),
        )
    ]
    gateway = gateway_change(docs[GATEWAY_FILE][0]["spec"])
    # [변경] : 최신 Role ARN을 검증 함수에 전달해 오래된 IRSA 설정에서의 적용을 거부한다.
    database, wait_was = database_changes(docs[DB_FILE][0], docs[SA_FILE][0]["metadata"]["annotations"][ROLE])
    helm_commands = [command for command in helm_commands if command]

    # 변경 예정인 Kubernetes 패치는 모두 서버에서 먼저 검증한다.
    for command in gateway + database:
        run(command + ["--dry-run=server", "-o", "name"])

    if not (helm_commands or gateway or database):
        print("[확인] 운영 EKS에 반영할 변경 사항이 없습니다.", flush=True)
    if args.plan:
        print("[미리보기 완료] 파일 저장 및 운영 반영은 --apply-changed로 실행하세요.")
        return

    if replacements:
        overwrite_files(originals, replacements)
    for command, values in helm_commands:
        run(command, stdin=values)
    for command in gateway + database:
        run(command)
    # [변경] : 주소를 변경한 모든 WAS 배포의 rollout 완료를 확인한다.
    for name in wait_was:
        run(KUBE + ["rollout", "status", "deployment/" + name, "--timeout=5m"])
    print("[완료] SSM 변경분 확인 및 적용 종료")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, KeyError, IndexError, TypeError, YAMLError) as exc:
        sys.exit(f"[오류] {exc}")
PYTHON