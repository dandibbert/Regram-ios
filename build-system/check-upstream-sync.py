#!/usr/bin/env python3
"""Static preflight checker after merging upstream into Reza.

Catches common upstream-sync and Swift 6.4 (-warnings-as-errors) regressions
before spending remote Bazel CI time:
1. Newly added/modified switches in upstream diffs that touch Regram-extended
   enums without handling Regram cases, and switches in Reza / MARK: Regram
   blocks missing newly added upstream enum cases.
2. Public protocol requirements (without extension defaults), removed
   symbols/tags, and @MainActor annotations in upstream diffs that affect
   Reza or MARK: Regram code.
3. High-confidence Swift compiler hazards in Reza / MARK: Regram code (e.g.
   reassigning a local `let`, unused `popViewController(animated:)`).

Optionally chains existing offline verification scripts with `--run-existing`.
"""
import argparse
from dataclasses import dataclass, field
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]

ENUM_DECL_RE = re.compile(
    r'^\s*(public\s+|internal\s+|private\s+|fileprivate\s+|indirect\s+)*enum\s+([A-Za-z_][A-Za-z0-9_]*)\b'
)
PROTO_DECL_RE = re.compile(r'^\s*(public\s+|internal\s+|private\s+|fileprivate\s+)*protocol\s+([A-Za-z_][A-Za-z0-9_]*)\b')
EXT_DECL_RE = re.compile(r'^\s*(?:public\s+|internal\s+|private\s+|fileprivate\s+)?extension\s+([A-Za-z_][A-Za-z0-9_]*)\b')
CASE_LINE_RE = re.compile(r'^\s*(?:indirect\s+)?case\s+(.+)$')
IMPORT_RE = re.compile(r'^\s*import\s+([A-Za-z_][A-Za-z0-9_]*)', re.MULTILINE)
SWITCH_RE = re.compile(r'\bswitch\b')
CASE_PREFIX_RE = re.compile(r'^\s*case\b(.*)$')
DEFAULT_STMT_RE = re.compile(r'^\s*(?:@unknown\s+)?default\s*:')
LET_DECL_RE = re.compile(r'^\s*let\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?::[^=]+)?=')
VAR_DECL_RE = re.compile(r'^\s*var\s+([A-Za-z_][A-Za-z0-9_]*)\b')
ASSIGN_RE = re.compile(r'^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=[^=]')
STATIC_TAG_RE = re.compile(r'^\s*(public\s+|internal\s+)?static\s+let\s+([A-Za-z_][A-Za-z0-9_]*)\b')
PROTO_REQ_RE = re.compile(r'^\s*(?:var|func)\s+([A-Za-z_][A-Za-z0-9_]*)')
MAINACTOR_FUNC_RE = re.compile(r'@MainActor\b.*?\bfunc\s+([A-Za-z_][A-Za-z0-9_]*)\b')
HUNK_NEW_RE = re.compile(r'^@@ [^ ]+ \+(\d+)(?:,(\d+))? @@')
FAST_MASK_RE = re.compile(r'(#+"""[\s\S]*?"""#+|"""[\s\S]*?"""|"[^"\n\\]*(?:\\.[^"\n\\]*)*"|//[^\n]*|/\*[\s\S]*?\*/)')

GENERIC_ENUM_NAMES = {
    'Action', 'Case', 'CodingKeys', 'Content', 'Direction', 'Entry', 'Error',
    'Event', 'Footer', 'Header', 'Icon', 'Id', 'Info', 'Item', 'Key', 'Kind',
    'Mode', 'Option', 'Reason', 'Reference', 'Result', 'Row', 'Section',
    'Source', 'State', 'Status', 'Step', 'Style', 'Type', 'Value',
}
COMMON_CASE_NAMES = {
    'always', 'automatic', 'both', 'cancel', 'copy', 'custom', 'dark', 'default',
    'delete', 'done', 'edit', 'empty', 'enabled', 'error', 'forward', 'hidden',
    'idle', 'image', 'info', 'invalid', 'light', 'loading', 'mainLink', 'manage',
    'message', 'more', 'never', 'none', 'normal', 'other', 'pin', 'photo',
    'remove', 'reply', 'search', 'send', 'settings', 'share', 'small', 'summary',
    'system', 'text', 'title', 'unknown', 'unpin', 'video', 'voice', 'voiceCalls',
}

OFFLINE_CHECKS = [
    ['python3', 'build-system/ci/test_versioning.py'],
    ['python3', 'build-system/ci/test_release.py'],
    ['python3', 'build-system/check-reza-retention.py'],
    ['python3', 'Reza/RGChatHistoryProcessing/Tests/run-filtered-mention-checks.py'],
    ['python3', 'Reza/RGSimpleSettings/Tests/run-tab-selection-checks.py'],
    ['python3', 'Reza/RGGTranslate/Tests/run-summary-checks.py'],
]


@dataclass
class Finding:
    severity: str  # 'error' or 'warning'
    category: str
    path: str
    line: int
    message: str


@dataclass
class EnumInfo:
    name: str
    path: str
    module: str
    is_public: bool
    regram_cases: set = field(default_factory=set)
    standard_cases: set = field(default_factory=set)


