from pathlib import Path

import yaml

YAML_DIRECTORIES = ("addons", "apps", "bootstrap", "networking", "scaling")
YAML_SUFFIXES = {".yaml", ".yml"}


def find_yaml_files():
    return sorted(
        path
        for directory in YAML_DIRECTORIES
        for path in Path(directory).rglob("*")
        if path.is_file() and path.suffix in YAML_SUFFIXES
    )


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


def main():
    files = find_yaml_files()
    if not files:
        raise SystemExit("No Kubernetes YAML files found")

    errors = [error for path in files for error in check_file(path)]
    if errors:
        raise SystemExit("\n".join(errors))

    print(f"Validated {len(files)} YAML files")


if __name__ == "__main__":
    main()
