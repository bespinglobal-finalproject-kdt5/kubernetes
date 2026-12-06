import argparse
from pathlib import Path # 파일 경로를 다루는 파이썬 도구

import yaml # 워크플로에서 설치한 PyYAML

# 1. 검사할 파일 찾기
YAML_DIRECTORIES = (
    "addons",
    "apps",
    "bootstrap",
    "networking",
    "scaling",
    "argocd",
)
YAML_SUFFIXES = {".yaml", ".yml"}


# 3. main이 find_yaml_files()에 파일 목록 요청
def find_yaml_files():
    return sorted(
        path
        for directory in YAML_DIRECTORIES # 3-1. addons부터 폴더 하나씩 선택
        for path in Path(directory).rglob("*") # 3-2. 해당 폴더와 하위 폴더의 경로 찾기
        if path.is_file() and path.suffix in YAML_SUFFIXES # 실제 파일인지 확인하고 확장자로 확인 => 조건이 맞으면 목록에 넣음
    )

# 4. main이 파일 하나를 check_fule(path)
def check_file(path):
    errors = []

    try:
        documents = [
            document
            for document in yaml.safe_load_all(path.read_text(encoding="utf-8"))
            if document is not None
        ]
    except yaml.YAMLError as error:
        return [f"{path}: {error}"]

    if path.name in {"values.yaml", "values.yml"}:
        if len(documents) != 1 or not isinstance(documents[0], dict):
            errors.append(f"{path}: Helm values must contain one YAML mapping")
        return errors

    if not documents:
        errors.append(f"{path}: no Kubernetes manifests found")

    for index, document in enumerate(documents, start=1):
        if not isinstance(document, dict):
            errors.append(f"{path}: manifest {index} must be a YAML mapping")
            continue

        metadata = document.get("metadata")
        name = metadata.get("name") if isinstance(metadata, dict) else None
        fields = {
            "apiVersion": document.get("apiVersion"),
            "kind": document.get("kind"),
            "metadata.name": name,
        }
        for field, value in fields.items():
            if not isinstance(value, str) or not value.strip():
                errors.append(f"{path}: manifest {index} requires {field}")

    return errors


def find_images(files):
    # CRD의 예시나 Helm values를 이미지로 오인하지 않고 실제 Pod 설정만 읽는다.
    images = set()

    def read_document(document):
        if not isinstance(document, dict):
            return
        kind = document.get("kind")
        spec = document.get("spec", {})
        if kind == "List":
            for item in document.get("items", []):
                read_document(item)
            return
        if kind == "Pod":
            pod_spec = spec
        elif kind == "CronJob":
            pod_spec = spec.get("jobTemplate", {}).get("spec", {}).get("template", {}).get("spec", {})
        elif kind in {"Deployment", "StatefulSet", "DaemonSet", "ReplicaSet", "ReplicationController", "Job"}:
            pod_spec = spec.get("template", {}).get("spec", {})
        else:
            return
        for field in ("containers", "initContainers", "ephemeralContainers"):
            for container in pod_spec.get(field, []):
                image = container.get("image")
                if not isinstance(image, str) or not image or image.startswith("-") or any(char.isspace() for char in image):
                    raise SystemExit("Pod container requires a valid image reference")
                images.add(image)

    for path in files:
        # Helm 이미지는 chart 기본값과 values를 합쳐야 하므로 일반 매니페스트 검사와 구분한다.
        if path.name in {"values.yaml", "values.yml"}:
            continue
        for document in yaml.safe_load_all(path.read_text(encoding="utf-8")):
            read_document(document)
    return sorted(images)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--images-only", action="store_true", help="매니페스트의 실제 이미지 주소만 출력")
    args = parser.parse_args()
    files = find_yaml_files()
    if not files:
        raise SystemExit("Kubernetes YAML files are not found")

    errors = [error for path in files for error in check_file(path)]
    if errors:
        raise SystemExit("\n".join(errors))

    if args.images_only:
        # CI가 이 출력을 파일로 받아 태그나 digest를 변경하지 않고 그대로 조회한다.
        images = find_images(files)
        if not images:
            raise SystemExit("No container images found in Kubernetes manifests")
        print("\n".join(images))
    else:
        print(f"Validated {len(files)} YAML files")

# 2. main 검사 => GitHub Actions가 .py 파일을 직접 실행하면 name에 main을 넣음
# GitHub Actions가 python …/check_manifests.py처럼 이 파일을 직접 실행하면
# name에 main을 넣음 [ 참이되면 main 호출 ]
if __name__ == "__main__": 
    main()
