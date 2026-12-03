#!/usr/bin/env python3
"""Regenerates Taskfold.xcodeproj/project.pbxproj.

All sources and resources belong to this repository. Run after adding app or widget files.
"""
import hashlib, os, pathlib

ROOT = pathlib.Path(__file__).resolve().parent.parent
TEAM = "3UZ4C73FM2"

def uid(name):
    return hashlib.md5(name.encode()).hexdigest()[:24].upper()

app_sources = sorted(str(p.relative_to(ROOT)) for p in (ROOT / "Taskfold").rglob("*.swift"))
app_resources = ["Taskfold/Assets.xcassets", "Taskfold/Backend.plist", "Taskfold/TaskfoldIcon.icon", "Taskfold/Legal/AppAuth-LICENSE.txt", "Taskfold/Resources/complete.wav", "Taskfold/Resources/Fonts/Fraunces-SemiBold.ttf", "Taskfold/Resources/Fonts/Fraunces24pt-SemiBold.ttf", "Taskfold/Resources/Fonts/Fraunces-OFL.txt"]
# The Fraunces fonts must be in the generated project too: isolated test hosts, test_mac.sh and make_dmg.sh all regenerate it,
# and without these three entries every screen title silently falls back to SF.
test_sources = sorted(str(p.relative_to(ROOT)) for p in (ROOT / "TaskfoldUITests").rglob("*.swift"))
widget_sources = sorted(str(p.relative_to(ROOT)) for p in (ROOT / "TaskfoldWidgets").rglob("*.swift")) + ["Taskfold/Core/PreservingJSON.swift", "Taskfold/Core/WidgetActions.swift", "Taskfold/Core/FocusWidget.swift", "Taskfold/Core/ProjectPulseWidget.swift", "Taskfold/Core/SystemControls.swift"]
# Set TASKFOLD_WIDGETS=0 to leave the widget extension out (for example while App Groups cannot be provisioned).
WIDGETS = os.environ.get("TASKFOLD_WIDGETS", "1") != "0" and widget_sources
other_files = ["Taskfold/Info.plist", "Taskfold/Taskfold.entitlements", "Taskfold/Taskfold-Distribution.entitlements"] + (["TaskfoldWidgets/Info.plist", "TaskfoldWidgets/TaskfoldWidgets.entitlements"] if WIDGETS else [])

def file_type(path):
    if path.endswith(".swift"): return "sourcecode.swift"
    if path.endswith(".xcassets"): return "folder.assetcatalog"
    if path.endswith(".icon"): return "folder.icon"
    if path.endswith(".wav"): return "audio.wav"
    if path.endswith(".plist"): return "text.plist.xml"
    if path.endswith(".entitlements"): return "text.plist.entitlements"
    return "text"

lines = ["// !$*UTF8*$!", "{ archiveVersion = 1; classes = {}; objectVersion = 56; objects = {"]
refs = {}
def add_ref(path):
    if path in refs: return refs[path]
    rid = uid("ref:" + path)
    refs[path] = rid
    name = os.path.basename(path)
    extra = f' name = "{name}";' if path.startswith("$(") else ""
    lines.append(f'{rid} = {{ isa = PBXFileReference; lastKnownFileType = {file_type(path)};{extra} path = "{path}"; sourceTree = "<group>"; }};')
    return rid
def add_build(path, scope=""):
    bid = uid("build:" + scope + path)
    lines.append(f"{bid} = {{ isa = PBXBuildFile; fileRef = {refs[path]}; }};")
    return bid

for p in app_sources + app_resources + test_sources + other_files + (widget_sources if WIDGETS else []): add_ref(p)
# The native calendar authorizer imports AppAuthCore on both platforms.
# Regeneration must retain the exact package dependency, not just its Swift sources.
auth_package = uid("package:AppAuth")
auth_product = uid("package-product:AppAuthCore")
auth_build = uid("package-build:AppAuthCore")
lines.append(f'{auth_package} = {{ isa = XCRemoteSwiftPackageReference; repositoryURL = "https://github.com/openid/AppAuth-iOS.git"; requirement = {{ kind = exactVersion; version = 3.0.0; }}; }};')
lines.append(f'{auth_product} = {{ isa = XCSwiftPackageProductDependency; package = {auth_package}; productName = AppAuthCore; }};')
lines.append(f'{auth_build} = {{ isa = PBXBuildFile; productRef = {auth_product}; }};')
app_source_builds = [add_build(p) for p in app_sources]
app_resource_builds = [add_build(p) for p in app_resources]
test_source_builds = [add_build(p) for p in test_sources]
widget_source_builds = [add_build(p, "widgets:") for p in widget_sources] if WIDGETS else []

