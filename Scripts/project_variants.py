#!/usr/bin/env python3
"""Derive a variant of the checked-in Taskfold.xcodeproj without regenerating it.

The checked-in project is the source of truth and is edited by hand. Some callers
(isolated UI-test copies, widget-free test runs, the ad hoc distribution DMG) need the
same project minus the widget and/or share extension. This removes those targets and
everything only they use (phases, build files, configurations, dependencies, product
references) with plain text edits; nothing else in the file is touched, IDs are never
reshuffled, and the scheme and Taskfold.xctestplan are not involved.

Usage: project_variants.py PROJECT_PBXPROJ [--widgets 0|1] [--share 0|1]
Rewrites PROJECT_PBXPROJ in place. Always run it on a copy or a file you restore after.
"""
import argparse
import re
from pathlib import Path

LINE = re.compile(r'^(?P<id>[0-9A-F]{24}) = \{.*\};$')
IDS = re.compile(r'[0-9A-F]{24}')


def _list(line, key):
    match = re.search(r'\b' + key + r' = \(([^)]*)\);', line)
    return IDS.findall(match.group(1)) if match else []


def _set_list(line, key, keep):
    return re.sub(r'\b' + key + r' = \(([^)]*)\);',
                  lambda m: key + ' = (' + ''.join(i + ',' for i in IDS.findall(m.group(1)) if i in keep) + ');', line, count=1)


def strip_targets(text, names):
    lines = text.split('\n')
    objects = {m.group('id'): i for i, line in enumerate(lines) if (m := LINE.match(line))}
    def line_of(oid): return lines[objects[oid]]
    drop = set()
    app_id = next(i for i in objects if 'isa = PBXNativeTarget' in line_of(i) and 'name = Taskfold;' in line_of(i))
    project_id = next(i for i in objects if 'isa = PBXProject;' in line_of(i))
    removed_targets, removed_products, removed_deps = set(), set(), set()
    for name in names:
        target = next(i for i in objects if 'isa = PBXNativeTarget' in line_of(i) and f'name = {name};' in line_of(i))
        tline = line_of(target)
        removed_targets.add(target)
        drop.add(target)
        for phase in _list(tline, 'buildPhases'):
            drop.add(phase)
            drop.update(_list(line_of(phase), 'files'))
        config_list = re.search(r'buildConfigurationList = ([0-9A-F]{24});', tline).group(1)
        drop.add(config_list)
        drop.update(_list(line_of(config_list), 'buildConfigurations'))
        removed_products.add(re.search(r'productReference = ([0-9A-F]{24});', tline).group(1))
    for oid, i in objects.items():
        line = lines[i]
        if 'isa = PBXTargetDependency' in line and re.search(r'target = ([0-9A-F]{24});', line).group(1) in removed_targets:
            removed_deps.add(oid); drop.add(oid)
            drop.add(re.search(r'targetProxy = ([0-9A-F]{24});', line).group(1))
    # Copy-files phases (Embed ... Extension) that embed a removed product.
    removed_phases = set()
    for oid, i in objects.items():
        line = lines[i]
        ref = re.search(r'fileRef = ([0-9A-F]{24});', line)
        if 'isa = PBXBuildFile' in line and ref and ref.group(1) in removed_products:
            drop.add(oid)
            for pid, pi in objects.items():
                if 'isa = PBXCopyFilesBuildPhase' in lines[pi] and oid in _list(lines[pi], 'files'):
                    removed_phases.add(pid)
    drop.update(removed_phases)
    drop.update(removed_products)
    out = []
    for i, line in enumerate(lines):
        m = LINE.match(line)
        oid = m.group('id') if m else None
        if oid in drop:
            continue
        if oid == app_id:
            keep_phases = set(_list(line, 'buildPhases')) - drop
            line = _set_list(line, 'buildPhases', keep_phases)
            line = _set_list(line, 'dependencies', set(_list(line, 'dependencies')) - removed_deps)
        elif oid == project_id:
            line = _set_list(line, 'targets', set(_list(line, 'targets')) - removed_targets)
            for t in removed_targets:
                line = re.sub(re.escape(t) + r' = \{[^{}]*\};\s*', '', line)
        elif oid is not None and 'isa = PBXGroup' in line and 'children = (' in line:
            line = _set_list(line, 'children', set(_list(line, 'children')) - removed_products)
        out.append(line)
    return '\n'.join(out)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('project', type=Path)
    parser.add_argument('--widgets', choices=('0', '1'), default='1')
    parser.add_argument('--share', choices=('0', '1'), default='1')
    args = parser.parse_args()
    names = (['TaskfoldWidgets'] if args.widgets == '0' else []) + (['TaskfoldShare'] if args.share == '0' else [])
    if not names:
        return
    text = args.project.read_text()
    result = strip_targets(text, names)
    for name in names:
        assert not re.search(r'isa = PBXNativeTarget;[^\n]*name = ' + name + ';', result) and f'{name}.appex' not in result, 'target ' + name + ' was not fully removed'
    args.project.write_text(result)


if __name__ == '__main__':
    main()
