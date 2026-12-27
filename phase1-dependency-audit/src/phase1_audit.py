#!/usr/bin/env python3
"""Phase1 代码资产与依赖关系静态审计工具。

本工具只读取源码，不执行被审计项目中的任何脚本。
分析结果是静态线索，不等同于 Bash 的完整语义分析。
"""

from __future__ import annotations

import argparse
import json
import re
import shutil
import subprocess
import sys
from collections import Counter
from pathlib import Path
from typing import Any

SHELL_SUFFIXES = {".sh", ".bash"}
# 默认排除分析草稿目录（不属于 phase1 代码/配置资产）。
DEFAULT_EXCLUDED_PREFIXES = ("docs/temp/",)


def is_excluded(rel: str, excluded_prefixes: tuple[str, ...] = DEFAULT_EXCLUDED_PREFIXES) -> bool:
    for prefix in excluded_prefixes:
        clean = prefix.rstrip("/")
        if rel == clean or rel.startswith(clean + "/"):
            return True
    return False


FUNCTION_RE = re.compile(r"^\s*(?:function\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*(?:\(\s*\))?\s*\{")
ASSIGN_RE = re.compile(r"^\s*(?:export\s+|readonly\s+|declare\s+[^ ]*\s+|local\s+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$")
SOURCE_RE = re.compile(r"(?:^|[;&|()]\s*)(?:source|\.)\s+([^\s;]+)")
EVAL_RE = re.compile(r"\beval\b")
REDIRECT_RE = re.compile(r"(?:>>?|\btee\s+(?:-a\s+)?)(?:\s*)([^\s;&|]+)")

# 用于过滤明显不是自定义函数的 Bash 语法词和常见外部命令。
NON_FUNCTION_WORDS = set("""if then else elif fi for while until do done case esac select function time coproc
local declare typeset readonly export unset shift return exit break continue source eval
true false test command builtin exec set shopt trap read mapfile readarray printf echo
awk sed grep cut tr sort uniq head tail find xargs basename dirname date id hostname
ip ss nc curl wget docker systemctl service ufw iptables promtool sha256sum stat install
cp mv rm mkdir chmod chown ln cat tee touch mktemp flock flockname sleep timeout
getent dpkg rpm apt apt-get journalctl ps pgrep pkill df du mount umount tar gzip
""".split())

SIDE_EFFECT_COMMANDS = {
    "cp", "mv", "rm", "mkdir", "chmod", "chown", "install", "ln", "tee", "touch",
    "systemctl", "service", "ufw", "iptables", "docker", "mount", "umount", "apt",
    "apt-get", "useradd", "usermod", "groupadd", "hostnamectl", "reboot", "shutdown",
}


def read_text(path: Path) -> str:
    try:
        return path.read_text(encoding="utf-8")
    except UnicodeDecodeError:
        return path.read_text(encoding="utf-8", errors="replace")


def strip_comment(line: str) -> str:
    """保守移除行尾注释；不尝试完整解析引号/Here-doc。"""
    out = []
    quote = None
    escaped = False
    for char in line:
        if escaped:
            out.append(char)
            escaped = False
            continue
        if char == "\\":
            out.append(char)
            escaped = True
            continue
        if quote:
            out.append(char)
            if char == quote:
                quote = None
            continue
        if char in ("'", '"'):
            quote = char
            out.append(char)
        elif char == "#":
            break
        else:
            out.append(char)
    return "".join(out)


def relative(path: Path, root: Path) -> str:
    return path.relative_to(root).as_posix()


