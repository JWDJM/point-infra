#!/usr/bin/env python3
"""overlay kustomization.yaml 의 images[name=<이미지>].newTag 만 바꾼다 (point-backend·point-frontend CI bump-infra 가 사용, #84).

usage: scripts/ci/set-image-tag.py <kustomization.yaml> <태그> <이미지 이름...>

- yq·kustomize edit 대신 줄 단위로 고친다: 둘 다 주석 정렬·flow map 띄어쓰기를 다시 써서 bump PR diff 에
  관계없는 줄이 섞이고, kustomize edit 는 newName(ACCOUNT_ID 자리표시자)까지 다시 쓴다.
- 대상 형식: top-level `images:` 블록, 항목은 `  - name: <이미지>`, 속성은 4칸 들여쓰기 (overlays/* 의 현재 형식).
- 항목이 없거나 둘 이상이면 실패한다 (조용히 넘어가지 않는다).
"""
import re
import sys

if len(sys.argv) < 4:
    sys.exit(__doc__)
f, tag, *imgs = sys.argv[1:]
lines = open(f, encoding="utf-8").read().split("\n")
starts = [i for i, l in enumerate(lines) if re.match(r"^images:", l)]
if len(starts) != 1:
    sys.exit(f"{f}: images: 블록이 {len(starts)}개")
s = starts[0]
# 다음 top-level 키 전까지가 images 블록
e = next((i for i in range(s + 1, len(lines)) if re.match(r"^[^\s#-]", lines[i])), len(lines))
for img in imgs:
    hit = [i for i in range(s + 1, e) if re.match(rf"^  - name: {re.escape(img)}(\s|$)", lines[i])]
    if len(hit) != 1:
        sys.exit(f"{f}: images[name={img}] 가 {len(hit)}개")
    i = hit[0]
    end = i + 1
    while end < e and lines[end].startswith("    "):
        end += 1
    tl = [k for k in range(i + 1, end) if re.match(r"^    newTag:", lines[k])]
    new = f'    newTag: "{tag}"'
    if tl:
        lines[tl[0]] = new
    else:
        lines.insert(end, new)
        e += 1
open(f, "w", encoding="utf-8").write("\n".join(lines))