@dataclass
class UpstreamSignals:
    diff_range: str = ''
    changed_swift_hunks: dict = field(default_factory=dict)  # rel_path -> list[(start, end)]
    added_upstream_enums: list = field(default_factory=list)  # list[EnumInfo]
    removed_cases_or_tags: dict = field(default_factory=dict)  # (module, symbol) -> source_file
    added_protocol_reqs: list = field(default_factory=list)  # (module, proto_name, req_name, source_file)
    added_mainactor_funcs: dict = field(default_factory=dict)  # (module, func_name) -> source_file


def run_git(repo_root: Path, args: list) -> str:
    res = subprocess.run(
        ['git', '-C', str(repo_root)] + args,
        capture_output=True,
        text=True,
        check=False,
    )
    if res.returncode != 0:
        raise RuntimeError(f'git {" ".join(args)} failed: {res.stderr.strip()}')
    return res.stdout


def module_name_for_path(rel_path: str) -> str:
    """Infer Bazel/Swift module name for a repo-relative Swift file path."""
    parts = Path(rel_path).parts
    if len(parts) >= 2 and parts[0] == 'Reza':
        return parts[1]
    if 'Sources' in parts:
        idx = parts.index('Sources')
        if idx > 0:
            return parts[idx - 1]
    if len(parts) >= 2 and parts[0] == 'submodules':
        return parts[1]
    if len(parts) >= 2 and parts[0] == 'Telegram':
        return parts[1]
    return ''


def batch_git_show(repo_root: Path, ref: str, rel_paths: list) -> dict:
    """Fetch multiple blobs at <ref>:<path> in one `git cat-file --batch` invocation."""
    if not rel_paths:
        return {}
    specs = '\n'.join(f'{ref}:{p}' for p in rel_paths) + '\n'
    proc = subprocess.run(
        ['git', '-C', str(repo_root), 'cat-file', '--batch'],
        input=specs.encode(),
        capture_output=True,
        check=False,
    )
    if proc.returncode != 0:
        return {}
    data = proc.stdout
    pos = 0
    results = {}
    for p in rel_paths:
        nl = data.find(b'\n', pos)
        if nl == -1:
            break
        header = data[pos:nl].decode('utf-8', errors='replace')
        pos = nl + 1
        parts = header.split()
        if len(parts) >= 2 and parts[-1] == 'missing':
            results[p] = ''
            continue
        if len(parts) < 3 or not parts[2].isdigit():
            break
        size = int(parts[2])
        results[p] = data[pos:pos + size].decode('utf-8', errors='replace')
        pos += size + 1  # skip trailing newline
    return results


def module_source_roots(rel_path: str) -> list:
    parts = Path(rel_path).parts
    if len(parts) >= 2 and parts[0] == 'Reza':
        return [str(Path('Reza') / parts[1])]
    if 'Sources' in parts:
        idx = parts.index('Sources')
        if idx > 0:
            return [str(Path(*parts[:idx + 1]))]
    return []


def file_imports(text: str) -> set:
    return set(IMPORT_RE.findall(text))


def is_module_visible(file_rel: str, imports: set, target_module: str, is_public: bool = True) -> bool:
    own_mod = module_name_for_path(file_rel)
    if target_module and own_mod == target_module:
        return True
    if not is_public:
        return False
    return bool(target_module and target_module in imports)


def strip_swift_comments_and_strings(text: str) -> str:
    """Mask Swift comments, single-line strings, and (#+) multiline strings preserving newlines."""
    if '/*' not in text:
        return FAST_MASK_RE.sub(lambda m: '\n' * m.group(0).count('\n') if '\n' in m.group(0) else ' ', text)

    out = []
    i = 0
    n = len(text)
    block_depth = 0
    in_string = False
    multiline_hashes = None
    escape = False
    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ''
        if block_depth > 0:
            if ch == '/' and nxt == '*':
                block_depth += 1
                out.append('  ')
                i += 2
            elif ch == '*' and nxt == '/':
                block_depth -= 1
                out.append('  ')
                i += 2
            elif ch == '\n':
                out.append('\n')
                i += 1
            else:
                out.append(' ')
                i += 1
            continue
        if in_string:
            if multiline_hashes is not None:
                closing = '"""' + ('#' * multiline_hashes)
                if text.startswith(closing, i):
                    in_string = False
                    multiline_hashes = None
                    out.append(' ' * len(closing))
                    i += len(closing)
                elif ch == '\n':
                    out.append('\n')
                    i += 1
                else:
                    out.append(' ')
                    i += 1
                continue
            if ch == '\n':
                in_string = False
                escape = False
                out.append('\n')
            elif escape:
                escape = False
                out.append(' ')
            elif ch == '\\':
                escape = True
                out.append(' ')
            elif ch == '"':
                in_string = False
                out.append('"')
            else:
                out.append(' ')
            i += 1
            continue
        if ch == '/' and nxt == '/':
            while i < n and text[i] != '\n':
                out.append(' ')
                i += 1
            continue
        if ch == '/' and nxt == '*':
            block_depth = 1
            out.append('  ')
            i += 2
            continue
        if ch == '#':
            j = i
            while j < n and text[j] == '#':
                j += 1
            if text.startswith('"""', j):
                in_string = True
                multiline_hashes = j - i
                total = (j - i) + 3
                out.append(' ' * total)
                i += total
                continue
        if text.startswith('"""', i):
            in_string = True
            multiline_hashes = 0
            out.append('   ')
            i += 3
            continue
        if ch == '"':
            in_string = True
            multiline_hashes = None
            out.append('"')
            i += 1
            continue
        out.append(ch)
        i += 1
    return ''.join(out)