def analyze_shell_file(path: Path, root: Path) -> dict[str, Any]:
    text = read_text(path)
    lines = text.splitlines()
    functions: list[dict[str, Any]] = []
    assignments: dict[str, list[int]] = {}
    local_assignments: set[str] = set()
    source_refs: list[dict[str, Any]] = []
    eval_lines: list[int] = []
    side_effects: list[dict[str, Any]] = []
    writes: list[dict[str, Any]] = []
    external_commands: Counter[str] = Counter()
    function_names: set[str] = set()
    function_call_candidates: Counter[str] = Counter()
    function_depth = 0
    current_function = None

    for number, raw in enumerate(lines, 1):
        line = strip_comment(raw).strip()
        if not line:
            continue

        # 函数定义。仅识别常见的单行 function name() { 形式。
        match = FUNCTION_RE.match(line)
        if match:
            current_function = match.group(1)
            function_names.add(current_function)
            functions.append({"name": current_function, "line": number})
            function_depth = 1
            continue

        if EVAL_RE.search(line):
            eval_lines.append(number)

        # source / . 引用；点命令仅识别明显路径，避免误把普通单词当成文件。
        source_matches = list(re.finditer(r"\bsource\s+([^\s;]+)", line))
        source_matches += list(re.finditer(r"(?<![.\w])\.\s+((?:\$|\./|\.\./|/)[^\s;]+)", line))
        for sm in source_matches:
            target = sm.group(1).strip("'\"")
            candidate_target = target.replace("$SCRIPT_DIR/", "", 1) if target.startswith("$SCRIPT_DIR/") else target
            resolved = None
            if "$" not in candidate_target and not candidate_target.startswith("~"):
                candidate = (path.parent / candidate_target).resolve()
                try:
                    resolved = relative(candidate, root.resolve()) if candidate.is_file() else None
                except ValueError:
                    resolved = None
            source_refs.append({"line": number, "target": target, "resolved": resolved,
                                "dynamic": "$" in candidate_target or resolved is None})

        am = ASSIGN_RE.match(line)
        if am:
            name = am.group(1)
            assignments.setdefault(name, []).append(number)
            if line.startswith("local ") or line.startswith("declare ") or line.startswith("typeset "):
                local_assignments.add(name)

        # 命令行级副作用线索。该识别不覆盖所有 Bash 语法。
        tokens = re.findall(r"(?<![A-Za-z0-9_./-])([A-Za-z][A-Za-z0-9_-]*)(?=\s|$)", line)
        for token in tokens:
            if token in SIDE_EFFECT_COMMANDS:
                side_effects.append({"line": number, "command": token, "text": line[:220]})
            if token in {"awk", "sed", "grep", "curl", "wget", "docker", "systemctl", "promtool", "ip", "ss", "nc"}:
                external_commands[token] += 1

        # 重定向写入目标，变量路径会明确标记为动态。
        for wm in re.finditer(r">>{1}|>(?![=>])", line):
            tail = line[wm.end():].lstrip()
            if not tail or tail.startswith("&"):
                continue
            target_match = re.match(r"([^\s;|]+)", tail)
            if target_match:
                target = target_match.group(1).strip("'\"")
                writes.append({"line": number, "target": target, "dynamic": "$" in target or target.startswith("$(")})

        # 简化的函数调用候选：后续仅保留本文件已定义的函数名。
        for word in re.findall(r"\b([A-Za-z_][A-Za-z0-9_]*)\b", line):
            function_call_candidates[word] += 1

        # 粗略追踪函数体范围，仅用于报告“函数内非 local 赋值”的线索。
        # 不作为完整 Bash parser，遇到复杂花括号/Here-doc 时可能有偏差。
        if current_function:
            function_depth += line.count("{") - line.count("}")
            if function_depth <= 0:
                current_function = None
                function_depth = 0

    function_calls = []
    for name in sorted(function_names):
        # 定义行不计入调用；调用次数仅是词法命中次数。
        count = function_call_candidates[name] - sum(1 for f in functions if f["name"] == name)
        if count > 0:
            function_calls.append({"name": name, "lexical_hits": count})

    globals_guess = sorted(name for name in assignments if name not in local_assignments)
    return {
        "path": relative(path, root),
        "line_count": len(lines),
        "bytes": path.stat().st_size,
        "functions": functions,
        "function_call_candidates": function_calls,
        "assignments": {k: v for k, v in sorted(assignments.items())},
        "global_variable_candidates": globals_guess,
        "source_references": source_refs,
        "eval_lines": eval_lines,
        "side_effect_commands": side_effects,
        "file_write_redirections": writes,
        "external_command_counts": dict(sorted(external_commands.items())),
    }


