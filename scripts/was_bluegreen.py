# 운영 색상 판별, PR 검사, 비중 교체
import re
import subprocess
import sys
from pathlib import Path
import yaml

# 원본 Gateway에서 현재 운영 색상을 읽고, 두 Deployment 중 반대쪽만 선택한다.
gateway = "networking/internal/gateway.yaml"
colors = ("blue", "green")
files = {c: f"apps/was/deployment-{c}.yaml" for c in colors}

def require(ok, message):
    if not ok:
        raise SystemExit(message)

# 현재 작업 파일 대신 지정한 Git 커밋에 저장된 내용을 읽는다.
def read(ref, path):
    return subprocess.check_output(["git", "show", f"{ref}:{path}"]).decode()

# 여러 YAML 문서 중 petclinic API를 처리하는 HTTPRoute 하나를 찾는다.
def active(text):
    route, = [d for d in yaml.safe_load_all(text) if d and
              d["kind"] == "HTTPRoute" and
              d["metadata"]["name"] == "petclinic-internal" and
              d["metadata"]["namespace"] == "petclinic"]
    rule, = [r for r in route["spec"]["rules"] if any(
        m.get("path", {}).get("value") == "/petclinic/api"
        for m in r.get("matches", []))]
    refs = rule["backendRefs"]
    require(len(refs) == 2 and all(
        r["port"] == 9966 and r.get("kind", "Service") == "Service"
        and r.get("namespace", "petclinic") == "petclinic" for r in refs),
        "Service 또는 포트 확인 필요")

    # 두 Service가 100/0 또는 0/100인 경우에만 운영 색상을 반환한다.
    w = {r["name"]: r["weight"] for r in refs}
    for c in colors:
        if w == {"was-" + k: 100 if k == c else 0 for k in colors}:
            return c
    raise SystemExit("100/0 또는 0/100만 허용")

# Deployment 이름은 색상마다 다르지만 내부 컨테이너 이름은 양쪽 모두 was다.
def image(ref, color):
    d = yaml.safe_load(read(ref, files[color]))
    require(d["metadata"]["name"] == "was-" + color, "Deployment 이름 불일치")
    container, = [x for x in d["spec"]["template"]["spec"]["containers"]
                  if x["name"] == "was"]
    return container["image"]

# 100은 0으로, 0은 100으로 바꾼다.
def flip(text):
    result, count = re.subn(r"(?m)^( *weight: +)(100|0)(?= *(?:#.*)?$)",
        lambda m: m[1] + str(100 - int(m[2])), text)
    require(count == 2 and active(result) != active(text), "두 비중만 변경 가능")
    return result

# base는 변경 전, head는 변경 후 커밋이다.
mode, base, head = sys.argv[1:]
text = read(base, gateway)
live = active(text)
target = "green" if live == "blue" else "blue"
new = read(head, gateway)
changed = {c for c in colors if image(base, c) != image(head, c)}
paths = subprocess.check_output(
    ["git", "diff", "--name-only", base, head], text=True).splitlines()
require(live not in changed, "운영 이미지 변경 금지")

# Blue 또는 Green 이미지가 변경된 경우에만 실행 => 이미지 변경과 인프라 설정 변경을 분리하기 위해 넣음
if changed:

    # 변경된 파일이 대기 환경의 Deployment 한 개뿐인지 확인
    require(paths == [files[target]], "이미지 PR에는 대기 Deployment만 허용")

    # 변경 전 Deployment 파일 전체 내용
    old = read(base, files[target])

    # 기존 이미지 주소 (예: v6)
    previous = image(base, target)

    # 신규 이미지 주소 (예: v7)
    expected = image(head, target)

     # 지정된 GHCR 저장소의 v숫자 형식인지 확인
    require(re.fullmatch(r"ghcr\.io/bespinglobal-finalproject-kdt5/petclinic-was:v[0-9]+", expected),
            "게시된 WAS v숫자 태그 필요")
    require(old.count(previous) == 1 and
            old.replace(previous, expected) == read(head, files[target]),
            "이미지 주소 한 곳만 변경 가능")

# 전환 PR은 원본의 비중 두 줄만 바뀐 경우에 통과시킨다.
if active(new) != live:
    require(paths == [gateway] and new == flip(text), "두 비중만 변경 가능")

# 아래 출력 순서는 verify_was.sh의 인수 순서와 같아야 한다.
if mode == "prepare":
    require(changed == {target}, "대기 이미지 단독 변경이 아님")
    print(target, expected, live)
# 검증 성공 후 별도 작업에서 실행한다. 실제 EKS에는 직접 쓰지 않는다.
elif mode == "promote":
    require(changed == {target}, "검증 대상 이미지가 없음")
    require(Path(gateway).read_text() == new, "Gateway 작업본 변경 감지")
    Path(gateway).write_text(flip(new))
elif mode != "check":
    raise SystemExit("실행 모드 확인 필요")