def parse_case_names(case_rhs: str) -> list:
    """Extract case identifiers from a Swift enum `case a, b(Int), c = 1` declaration."""
    names = []
    depth = 0
    current = []
    for ch in case_rhs:
        if ch in '([':
            depth += 1
        elif ch in ')]' and depth > 0:
            depth -= 1
        elif ch == ',' and depth == 0:
            names.append(''.join(current))
            current = []
            continue
        if depth == 0:
            current.append(ch)
    names.append(''.join(current))
    result = []
    for item in names:
        head = item.split('=', 1)[0].strip()
        m = re.match(r'^`?([A-Za-z_][A-Za-z0-9_]*)`?', head)
        if m:
            result.append(m.group(1))
    return result


def extract_case_header(clean_line: str):
    """Return the pattern slice between `case` and the terminating `:` at depth 0, or None."""
    m = CASE_PREFIX_RE.match(clean_line)
    if not m:
        return None
    rest = m.group(1)
    depth = 0
    for idx, ch in enumerate(rest):
        if ch in '([{':
            depth += 1
        elif ch in ')]}' and depth > 0:
            depth -= 1
        elif ch == ':' and depth == 0:
            return rest[:idx]
    return None


def parse_switch_case_labels(case_clause: str) -> tuple:
    """Extract top-level `.caseName` identifiers in a switch `case ...:` pattern."""
    depth = 0
    items = []
    cur = []
    i = 0
    n = len(case_clause)
    while i < n:
        ch = case_clause[i]
        if ch in '([{':
            depth += 1
        elif ch in ')]}' and depth > 0:
            depth -= 1
        elif depth == 0 and case_clause.startswith('where', i) and (i == 0 or not case_clause[i - 1].isalnum()) and (i + 5 == n or not case_clause[i + 5].isalnum()):
            break
        elif depth == 0 and ch == ',':
            items.append(''.join(cur).strip())
            cur = []
            i += 1
            continue
        if depth == 0:
            cur.append(ch)
        i += 1
    items.append(''.join(cur).strip())

    labels = set()
    has_wildcard = False
    for item in items:
        if not item:
            continue
        cleaned = re.sub(r'^(?:let|var)\s+', '', item).strip()
        if cleaned in ('_', 'let _', 'var _') or re.match(r'^[a-z_][A-Za-z0-9_]*$', cleaned):
            has_wildcard = True
            continue
        m = re.match(r'^(?:[A-Za-z_][A-Za-z0-9_]*\s*)?\.([A-Za-z_][A-Za-z0-9_]*)\b', cleaned)
        if m:
            labels.add(m.group(1))
    return labels, has_wildcard


def iter_regram_swift_files(repo_root: Path) -> list:
    """Return Swift files in Reza/ plus upstream files containing MARK: Regram."""
    files = set()
    out = run_git(repo_root, ['ls-files', '--', 'Reza/**/*.swift', 'Reza/*.swift'])
    for rel in out.splitlines():
        if rel:
            files.add(rel)
    grep_out = subprocess.run(
        ['git', '-C', str(repo_root), 'grep', '-l', 'MARK: Regram', '--', '*.swift'],
        capture_output=True,
        text=True,
        check=False,
    )
    if grep_out.returncode == 0:
        for rel in grep_out.stdout.splitlines():
            if rel and not rel.startswith('third-party/'):
                files.add(rel)
    return sorted(files)


def regram_line_numbers(raw_lines: list) -> list:
    return [idx for idx, line in enumerate(raw_lines, start=1) if 'MARK: Regram' in line]


def is_near_regram_line(line_no: int, rg_lines: list, radius: int = 25) -> bool:
    return any(abs(line_no - r) <= radius for r in rg_lines)