def run_bash_syntax_check(path: Path) -> dict[str, Any]:
    bash = shutil.which("bash")
    if not bash:
        return {"status": "SKIPPED", "reason": "未找到 bash"}
    result = subprocess.run([bash, "-n", str(path)], text=True, capture_output=True)
    return {"status": "PASS" if result.returncode == 0 else "FAIL",
            "returncode": result.returncode,
            "stderr": result.stderr.strip()[:2000]}


def audit_project(source: Path, run_syntax: bool = True) -> dict[str, Any]:
    root = source.resolve()
    if not root.is_dir():
        raise ValueError(f"源码目录不存在或不是目录：{source}")

    all_files = sorted(
        p for p in root.rglob("*")
        if p.is_file()
        and not any(part in {".git", "__pycache__"} for part in p.parts)
        and not is_excluded(relative(p, root))
    )
    shell_files = [p for p in all_files if p.suffix.lower() in SHELL_SUFFIXES]
    shell_reports = [analyze_shell_file(p, root) for p in shell_files]

    # 解析静态 source 关系。未解析项保留为待人工确认，不猜测变量展开结果。
    dependency_edges = []
    unresolved = []
    for report in shell_reports:
        for ref in report["source_references"]:
            item = {"from": report["path"], "line": ref["line"], "target": ref["target"], "resolved": ref["resolved"]}
            if ref["resolved"]:
                dependency_edges.append(item)
            else:
                unresolved.append(item)

    syntax_results = []
    if run_syntax:
        syntax_results = [{"path": relative(p, root), **run_bash_syntax_check(p)} for p in shell_files]

    extension_counts = Counter(p.suffix.lower() or "[no extension]" for p in all_files)
    total_functions = sum(len(r["functions"]) for r in shell_reports)
    eval_findings = [{"path": r["path"], "lines": r["eval_lines"]} for r in shell_reports if r["eval_lines"]]
    side_effect_summary = Counter()
    for report in shell_reports:
        side_effect_summary.update(x["command"] for x in report["side_effect_commands"])

    return {
        "schema_version": 1,
        "project_root": str(root),
        "scope": "只读静态分析；不执行被审计脚本；不连接生产服务器",
        "asset_summary": {
            "total_files": len(all_files),
            "shell_files": len(shell_files),
            "total_shell_lines": sum(r["line_count"] for r in shell_reports),
            "function_definitions": total_functions,
            "extensions": dict(sorted(extension_counts.items())),
        },
        "dependency_edges": dependency_edges,
        "unresolved_source_references": unresolved,
        "risk_hints": {
            "eval_occurrences": eval_findings,
            "side_effect_command_counts": dict(sorted(side_effect_summary.items())),
        },
        "bash_syntax_checks": syntax_results,
        "shell_files": shell_reports,
        "limitations": [
            "这是基于正则和逐行扫描的静态线索，不是完整 Bash AST；复杂引号、Here-doc、命令替换和多行语法可能影响识别。",
            "函数调用次数是词法命中数，不代表真实运行次数或完整调用图。",
            "全局变量候选是赋值名称集合，不能可靠区分所有函数局部作用域、动态变量和间接引用。",
            "文件写入识别主要覆盖重定向；通过 cp/mv/install/脚本函数等方式写文件需结合副作用清单人工确认。",
            "bash -n 只检查语法，不证明脚本运行正确，也不证明生产验收通过。",
        ],
    }