app_product = uid("product:app"); test_product = uid("product:tests"); widget_product = uid("product:widgets")
lines.append(f'{app_product} = {{ isa = PBXFileReference; explicitFileType = wrapper.application; path = Taskfold.app; sourceTree = BUILT_PRODUCTS_DIR; }};')
lines.append(f'{test_product} = {{ isa = PBXFileReference; explicitFileType = wrapper.cfbundle; path = TaskfoldUITests.xctest; sourceTree = BUILT_PRODUCTS_DIR; }};')
if WIDGETS:
    lines.append(f'{widget_product} = {{ isa = PBXFileReference; explicitFileType = "wrapper.app-extension"; path = TaskfoldWidgets.appex; sourceTree = BUILT_PRODUCTS_DIR; }};')
    embed_widget = uid("build:embed:widgets")
    lines.append(f'{embed_widget} = {{ isa = PBXBuildFile; fileRef = {widget_product}; settings = {{ ATTRIBUTES = (RemoveHeadersOnCopy,); }}; }};')

def group(name, children, gid=None):
    gid = gid or uid("group:" + name)
    lines.append(f'{gid} = {{ isa = PBXGroup; children = ({",".join(children)},); name = "{name}"; sourceTree = "<group>"; }};')
    return gid

products = group("Products", [app_product, test_product] + ([widget_product] if WIDGETS else []))
widgets_group = group("TaskfoldWidgets", [refs[p] for p in widget_sources if p.startswith("TaskfoldWidgets/")] + [refs["TaskfoldWidgets/Info.plist"], refs["TaskfoldWidgets/TaskfoldWidgets.entitlements"]]) if WIDGETS else None
core = group("Core", [refs[p] for p in app_sources if p.startswith("Taskfold/Core/")])
views = group("Views", [refs[p] for p in app_sources if p.startswith("Taskfold/Views/")])
app_group = group("Taskfold", [refs[p] for p in app_sources if p.startswith("Taskfold/") and not p.startswith(("Taskfold/Views/", "Taskfold/Core/"))] + [core, views] + [refs[p] for p in app_resources] + [refs[p] for p in other_files if p.startswith("Taskfold/")])
tests_group = group("TaskfoldUITests", [refs[p] for p in test_sources])
main_group = group("Root", [app_group, tests_group] + ([widgets_group] if WIDGETS else []) + [products], uid("group:main"))

app_sources_phase = uid("phase:app:sources"); app_res_phase = uid("phase:app:resources"); app_fw_phase = uid("phase:app:frameworks")
test_sources_phase = uid("phase:test:sources")
lines.append(f'{app_sources_phase} = {{ isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ({",".join(app_source_builds)},); runOnlyForDeploymentPostprocessing = 0; }};')
lines.append(f'{app_res_phase} = {{ isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ({",".join(app_resource_builds)},); runOnlyForDeploymentPostprocessing = 0; }};')
lines.append(f'{app_fw_phase} = {{ isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = ({auth_build},); runOnlyForDeploymentPostprocessing = 0; }};')
lines.append(f'{test_sources_phase} = {{ isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ({",".join(test_source_builds)},); runOnlyForDeploymentPostprocessing = 0; }};')
widget_sources_phase = uid("phase:widgets:sources"); widget_fw_phase = uid("phase:widgets:frameworks"); embed_phase = uid("phase:app:embed")
if WIDGETS:
    lines.append(f'{widget_sources_phase} = {{ isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ({",".join(widget_source_builds)},); runOnlyForDeploymentPostprocessing = 0; }};')
    lines.append(f'{widget_fw_phase} = {{ isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; }};')
    # Embed Foundation Extensions: dstSubfolderSpec 13 is the PlugIns folder of the app bundle.
    lines.append(f'{embed_phase} = {{ isa = PBXCopyFilesBuildPhase; buildActionMask = 2147483647; dstPath = ""; dstSubfolderSpec = 13; files = ({embed_widget},); name = "Embed Foundation Extensions"; runOnlyForDeploymentPostprocessing = 0; }};')