def collect_regram_enums_and_siblings(repo_root: Path, regram_files: list) -> tuple:
    """Find Regram-extended enums plus sibling non-Regram enums in those same modules."""
    results = []
    module_roots = set()
    for rel in regram_files:
        path = repo_root / rel
        if not path.is_file():
            continue
        raw_text = path.read_text(errors='replace')
        if 'enum ' not in raw_text or ('MARK: Regram' not in raw_text and 'case rg' not in raw_text):
            continue
        raw_lines = raw_text.splitlines()
        clean_lines = strip_swift_comments_and_strings(raw_text).splitlines()
        mod = module_name_for_path(rel)
        brace_depth = 0
        enum_stack = []
        for raw, clean in zip(raw_lines, clean_lines):
            m = ENUM_DECL_RE.match(clean)
            if m and '{' in clean:
                vis = (m.group(1) or '').strip()
                is_pub = 'private' not in vis and 'fileprivate' not in vis
                enum_stack.append([m.group(2), brace_depth, is_pub, set(), set()])
            elif enum_stack and brace_depth == enum_stack[-1][1] + 1:
                cm = CASE_LINE_RE.match(clean)
                if cm:
                    is_regram_line = 'MARK: Regram' in raw
                    for cname in parse_case_names(cm.group(1)):
                        if is_regram_line or cname.startswith('rg'):
                            enum_stack[-1][3].add(cname)
                        else:
                            enum_stack[-1][4].add(cname)
            brace_depth += clean.count('{') - clean.count('}')
            while enum_stack and brace_depth <= enum_stack[-1][1]:
                name, _, is_pub, rg_cases, std_cases = enum_stack.pop()
                if rg_cases and len(std_cases) >= 3 and is_pub:
                    results.append(EnumInfo(
                        name=name,
                        path=rel,
                        module=mod,
                        is_public='public ' in raw_text,
                        regram_cases=rg_cases,
                        standard_cases=std_cases,
                    ))
                    module_roots.update(module_source_roots(rel))

    # Collect non-Regram enums within the same module roots to distinguish overlapping case subsets
    sibling_cases_by_mod = {}  # module -> list[set(case_names)]
    if module_roots:
        ls_out = run_git(repo_root, ['ls-files', '--'] + sorted(module_roots))
        regram_names = {(e.module, e.name) for e in results}
        for rel in ls_out.splitlines():
            if not rel.endswith('.swift'):
                continue
            p = repo_root / rel
            if not p.is_file():
                continue
            txt = p.read_text(errors='replace')
            if 'enum ' not in txt:
                continue
            enums, _, _ = parse_enums_and_protocols_in_file(txt)
            mod = module_name_for_path(rel)
            for ename, (is_pub, cases) in enums.items():
                if is_pub and len(cases) >= 3 and (mod, ename) not in regram_names:
                    sibling_cases_by_mod.setdefault(mod, []).append(cases)

    return results, sibling_cases_by_mod


def resolve_diff_range(repo_root: Path, base_ref: str = None, diff_range: str = None, merge_commit: str = None) -> tuple:
    """Return (old_ref, new_ref, display_range) for the upstream changes to inspect."""
    if diff_range:
        if '..' in diff_range:
            old_ref, new_ref = diff_range.split('..', 1)
            new_ref = new_ref.lstrip('.')
            return old_ref, new_ref, diff_range
        raise ValueError(f'Invalid --diff-range (expected A..B): {diff_range}')
    if base_ref:
        return base_ref, 'HEAD', f'{base_ref}..HEAD'
    if merge_commit:
        parents = run_git(repo_root, ['rev-list', '--parents', '-n', '1', merge_commit]).strip().split()
        if len(parents) < 3:
            raise ValueError(f'{merge_commit} is not a merge commit')
        mb = run_git(repo_root, ['merge-base', parents[1], parents[2]]).strip()
        return mb, parents[2], f'{mb[:10]}..{parents[2][:10]}'

    merges = run_git(repo_root, ['log', '--merges', '-n', '20', '--format=%H %P %s']).splitlines()
    for line in merges:
        parts = line.split(None, 3)
        if len(parts) >= 4 and ('upstream' in parts[3].lower() or 'sync' in parts[3].lower()):
            mb = run_git(repo_root, ['merge-base', parts[1], parts[2]]).strip()
            return mb, parts[2], f'{mb[:10]}..{parts[2][:10]}'
    if merges:
        parts = merges[0].split(None, 3)
        if len(parts) >= 3:
            mb = run_git(repo_root, ['merge-base', parts[1], parts[2]]).strip()
            return mb, parts[2], f'{mb[:10]}..{parts[2][:10]}'
    return 'HEAD~1', 'HEAD', 'HEAD~1..HEAD'


def parse_enums_and_protocols_in_file(text: str) -> tuple:
    """Extract {enum_name: (is_public, cases)}, {proto_name: (is_public, reqs)}, and {ext_name: default_members}."""
    clean_lines = strip_swift_comments_and_strings(text).splitlines()
    enums = {}
    protos = {}
    ext_defaults = {}
    brace_depth = 0
    enum_stack = []
    proto_stack = []
    ext_stack = []
    for clean in clean_lines:
        em = ENUM_DECL_RE.match(clean)
        if em and '{' in clean:
            vis = (em.group(1) or '').strip()
            is_pub = 'private' not in vis and 'fileprivate' not in vis
            enum_stack.append([em.group(2), brace_depth, is_pub, set()])
        elif enum_stack and brace_depth == enum_stack[-1][1] + 1:
            cm = CASE_LINE_RE.match(clean)
            if cm:
                for cname in parse_case_names(cm.group(1)):
                    enum_stack[-1][3].add(cname)

        pm = PROTO_DECL_RE.match(clean)
        if pm and '{' in clean:
            vis = (pm.group(1) or '').strip()
            is_pub = 'private' not in vis and 'fileprivate' not in vis
            proto_stack.append([pm.group(2), brace_depth, is_pub, set()])
        elif proto_stack and brace_depth == proto_stack[-1][1] + 1:
            rm = PROTO_REQ_RE.match(clean)
            if rm:
                proto_stack[-1][3].add(rm.group(1))

        xm = EXT_DECL_RE.match(clean)
        if xm and '{' in clean:
            ext_stack.append([xm.group(1), brace_depth, set()])
        elif ext_stack and brace_depth == ext_stack[-1][1] + 1:
            rm = PROTO_REQ_RE.match(clean)
            if rm:
                ext_stack[-1][2].add(rm.group(1))

        brace_depth += clean.count('{') - clean.count('}')
        while enum_stack and brace_depth <= enum_stack[-1][1]:
            ename, _, is_pub, cases = enum_stack.pop()
            if cases and is_pub:
                prev_pub, prev_cases = enums.get(ename, (is_pub, set()))
                enums[ename] = (prev_pub or is_pub, prev_cases | cases)
        while proto_stack and brace_depth <= proto_stack[-1][1]:
            pname, _, is_pub, reqs = proto_stack.pop()
            if reqs and is_pub:
                prev_pub, prev_reqs = protos.get(pname, (is_pub, set()))
                protos[pname] = (prev_pub or is_pub, prev_reqs | reqs)
        while ext_stack and brace_depth <= ext_stack[-1][1]:
            xname, _, defs = ext_stack.pop()
            if defs:
                ext_defaults.setdefault(xname, set()).update(defs)
    return enums, protos, ext_defaults


