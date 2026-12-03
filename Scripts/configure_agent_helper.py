#!/usr/bin/env python3
"""Add the `taskfold-mcp` helper (Phase 11.6) to the Xcode project without rewriting unrelated targets.

The helper is a command-line tool target built from TaskfoldMCP/main.swift plus Taskfold/Agents/MCPProtocol.swift, and
copied into Taskfold.app/Contents/MacOS. The app target also compiles every file in Taskfold/Agents. Safe to run twice.
"""
from pathlib import Path
import hashlib, json, re, subprocess, os

ROOT = Path(__file__).resolve().parent.parent
project = ROOT / 'Taskfold.xcodeproj/project.pbxproj'
if os.environ.get('TASKFOLD_AGENT_HELPER', '1') == '0': raise SystemExit(0)
source = project.read_text()
objects = json.loads(subprocess.check_output(['plutil', '-convert', 'json', '-o', '-', str(project)]))['objects']
if any(row.get('isa') == 'PBXNativeTarget' and row.get('name') == 'taskfold-mcp' for row in objects.values()):
    raise SystemExit(0)

def uid(name): return hashlib.sha256(('taskfold-agent-helper:' + name).encode()).hexdigest()[:24].upper()
lines = []
def add(key, value): lines.append(f'{key} = {{ {value} }};')
def append(key, field, value):
    global source
    pattern = r'(' + re.escape(key) + r'\s*=\s*\{[^\n]*?\b' + re.escape(field) + r'\s*=\s*\()'
    source, count = re.subn(pattern, lambda m: m[1] + value + ',', source, count=1)
    if count != 1: raise RuntimeError('Could not locate ' + key + '.' + field)

def reference(path):
    existing = next((key for key, row in objects.items() if row.get('isa') == 'PBXFileReference' and row.get('path') == path), None)
    if existing: return existing
    key = uid('ref:' + path)
    add(key, f'isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "{path}"; sourceTree = "<group>";')
    return key

app_id, app = next((key, row) for key, row in objects.items() if row.get('isa') == 'PBXNativeTarget' and row.get('name') == 'Taskfold')
project_id, proj = next((key, row) for key, row in objects.items() if row.get('isa') == 'PBXProject')
app_phase = next(key for key in app['buildPhases'] if objects[key]['isa'] == 'PBXSourcesBuildPhase')

# The app compiles the whole Agents folder (socket server, runtime, tools and the shared protocol file).
agent_files = sorted(str(p.relative_to(ROOT)) for p in (ROOT / 'Taskfold/Agents').glob('*.swift'))
for path in agent_files:
    ref = reference(path)
    if not any(objects.get(key, {}).get('fileRef') == ref for key in objects[app_phase]['files']):
        build = uid('app-build:' + path); add(build, f'isa = PBXBuildFile; fileRef = {ref};')
        append(app_phase, 'files', build)
        if ref not in [c for row in objects.values() if row.get('isa') == 'PBXGroup' for c in row.get('children', [])]:
            append(proj['mainGroup'], 'children', ref)

paths = ['TaskfoldMCP/main.swift', 'Taskfold/Agents/MCPProtocol.swift']
refs = [reference(path) for path in paths]
builds = []
for path, ref in zip(paths, refs):
    build = uid('tool-build:' + path); add(build, f'isa = PBXBuildFile; fileRef = {ref};'); builds.append(build)
product = uid('product'); target = uid('target'); phase = uid('sources'); framework = uid('frameworks'); config_list = uid('config-list')
add(product, 'isa = PBXFileReference; explicitFileType = "compiled.mach-o.executable"; path = taskfold-mcp; sourceTree = BUILT_PRODUCTS_DIR;')
add(phase, 'isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (' + ','.join(builds) + ',); runOnlyForDeploymentPostprocessing = 0;')
add(framework, 'isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;')
configs = []
for name in ['Debug', 'Release']:
    config = uid('config:' + name); configs.append(config)
    settings = {'PRODUCT_NAME': 'taskfold-mcp', 'SKIP_INSTALL': 'YES', 'SWIFT_VERSION': '5.0', 'ENABLE_HARDENED_RUNTIME': 'YES',
                'GENERATE_INFOPLIST_FILE': 'NO', 'SDKROOT': 'macosx', 'MACOSX_DEPLOYMENT_TARGET': '15.0', 'CODE_SIGN_STYLE': 'Automatic'}
    add(config, 'isa = XCBuildConfiguration; name = ' + name + '; buildSettings = { ' + ' '.join(f'{key} = {json.dumps(str(value))};' for key, value in settings.items()) + ' };')
add(config_list, 'isa = XCConfigurationList; buildConfigurations = (' + ','.join(configs) + ',); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;')
add(target, f'isa = PBXNativeTarget; buildConfigurationList = {config_list}; buildPhases = ({phase},{framework},); buildRules = (); dependencies = (); name = taskfold-mcp; productName = taskfold-mcp; productReference = {product}; productType = "com.apple.product-type.tool";')
proxy = uid('proxy'); dep = uid('dependency'); embed = uid('embed'); embed_build = uid('embed-build')
add(proxy, f'isa = PBXContainerItemProxy; containerPortal = {project_id}; proxyType = 1; remoteGlobalIDString = {target}; remoteInfo = "taskfold-mcp";')
add(dep, f'isa = PBXTargetDependency; target = {target}; targetProxy = {proxy};')
add(embed_build, f'isa = PBXBuildFile; fileRef = {product}; settings = {{ ATTRIBUTES = (CodeSignOnCopy,); }};')
# dstSubfolderSpec 6 is the Executables folder: Taskfold.app/Contents/MacOS.
add(embed, f'isa = PBXCopyFilesBuildPhase; buildActionMask = 2147483647; dstPath = ""; dstSubfolderSpec = 6; files = ({embed_build},); name = "Embed MCP Helper"; runOnlyForDeploymentPostprocessing = 0;')
append(app_id, 'buildPhases', embed); append(app_id, 'dependencies', dep); append(project_id, 'targets', target)
append(proj['productRefGroup'], 'children', product)
group = uid('group'); add(group, f'isa = PBXGroup; children = ({refs[0]},); name = TaskfoldMCP; sourceTree = "<group>";'); append(proj['mainGroup'], 'children', group)
source = source.replace('}; rootObject', '\n' + '\n'.join(lines) + '\n}; rootObject', 1)
project.write_text(source)
subprocess.run(['plutil', '-lint', str(project)], check=True, stdout=subprocess.DEVNULL)