common = f'SDKROOT = macosx; MACOSX_DEPLOYMENT_TARGET = 15.0; SWIFT_VERSION = 5.0; CLANG_ENABLE_MODULES = YES; REGISTER_APP_GROUPS = YES; DEVELOPMENT_TEAM = {TEAM}; CODE_SIGN_STYLE = Automatic; ENABLE_USER_SCRIPT_SANDBOXING = YES; COMBINE_HIDPI_IMAGES = YES; DEAD_CODE_STRIPPING = YES;'
app_common = ('TASKFOLD_GOOGLE_CALENDAR_CLIENT_ID = ""; TASKFOLD_MICROSOFT_CALENDAR_CLIENT_ID = ""; TASKFOLD_GOOGLE_CALENDAR_CALLBACK_SCHEME = "$(PRODUCT_BUNDLE_IDENTIFIER).calendar.google"; PRODUCT_NAME = Taskfold; PRODUCT_BUNDLE_IDENTIFIER = com.dbakp.taskfold.mac; GENERATE_INFOPLIST_FILE = NO; INFOPLIST_FILE = Taskfold/Info.plist; '
              'CODE_SIGN_ENTITLEMENTS = Taskfold/Taskfold.entitlements; ENABLE_HARDENED_RUNTIME = YES; ASSETCATALOG_COMPILER_APPICON_NAME = TaskfoldIcon; '
              'ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME = AccentColor; CURRENT_PROJECT_VERSION = 3; MARKETING_VERSION = 1.2.0; SWIFT_EMIT_LOC_STRINGS = YES; '
              'ENABLE_PREVIEWS = YES; LD_RUNPATH_SEARCH_PATHS = "$(inherited) @executable_path/../Frameworks"; ')
test_common = 'PRODUCT_NAME = TaskfoldUITests; PRODUCT_BUNDLE_IDENTIFIER = com.dbakp.taskfold.mac.uitests; GENERATE_INFOPLIST_FILE = YES; TEST_TARGET_NAME = Taskfold; '
widget_common = ('SWIFT_ACTIVE_COMPILATION_CONDITIONS = "$(inherited) TASKFOLD_WIDGET_EXTENSION"; APPLICATION_EXTENSION_API_ONLY = YES; PRODUCT_NAME = TaskfoldWidgets; PRODUCT_BUNDLE_IDENTIFIER = com.dbakp.taskfold.mac.widgets; GENERATE_INFOPLIST_FILE = NO; INFOPLIST_FILE = TaskfoldWidgets/Info.plist; '
                 'CODE_SIGN_ENTITLEMENTS = TaskfoldWidgets/TaskfoldWidgets.entitlements; ENABLE_HARDENED_RUNTIME = YES; SKIP_INSTALL = YES; CURRENT_PROJECT_VERSION = 3; MARKETING_VERSION = 1.2.0; '
                 'LD_RUNPATH_SEARCH_PATHS = "$(inherited) @executable_path/../Frameworks @executable_path/../../../../Frameworks"; ')

def config(name, settings):
    cid = uid("config:" + name)
    lines.append(f"{cid} = {{ isa = XCBuildConfiguration; name = {name.split(':')[1]}; buildSettings = {{ {settings} }}; }};")
    return cid
def config_list(name, ids):
    lid = uid("configlist:" + name)
    lines.append(f'{lid} = {{ isa = XCConfigurationList; buildConfigurations = ({",".join(ids)},); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; }};')
    return lid

project_configs = config_list("project", [config("project:Debug", common + ' SWIFT_OPTIMIZATION_LEVEL = "-Onone"; SWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG; DEBUG_INFORMATION_FORMAT = dwarf; ONLY_ACTIVE_ARCH = YES;'),
                                         config("project:Release", common + ' SWIFT_OPTIMIZATION_LEVEL = "-O"; DEBUG_INFORMATION_FORMAT = "dwarf-with-dsym";')])
app_configs = config_list("app", [config("app:Debug", app_common), config("app:Release", app_common)])
test_configs = config_list("test", [config("test:Debug", test_common), config("test:Release", test_common)])
widget_configs = config_list("widgets", [config("widgets:Debug", widget_common), config("widgets:Release", widget_common)]) if WIDGETS else None

app_target = uid("target:app"); test_target = uid("target:test"); widget_target = uid("target:widgets"); project_id = uid("project")
proxy = uid("proxy"); dependency = uid("dependency"); widget_proxy = uid("proxy:widgets"); widget_dependency = uid("dependency:widgets")
lines.append(f'{proxy} = {{ isa = PBXContainerItemProxy; containerPortal = {project_id}; proxyType = 1; remoteGlobalIDString = {app_target}; remoteInfo = Taskfold; }};')
lines.append(f'{dependency} = {{ isa = PBXTargetDependency; target = {app_target}; targetProxy = {proxy}; }};')
if WIDGETS:
    lines.append(f'{widget_proxy} = {{ isa = PBXContainerItemProxy; containerPortal = {project_id}; proxyType = 1; remoteGlobalIDString = {widget_target}; remoteInfo = TaskfoldWidgets; }};')
    lines.append(f'{widget_dependency} = {{ isa = PBXTargetDependency; target = {widget_target}; targetProxy = {widget_proxy}; }};')
    lines.append(f'{widget_target} = {{ isa = PBXNativeTarget; buildConfigurationList = {widget_configs}; buildPhases = ({widget_sources_phase},{widget_fw_phase},); buildRules = (); dependencies = (); name = TaskfoldWidgets; productName = TaskfoldWidgets; productReference = {widget_product}; productType = "com.apple.product-type.app-extension"; }};')