def is_specific_symbol(name: str) -> bool:
    if name in COMMON_CASE_NAMES or len(name) < 8:
        return False
    return any(ch.isupper() for ch in name[1:])


def extract_upstream_signals(repo_root: Path, old_ref: str, new_ref: str, display_range: str) -> UpstreamSignals:
    """Inspect Swift diffs between old_ref and new_ref for enum, protocol, tag, @MainActor, and changed hunks."""
    signals = UpstreamSignals(diff_range=display_range)
    path_filter = ['--', '*.swift', ':(exclude)third-party/*']
    diff_text = run_git(repo_root, ['diff', '-U0', old_ref, new_ref] + path_filter)
    current_file = None
    removed_candidates = {}
    added_tag_names = set()
    files_with_enum_or_proto_changes = set()
    for line in diff_text.splitlines():
        if line.startswith('+++ b/'):
            current_file = line[6:]
        elif line.startswith('--- a/'):
            continue
        elif line.startswith('@@ ') and current_file:
            hm = HUNK_NEW_RE.match(line)
            if hm:
                start = int(hm.group(1))
                count = int(hm.group(2)) if hm.group(2) is not None else 1
                if count > 0:
                    signals.changed_swift_hunks.setdefault(current_file, []).append((start, start + count - 1))
        elif line.startswith('-') and current_file:
            body = line[1:]
            cm = CASE_LINE_RE.match(body)
            if cm:
                for cname in parse_case_names(cm.group(1)):
                    removed_candidates[cname] = current_file
                files_with_enum_or_proto_changes.add(current_file)
            tm = STATIC_TAG_RE.match(body)
            if tm and ('public ' in body or 'internal ' in body):
                removed_candidates[tm.group(2)] = current_file
        elif line.startswith('+') and current_file:
            body = line[1:]
            cm = CASE_LINE_RE.match(body)
            if cm:
                for cname in parse_case_names(cm.group(1)):
                    added_tag_names.add(cname)
                files_with_enum_or_proto_changes.add(current_file)
            tm = STATIC_TAG_RE.match(body)
            if tm:
                added_tag_names.add(tm.group(2))
            if PROTO_REQ_RE.match(body) or PROTO_DECL_RE.match(body):
                files_with_enum_or_proto_changes.add(current_file)
            mm = MAINACTOR_FUNC_RE.search(body)
            if mm and 'MARK: Regram' not in body:
                fname = mm.group(1)
                if len(fname) >= 8:
                    signals.added_mainactor_funcs[(module_name_for_path(current_file), fname)] = current_file

    for sym, src in removed_candidates.items():
        if sym not in added_tag_names and is_specific_symbol(sym):
            signals.removed_cases_or_tags[(module_name_for_path(src), sym)] = src

    enum_check_files = [
        rel for rel in sorted(files_with_enum_or_proto_changes)
        if '/Tests/' not in rel and not rel.endswith('Tests.swift') and (repo_root / rel).is_file()
    ]
    old_blobs = batch_git_show(repo_root, old_ref, enum_check_files)
    for rel in enum_check_files:
        old_text = old_blobs.get(rel, '')
        new_path = repo_root / rel
        new_text = new_path.read_text(errors='replace')
        old_enums, old_protos, _ = parse_enums_and_protocols_in_file(old_text)
        new_enums, new_protos, new_ext_defaults = parse_enums_and_protocols_in_file(new_text)
        mod = module_name_for_path(rel)
        for ename, (is_pub, ncases) in new_enums.items():
            if ename in GENERIC_ENUM_NAMES or not is_pub:
                continue
            _, ocases = old_enums.get(ename, (False, set()))
            added = {c for c in (ncases - ocases) if not c.startswith('rg')}
            std_existing = {c for c in ocases if not c.startswith('rg')}
            if added and len(std_existing) >= 2:
                signals.added_upstream_enums.append(EnumInfo(
                    name=ename,
                    path=rel,
                    module=mod,
                    is_public=True,
                    regram_cases=added,
                    standard_cases=std_existing,
                ))
        for pname, (is_pub, nreqs) in new_protos.items():
            if not is_pub or pname in GENERIC_ENUM_NAMES:
                continue
            _, oreqs = old_protos.get(pname, (False, set()))
            defaults = new_ext_defaults.get(pname, set())
            for req in sorted(nreqs - oreqs - defaults):
                if not req.startswith('rg') and is_specific_symbol(req):
                    signals.added_protocol_reqs.append((mod, pname, req, rel))

    return signals