def render_markdown(report: dict[str, Any]) -> str:
    summary = report["asset_summary"]
    syntax = report["bash_syntax_checks"]
    passed = sum(x["status"] == "PASS" for x in syntax)
    failed = sum(x["status"] == "FAIL" for x in syntax)
    skipped = sum(x["status"] == "SKIPPED" for x in syntax)
    lines = [
        "# phase1 代码资产与依赖关系审计报告", "",
        "> 自动生成。只读静态分析，不执行 phase1 项目脚本。", "",
        "## 1. 资产概览", "",
        f"- 文件总数：{summary['total_files']}",
        f"- Shell 文件：{summary['shell_files']}",
        f"- Shell 总行数：{summary['total_shell_lines']}",
        f"- 函数定义数（词法识别）：{summary['function_definitions']}",
        f"- Bash 语法检查：PASS {passed} / FAIL {failed} / SKIPPED {skipped}", "",
        "### 文件扩展名", "", "| 扩展名 | 数量 |", "|---|---:|",
    ]
    lines += [f"| `{ext}` | {count} |" for ext, count in summary["extensions"].items()]
    lines += ["", "## 2. 静态 source 依赖", "", "| 调用文件 | 行号 | 引用目标 | 解析结果 |", "|---|---:|---|---|"]
    for edge in report["dependency_edges"]:
        lines.append(f"| `{edge['from']}` | {edge['line']} | `{edge['target']}` | `{edge['resolved']}` |")
    if not report["dependency_edges"]:
        lines.append("| - | - | - | 未发现 |")
    lines += ["", "### 未解析引用（动态路径或目标不存在）", "", "| 调用文件 | 行号 | 引用目标 |", "|---|---:|---|"]
    for edge in report["unresolved_source_references"]:
        lines.append(f"| `{edge['from']}` | {edge['line']} | `{edge['target']}` |")
    if not report["unresolved_source_references"]:
        lines.append("| - | - | - | 无 |")
    lines += ["", "## 3. 需要人工复核的风险线索", "", "### eval", ""]
    evals = report["risk_hints"]["eval_occurrences"]
    if evals:
        for item in evals:
            lines.append(f"- `{item['path']}`：行 {', '.join(map(str, item['lines']))}")
    else:
        lines.append("- 未发现 eval 词法命中。")
    lines += ["", "### 副作用命令出现次数", "", "| 命令 | 次数 |", "|---|---:|"]
    for command, count in report["risk_hints"]["side_effect_command_counts"].items():
        lines.append(f"| `{command}` | {count} |")
    lines += ["", "## 4. 各脚本资产明细", ""]
    for item in report["shell_files"]:
        lines += [f"### `{item['path']}`", "",
                  f"- 行数：{item['line_count']}；字节：{item['bytes']}；函数定义：{len(item['functions'])}",
                  f"- 函数：{', '.join(x['name'] for x in item['functions']) or '未识别'}",
                  f"- 全局变量候选：{', '.join(item['global_variable_candidates']) or '未识别'}",
                  f"- eval 行：{', '.join(map(str, item['eval_lines'])) or '无'}",
                  f"- 静态 source：{', '.join(x['target'] for x in item['source_references']) or '无'}", ""]
    lines += ["## 5. 分析限制", ""]
    lines += [f"- {text}" for text in report["limitations"]]
    lines += ["", "## 6. 结果解释", "",
              "本报告用于建立源码结构基线和确定人工审计优先级。PASS 仅表示 Bash 语法检查通过；不代表安装、升级、卸载、回滚或运行行为通过。",
              "生产行为验证必须在隔离测试环境执行，并保留输入、输出、版本和验收证据。", ""]
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="phase1 Shell 代码资产与依赖关系只读审计")
    parser.add_argument("--source", required=True, type=Path, help="phase1 解压后的源码目录")
    parser.add_argument("--out", required=True, type=Path, help="报告输出目录")
    parser.add_argument("--skip-bash-n", action="store_true", help="跳过 bash -n 语法检查")
    args = parser.parse_args(argv)
    try:
        report = audit_project(args.source, run_syntax=not args.skip_bash_n)
        args.out.mkdir(parents=True, exist_ok=True)
        (args.out / "phase1-audit.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        (args.out / "phase1-audit.md").write_text(render_markdown(report), encoding="utf-8")
        print(f"审计完成：{args.out.resolve()}")
        print(f"文件 {report['asset_summary']['total_files']} 个；Shell {report['asset_summary']['shell_files']} 个；函数定义 {report['asset_summary']['function_definitions']} 个")
        if report["bash_syntax_checks"]:
            counts = Counter(x["status"] for x in report["bash_syntax_checks"])
            print("bash -n：" + ", ".join(f"{k}={v}" for k, v in sorted(counts.items())))
        return 0
    except Exception as exc:  # CLI 顶层错误，避免堆栈干扰一般使用者
        print(f"审计失败：{exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