app_phases = f"{app_sources_phase},{app_fw_phase},{app_res_phase}," + (f"{embed_phase}," if WIDGETS else "")
app_dependencies = f"{widget_dependency}," if WIDGETS else ""
lines.append(f'{app_target} = {{ packageProductDependencies = ({auth_product},); isa = PBXNativeTarget; buildConfigurationList = {app_configs}; buildPhases = ({app_phases}); buildRules = (); dependencies = ({app_dependencies}); name = Taskfold; productName = Taskfold; productReference = {app_product}; productType = "com.apple.product-type.application"; }};')
lines.append(f'{test_target} = {{ isa = PBXNativeTarget; buildConfigurationList = {test_configs}; buildPhases = ({test_sources_phase},); buildRules = (); dependencies = ({dependency},); name = TaskfoldUITests; productName = TaskfoldUITests; productReference = {test_product}; productType = "com.apple.product-type.bundle.ui-testing"; }};')
lines.append(f'{project_id} = {{ packageReferences = ({auth_package},); isa = PBXProject; attributes = {{ BuildIndependentTargetsInParallel = YES; LastUpgradeCheck = 2600; TargetAttributes = {{ {app_target} = {{ DevelopmentTeam = {TEAM}; }}; {test_target} = {{ DevelopmentTeam = {TEAM}; TestTargetID = {app_target}; }}; {widget_target} = {{ DevelopmentTeam = {TEAM}; }}; }}; }}; buildConfigurationList = {project_configs}; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; hasScannedForEncodings = 0; knownRegions = (en,Base,); mainGroup = {main_group}; productRefGroup = {products}; projectDirPath = ""; projectRoot = ""; targets = ({app_target},{test_target},{(widget_target + ",") if WIDGETS else ""}); }};')
lines.append(f"}}; rootObject = {project_id}; }}")

out = ROOT / "Taskfold.xcodeproj" / "project.pbxproj"
out.parent.mkdir(parents=True, exist_ok=True)
out.write_text("\n".join(lines) + "\n")

scheme = f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion = "2600" version = "1.7">
   <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting = "YES" buildForRunning = "YES" buildForProfiling = "YES" buildForArchiving = "YES" buildForAnalyzing = "YES">
            <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{app_target}" BuildableName = "Taskfold.app" BlueprintName = "Taskfold" ReferencedContainer = "container:Taskfold.xcodeproj"/>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
         <TestableReference skipped = "NO" parallelizable = "NO">
            <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{test_target}" BuildableName = "TaskfoldUITests.xctest" BlueprintName = "TaskfoldUITests" ReferencedContainer = "container:Taskfold.xcodeproj"/>
         </TestableReference>
      </Testables>
   </TestAction>
   <LaunchAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle = "0" useCustomWorkingDirectory = "NO" ignoresPersistentStateOnLaunch = "NO" debugDocumentVersioning = "YES" debugServiceExtension = "internal" allowLocationSimulation = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{app_target}" BuildableName = "Taskfold.app" BlueprintName = "Taskfold" ReferencedContainer = "container:Taskfold.xcodeproj"/>
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction buildConfiguration = "Release" shouldUseLaunchSchemeArgsEnv = "YES" savedToolIdentifier = "" useCustomWorkingDirectory = "NO" debugDocumentVersioning = "YES">
      <BuildableProductRunnable runnableDebuggingMode = "0">
         <BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "{app_target}" BuildableName = "Taskfold.app" BlueprintName = "Taskfold" ReferencedContainer = "container:Taskfold.xcodeproj"/>
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction buildConfiguration = "Debug"/>
   <ArchiveAction buildConfiguration = "Release" revealArchiveInOrganizer = "YES"/>
</Scheme>
'''
scheme_path = ROOT / "Taskfold.xcodeproj" / "xcshareddata" / "xcschemes" / "Taskfold.xcscheme"
scheme_path.parent.mkdir(parents=True, exist_ok=True)
scheme_path.write_text(scheme)
print(f"wrote {out} with {len(app_sources)} app sources, {len(test_sources)} test sources")

# Keep the independently owned share extension in regenerated release projects.
import subprocess, sys
subprocess.run([sys.executable, str(ROOT / "Scripts/configure_share_extension.py")], check=True)
# The taskfold-mcp helper for AI agents (Phase 11.6): a command-line target copied into Contents/MacOS.
subprocess.run([sys.executable, str(ROOT / "Scripts/configure_agent_helper.py")], check=True)