def extract_switches(clean_lines: list) -> list:
    """Return list of (start_line, end_line, top_level_case_labels, has_default) for switch statements."""
    switches = []
    brace_depth = 0
    active = []
    for idx, clean in enumerate(clean_lines, start=1):
        if active and brace_depth == active[-1]['body_depth']:
            if DEFAULT_STMT_RE.match(clean):
                active[-1]['has_default'] = True
            else:
                case_header = extract_case_header(clean)
                if case_header is not None:
                    labels, has_wildcard = parse_switch_case_labels(case_header)
                    if has_wildcard:
                        active[-1]['has_default'] = True
                    active[-1]['cases'].update(labels)
        opens = clean.count('{')
        closes = clean.count('}')
        if SWITCH_RE.search(clean) and '{' in clean:
            active.append({
                'line': idx,
                'outer_depth': brace_depth,
                'body_depth': brace_depth + 1,
                'cases': set(),
                'has_default': False,
            })
        brace_depth += opens - closes
        while active and brace_depth <= active[-1]['outer_depth']:
            item = active.pop()
            switches.append((item['line'], idx, item['cases'], item['has_default']))
    return switches


def switch_matches_enum(file_rel: str, imports: set, seen_cases: set, enum_info: EnumInfo, min_matches: int) -> bool:
    if not seen_cases:
        return False
    if not is_module_visible(file_rel, imports, enum_info.module, enum_info.is_public):
        return False
    if not (seen_cases <= (enum_info.standard_cases | enum_info.regram_cases)):
        return False
    return len(seen_cases & enum_info.standard_cases) >= min_matches


def ranges_overlap(a_start: int, a_end: int, hunks: list) -> bool:
    return any(not (a_end < h_start or a_start > h_end) for h_start, h_end in hunks)


def check_enum_switches(
    repo_root: Path,
    regram_enums: list,
    sibling_cases_by_mod: dict,
    regram_files: list,
    signals: UpstreamSignals,
) -> list:
    """Check switch exhaustiveness on newly added/modified upstream switches and Regram switches."""
    findings = []
    regram_enum_modules = {e.module for e in regram_enums if e.module}

    local_sibling_cache = {}
    regram_enum_ids = {(e.module, e.name) for e in regram_enums}

    def siblings_for_module(mod_name: str, rel_hint: str) -> list:
        if mod_name in sibling_cases_by_mod:
            return sibling_cases_by_mod[mod_name]
        if mod_name in local_sibling_cache:
            return local_sibling_cache[mod_name]
        cases_list = []
        roots = module_source_roots(rel_hint)
        if roots:
            ls_out = run_git(repo_root, ['ls-files', '--'] + roots)
            for srel in ls_out.splitlines():
                if not srel.endswith('.swift'):
                    continue
                sp = repo_root / srel
                if not sp.is_file():
                    continue
                stxt = sp.read_text(errors='replace')
                if 'enum ' not in stxt:
                    continue
                senums, _, _ = parse_enums_and_protocols_in_file(stxt)
                for ename, (is_pub, cases) in senums.items():
                    if len(cases) >= 3 and (mod_name, ename) not in regram_enum_ids:
                        cases_list.append(cases)
        local_sibling_cache[mod_name] = cases_list
        return cases_list

    # 1. Switches added/modified in upstream diff vs Regram-extended enums
    for rel, hunks in signals.changed_swift_hunks.items():
        path = repo_root / rel
        if not path.is_file():
            continue
        raw_text = path.read_text(errors='replace')
        if 'switch ' not in raw_text:
            continue
        imports = file_imports(raw_text)
        own_mod = module_name_for_path(rel)
        if own_mod not in regram_enum_modules and not (imports & regram_enum_modules):
            continue
        clean_lines = strip_swift_comments_and_strings(raw_text).splitlines()
        for start_line, end_line, seen_cases, has_default in extract_switches(clean_lines):
            if has_default or not ranges_overlap(start_line, end_line, hunks):
                continue
            for r_enum in regram_enums:
                if rel == r_enum.path:
                    continue
                if switch_matches_enum(rel, imports, seen_cases, r_enum, min_matches=min(4, len(r_enum.standard_cases))):
                    # Suppress if seen_cases matches a non-Regram enum in r_enum's module or the target's own module
                    other_sets = sibling_cases_by_mod.get(r_enum.module, []) + siblings_for_module(own_mod, rel)
                    if any(seen_cases <= sib for sib in other_sets):
                        continue
                    missing_rg = r_enum.regram_cases - seen_cases
                    if missing_rg:
                        findings.append(Finding(
                            severity='error',
                            category='enum-switch-missing-regram-case',
                            path=rel,
                            line=start_line,
                            message=(
                                f'switch on {r_enum.name} matches {sorted(seen_cases)} '
                                f'without default or Regram case(s) {sorted(missing_rg)} '
                                f'(defined in {r_enum.path})'
                            ),
                        ))

    # 2. Switches in Reza/ or explicit MARK: Regram switches vs upstream-added enum cases
    if signals.added_upstream_enums:
        upstream_enum_modules = {e.module for e in signals.added_upstream_enums if e.module}
        for rel in regram_files:
            path = repo_root / rel
            if not path.is_file():
                continue
            raw_text = path.read_text(errors='replace')
            if 'switch ' not in raw_text:
                continue
            imports = file_imports(raw_text)
            own_mod = module_name_for_path(rel)
            if own_mod not in upstream_enum_modules and not (imports & upstream_enum_modules):
                continue
            raw_lines = raw_text.splitlines()
            rg_lines = regram_line_numbers(raw_lines)
            is_reza_owned = rel.startswith('Reza/')
            clean_lines = strip_swift_comments_and_strings(raw_text).splitlines()
            for start_line, end_line, seen_cases, has_default in extract_switches(clean_lines):
                if has_default:
                    continue
                if not is_reza_owned and not any(start_line <= ln <= end_line for ln in rg_lines):
                    continue
                for u_enum in signals.added_upstream_enums:
                    if switch_matches_enum(rel, imports, seen_cases, u_enum, min_matches=min(3, len(u_enum.standard_cases))):
                        missing = u_enum.regram_cases - seen_cases
                        if missing:
                            findings.append(Finding(
                                severity='error',
                                category='enum-switch-missing-upstream-case',
                                path=rel,
                                line=start_line,
                                message=f'switch on {u_enum.name} is missing upstream-added case(s): {sorted(missing)} ({u_enum.path})',
                            ))
    return findings


