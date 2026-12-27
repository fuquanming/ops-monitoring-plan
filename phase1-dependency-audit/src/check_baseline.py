#!/usr/bin/env python3
"""检查 phase1 文件是否偏离建立时的源码基线。只读，不修改源码。"""
from __future__ import annotations
import argparse
import hashlib
import json
import sys
from pathlib import Path

# 默认排除分析草稿目录：docs/temp/ 不属于 phase1 代码/配置资产，避免干扰基线漂移判断。
DEFAULT_EXCLUDED_PREFIXES = ("docs/temp/",)


def is_excluded(rel: str, excluded_prefixes: tuple[str, ...]) -> bool:
    """判断相对路径是否命中排除前缀（目录前缀按目录边界匹配）。"""
    for prefix in excluded_prefixes:
        clean = prefix.rstrip("/")
        if rel == clean or rel.startswith(clean + "/"):
            return True
    return False


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def create_baseline(source: Path, excluded_prefixes: tuple[str, ...] = DEFAULT_EXCLUDED_PREFIXES) -> dict:
    root = source.resolve()
    files = {}
    for path in sorted(p for p in root.rglob("*") if p.is_file()):
        rel = path.relative_to(root).as_posix()
        if is_excluded(rel, excluded_prefixes):
            continue
        files[rel] = {"size": path.stat().st_size, "sha256": sha256(path)}
    return {"schema_version": 1, "description": "phase1 源码资产初始快照；用于检测文件新增、删除和内容变化（默认排除 docs/temp/）。",
            "file_count": len(files), "files": files}


def compare(source: Path, baseline_file: Path, excluded_prefixes: tuple[str, ...] = DEFAULT_EXCLUDED_PREFIXES) -> dict:
    baseline = json.loads(baseline_file.read_text(encoding="utf-8"))
    old_files = {name: meta for name, meta in baseline["files"].items() if not is_excluded(name, excluded_prefixes)}
    current = create_baseline(source, excluded_prefixes)
    new_files = current["files"]
    added = sorted(set(new_files) - set(old_files))
    removed = sorted(set(old_files) - set(new_files))
    changed = sorted(name for name in set(old_files) & set(new_files)
                     if old_files[name]["sha256"] != new_files[name]["sha256"])
    return {"status": "PASS" if not (added or removed or changed) else "DRIFT",
            "baseline_file_count": len(old_files), "current_file_count": len(new_files),
            "excluded_prefixes": list(excluded_prefixes),
            "added": added, "removed": removed, "changed": changed}


def main() -> int:
    parser = argparse.ArgumentParser(description="只读检查 phase1 文件基线是否发生变化（默认排除 docs/temp/）")
    parser.add_argument("--source", required=True, type=Path)
    parser.add_argument("--baseline", required=True, type=Path)
    parser.add_argument("--exclude-prefix", action="append", default=[],
                        help="额外排除的目录前缀（可重复；默认已排除 docs/temp/）")
    args = parser.parse_args()
    excluded = DEFAULT_EXCLUDED_PREFIXES + tuple(args.exclude_prefix)
    try:
        result = compare(args.source, args.baseline, excluded)
        print(json.dumps(result, ensure_ascii=False, indent=2))
        return 0 if result["status"] == "PASS" else 1
    except Exception as exc:
        print(f"基线检查失败：{exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
