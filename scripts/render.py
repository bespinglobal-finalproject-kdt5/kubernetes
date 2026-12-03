"""Render the four environment-specific deployment files from Terraform JSON."""
import json
import sys
from pathlib import Path

import yaml


ROOT = Path(__file__).resolve().parents[1]
settings = json.load(sys.stdin)
db = settings["db"]
fields = ("cluster_name", "region", "vpc_id", "lbc_role", "ca_role", "prefix_list", "certificate_arn")
for key in fields:
    if not isinstance(settings.get(key), str) or not settings[key].strip():
        raise ValueError(f"Missing Terraform output: {key}")
subnets = settings["subnet_ids"]
if not isinstance(subnets, list) or len(set(subnets)) < 2 or not all(subnets):
    raise ValueError("The internal ALB needs two distinct application subnets")
if not db.get("host") or not db.get("port") or not db.get("name"):
    raise ValueError("Incomplete RDS connection output")


def read(path):
    return list(yaml.safe_load_all((ROOT / path).read_text()))


def write(path, docs):
    target = ROOT / "rendered" / path
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(yaml.safe_dump_all(docs, sort_keys=False))


gateway_path = "networking/internal/gateway.yaml"
gateway = read(gateway_path)
spec = next(d["spec"] for d in gateway if d["kind"] == "LoadBalancerConfiguration")
spec["loadBalancerSubnets"] = [{"identifier": subnet} for subnet in subnets]
spec["securityGroupPrefixes"] = [settings["prefix_list"]]
spec["listenerConfigurations"][0]["defaultCertificate"] = settings["certificate_arn"]
write(gateway_path, gateway)

db_path = "apps/was/db-config.yaml"
config = read(db_path)
config[0]["data"]["SPRING_DATASOURCE_URL"] = (
    f"jdbc:postgresql://{db['host']}:{db['port']}/{db['name']}?sslmode=require"
)
write(db_path, config)

lbc_path = "addons/aws-load-balancer-controller/values.yaml"
lbc = read(lbc_path)
lbc[0].update(clusterName=settings["cluster_name"], region=settings["region"], vpcId=settings["vpc_id"])
lbc[0]["serviceAccount"]["annotations"]["eks.amazonaws.com/role-arn"] = settings["lbc_role"]
write(lbc_path, lbc)

ca_path = "addons/cluster-autoscaler/values.yaml"
ca = read(ca_path)
ca[0]["awsRegion"] = settings["region"]
ca[0]["autoDiscovery"]["clusterName"] = settings["cluster_name"]
ca[0]["rbac"]["serviceAccount"]["annotations"]["eks.amazonaws.com/role-arn"] = settings["ca_role"]
write(ca_path, ca)