def check_regram_files(repo_root: Path, regram_files: list, signals: UpstreamSignals) -> list:
    """Check Regram-owned and MARK: Regram files for protocol, tag, @MainActor, and Swift 6.4 hazards."""
    findings = []
    for rel in regram_files:
        path = repo_root / rel
        if not path.is_file():
            continue
        raw_text = path.read_text(errors='replace')
        imports = file_imports(raw_text)
        raw_lines = raw_text.splitlines()
        rg_lines = regram_line_numbers(raw_lines)
        is_reza_owned = rel.startswith('Reza/')

        need_clean = (
            is_reza_owned
            or 'MARK: Regram' in raw_text
            or any(sym in raw_text for _, sym in signals.removed_cases_or_tags)
            or any(proto in raw_text for _, proto, _, _ in signals.added_protocol_reqs)
            or any(fname in raw_text for _, fname in signals.added_mainactor_funcs)
        )
        if not need_clean:
            continue
        clean_lines = strip_swift_comments_and_strings(raw_text).splitlines()

        for (mod, sym), src in signals.removed_cases_or_tags.items():
            if sym not in raw_text or not is_module_visible(rel, imports, mod, is_public=True):
                continue
            pat = re.compile(rf'\.\b{re.escape(sym)}\b')
            for idx, clean in enumerate(clean_lines, start=1):
                if (is_reza_owned or is_near_regram_line(idx, rg_lines)) and pat.search(clean):
                    findings.append(Finding(
                        severity='warning',
                        category='removed-upstream-symbol',
                        path=rel,
                        line=idx,
                        message=f'References `.{sym}` which was removed/changed in upstream ({src})',
                    ))

        for mod, pname, req, src in signals.added_protocol_reqs:
            if pname not in raw_text or not is_module_visible(rel, imports, mod, is_public=True):
                continue
            conf_pat = re.compile(rf'\b(?:class|struct|actor)\b[^{{]*:\s*[^{{]*\b{re.escape(pname)}\b')
            for idx, clean in enumerate(clean_lines, start=1):
                if conf_pat.search(clean) and req not in raw_text:
                    findings.append(Finding(
                        severity='error',
                        category='protocol-missing-requirement',
                        path=rel,
                        line=idx,
                        message=f'Conforms to {pname} without `{req}` added by upstream in {src}',
                    ))

        for (mod, fname), src in signals.added_mainactor_funcs.items():
            if fname not in raw_text or not is_module_visible(rel, imports, mod, is_public=True):
                continue
            call_pat = re.compile(rf'\b{re.escape(fname)}\s*\(')
            for idx, clean in enumerate(clean_lines, start=1):
                if (is_reza_owned or is_near_regram_line(idx, rg_lines)) and call_pat.search(clean) and 'func ' + fname not in clean:
                    context = '\n'.join(clean_lines[max(0, idx - 8):idx])
                    if '@MainActor' not in context and 'MainActor.assumeIsolated' not in context:
                        findings.append(Finding(
                            severity='warning',
                            category='mainactor-call-audit',
                            path=rel,
                            line=idx,
                            message=f'Calls `@MainActor` `{fname}(...)` (annotated in {src}) without nearby `@MainActor`/`MainActor.assumeIsolated`',
                        ))

        findings.extend(scan_swift_hazards(rel, raw_lines, clean_lines, rg_lines))
    return findings


def scan_swift_hazards(rel: str, raw_lines: list, clean_lines: list, rg_lines: list) -> list:
    """Detect unassigned `popViewController(animated:)` and `let x` reassigned in the same scope."""
    findings = []
    is_reza_owned = rel.startswith('Reza/')
    for idx, (raw, clean) in enumerate(zip(raw_lines, clean_lines), start=1):
        if not (is_reza_owned or 'MARK: Regram' in raw):
            continue
        if '.popViewController(' in clean:
            stripped = clean.strip()
            if not (
                stripped.startswith('_ =')
                or stripped.startswith('return ')
                or '=' in stripped.split('.popViewController(', 1)[0]
                or stripped.startswith('if ')
                or stripped.startswith('guard ')
            ):
                findings.append(Finding(
                    severity='warning',
                    category='unused-popviewcontroller',
                    path=rel,
                    line=idx,
                    message='`popViewController(...)` result appears unused (`_ = ...` needed under -warnings-as-errors)',
                ))

    if is_reza_owned or rg_lines:
        brace_depth = 0
        let_scopes = {}
        switch_depths = []
        for idx, (raw, clean) in enumerate(zip(raw_lines, clean_lines), start=1):
            let_scopes = {k: d for k, d in let_scopes.items() if d <= brace_depth}
            if switch_depths and brace_depth == switch_depths[-1] and (extract_case_header(clean) is not None or DEFAULT_STMT_RE.match(clean)):
                body_depth = switch_depths[-1]
                let_scopes = {k: d for k, d in let_scopes.items() if d < body_depth}
            if SWITCH_RE.search(clean) and '{' in clean:
                switch_depths.append(brace_depth + 1)

            vm = VAR_DECL_RE.match(clean)
            if vm:
                let_scopes.pop(vm.group(1), None)

            lm = LET_DECL_RE.match(clean)
            if lm and '{' not in clean.split('=', 1)[0]:
                if not re.match(r'^\s*(?:if|guard|for|while)\b', clean):
                    let_scopes[lm.group(1)] = brace_depth
            else:
                am = ASSIGN_RE.match(clean)
                if am:
                    var_name = am.group(1)
                    if var_name in let_scopes and (is_reza_owned or is_near_regram_line(idx, rg_lines, radius=12)):
                        findings.append(Finding(
                            severity='error',
                            category='reassigned-let',
                            path=rel,
                            line=idx,
                            message=f'Reassigns local `let {var_name}` (triggers Swift compile error / Swift 6.4 assertion)',
                        ))
            brace_depth += clean.count('{') - clean.count('}')
            while switch_depths and brace_depth < switch_depths[-1]:
                switch_depths.pop()
    return findings


def run_offline_suite(repo_root: Path) -> bool:
    ok = True
    for cmd in OFFLINE_CHECKS:
        print(f'Running: {" ".join(cmd)}')
        res = subprocess.run(cmd, cwd=repo_root, check=False)
        if res.returncode != 0:
            ok = False
    return ok


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repo-root', type=Path, default=ROOT)
    parser.add_argument('--base', help='Compare <base>..HEAD as the upstream diff')
    parser.add_argument('--diff-range', help='Explicit git diff range A..B to inspect')
    parser.add_argument('--merge-commit', help='Merge commit whose upstream parent diff should be inspected')
    parser.add_argument('--run-existing', action='store_true', help='Also run existing offline Python checks')
    parser.add_argument('--json', action='store_true', help='Emit machine-readable JSON output')
    parser.add_argument('--strict', action='store_true', help='Exit non-zero on warnings as well as errors')
    args = parser.parse_args()

    repo_root = args.repo_root.resolve()
    old_ref, new_ref, display_range = resolve_diff_range(
        repo_root,
        base_ref=args.base,
        diff_range=args.diff_range,
        merge_commit=args.merge_commit,
    )
    regram_files = iter_regram_swift_files(repo_root)
    regram_enums, sibling_cases_by_mod = collect_regram_enums_and_siblings(repo_root, regram_files)
    signals = extract_upstream_signals(repo_root, old_ref, new_ref, display_range)

    findings = []
    findings.extend(check_enum_switches(repo_root, regram_enums, sibling_cases_by_mod, regram_files, signals))
    findings.extend(check_regram_files(repo_root, regram_files, signals))

    errors = [f for f in findings if f.severity == 'error']
    warnings = [f for f in findings if f.severity == 'warning']

    if args.json:
        print(json.dumps({
            'diff_range': display_range,
            'regram_files_count': len(regram_files),
            'regram_enums': [e.name for e in regram_enums],
            'changed_swift_files': len(signals.changed_swift_hunks),
            'errors': [f.__dict__ for f in errors],
            'warnings': [f.__dict__ for f in warnings],
        }, indent=2))
    else:
        print(
            f'Upstream sync preflight ({display_range}): '
            f'{len(signals.changed_swift_hunks)} upstream Swift file(s), '
            f'{len(regram_files)} Regram/patched file(s), '
            f'{len(regram_enums)} Regram-extended enum(s)'
        )
        for item in errors + warnings:
            print(f'[{item.severity.upper()}] {item.path}:{item.line} ({item.category}): {item.message}')
        print(f'Summary: {len(errors)} error(s), {len(warnings)} warning(s)')

    suite_ok = True
    if args.run_existing:
        suite_ok = run_offline_suite(repo_root)

    if errors or (args.strict and warnings) or not suite_ok:
        sys.exit(1)


if __name__ == '__main__':
    main()
