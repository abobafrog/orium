#!/usr/bin/env python3
"""Deterministic, dependency-free Xcode project generation; no machine/signing IDs."""
import argparse
import plistlib
import re
import hashlib
import json
import subprocess
from xml.sax.saxutils import quoteattr
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DEST = ROOT / "apps/ios/Zvyaz.xcodeproj"
parser=argparse.ArgumentParser(description=__doc__)
parser.add_argument('--apns-environment',choices=['development','production'])
parser.add_argument('--app-group',help='Explicit paid-team App Group identifier; default: no shared container')
parser.add_argument('--clean-signing', action='store_true', help='Generate a shareable project without retaining local signing settings')
options=parser.parse_args()
if options.app_group and not re.fullmatch(r'group\.[A-Za-z0-9.-]{1,150}',options.app_group):
    parser.error('invalid App Group identifier')
objects = {}
previous_objects = {}
existing_project = DEST / "project.pbxproj"
if existing_project.exists() and not options.clean_signing:
    # Keep signing choices the owner made in Xcode. Never export signing keys.
    previous_objects = json.loads(subprocess.check_output([
        "plutil", "-convert", "json", "-o", "-", str(existing_project)
    ]))["objects"]


def ident(name):
    return hashlib.sha256(name.encode()).hexdigest()[:24].upper()


def obj(object_name, isa, **fields):
    key = ident(object_name)
    objects[key] = dict(isa=isa, **fields)
    return key


def render(value, depth=0):
    if isinstance(value, dict):
        return "{\n" + "".join("\t" * (depth + 1) + json.dumps(k) + " = " + render(v, depth + 1) + ";\n" for k, v in value.items()) + "\t" * depth + "}"
    if isinstance(value, list):
        return "(" + ", ".join(render(v, depth + 1) for v in value) + ")"
    return json.dumps(str(value), ensure_ascii=False)


sources = ["Zvyaz/" + p.name for p in sorted((ROOT / "apps/ios/Zvyaz").glob("*.swift"))] + ["../macos/Sources/Localization.swift", "../shared/KeychainStore.swift", "../macos/Sources/SystemMetrics.swift", "../macos/Sources/NativeProcesses.swift", "../macos/Sources/MonitorRules.swift"]
refs, builds = [], []
for path in sources:
    ref = obj(path, "PBXFileReference", lastKnownFileType="sourcecode.swift", path=path, sourceTree="<group>")
    refs.append(ref)
    builds.append(obj("build:" + path, "PBXBuildFile", fileRef=ref))
assets = obj("assets", "PBXFileReference", lastKnownFileType="folder.assetcatalog", path="Zvyaz/Assets.xcassets", sourceTree="<group>")
assets_build = obj("assets-build", "PBXBuildFile", fileRef=assets)
product = obj("product", "PBXFileReference", explicitFileType="wrapper.application", path="Zvyaz.app", sourceTree="BUILT_PRODUCTS_DIR")
framework = obj("framework", "PBXFileReference", lastKnownFileType="wrapper.xcframework", path="Frameworks/ZvyazCore.xcframework", sourceTree="<group>")
framework_build = obj("framework-build", "PBXBuildFile", fileRef=framework)
package = obj("swiftterm-package", "XCRemoteSwiftPackageReference", repositoryURL="https://github.com/migueldeicaza/SwiftTerm.git", requirement=dict(kind="exactVersion", version="1.19.0"))
dependency = obj("swiftterm", "XCSwiftPackageProductDependency", package=package, productName="SwiftTerm")
dependency_build = obj("swiftterm-build", "PBXBuildFile", productRef=dependency)
source_phase = obj("source-phase", "PBXSourcesBuildPhase", buildActionMask="2147483647", files=builds, runOnlyForDeploymentPostprocessing="0")
framework_phase = obj("framework-phase", "PBXFrameworksBuildPhase", buildActionMask="2147483647", files=[framework_build, dependency_build], runOnlyForDeploymentPostprocessing="0")
resource_phase = obj("resource-phase", "PBXResourcesBuildPhase", buildActionMask="2147483647", files=[assets_build], runOnlyForDeploymentPostprocessing="0")
products = obj("products", "PBXGroup", children=[product], name="Products", sourceTree="<group>")
main_group = obj("main-group", "PBXGroup", children=refs + [assets, framework, products], sourceTree="<group>")
target_configs, project_configs = [], []
for config in ["Debug", "Release"]:
    target_configs.append(obj("target-" + config, "XCBuildConfiguration", name=config, buildSettings=dict(
        PRODUCT_NAME="Zvyaz", PRODUCT_BUNDLE_IDENTIFIER="app.zvyaz.ios", CODE_SIGN_STYLE="Automatic",
        SWIFT_VERSION="5.0", SWIFT_STRICT_CONCURRENCY="complete", SWIFT_TREAT_WARNINGS_AS_ERRORS="YES", IPHONEOS_DEPLOYMENT_TARGET="17.0",
        TARGETED_DEVICE_FAMILY="1,2", SUPPORTED_PLATFORMS="iphoneos iphonesimulator", SUPPORTS_MACCATALYST="NO",
        INFOPLIST_FILE="Zvyaz/Info.plist", GENERATE_INFOPLIST_FILE="NO", ASSETCATALOG_COMPILER_APPICON_NAME="AppIcon",
        OTHER_LDFLAGS=["$(inherited)", "-framework", "Security", "-framework", "SystemConfiguration", "-framework", "CoreFoundation", "-lresolv", "-liconv"],
        SWIFT_OPTIMIZATION_LEVEL="-Onone" if config == "Debug" else "-O",
        ENABLE_TESTABILITY="YES" if config == "Debug" else "NO"
    )))
    project_configs.append(obj("project-" + config, "XCBuildConfiguration", name=config, buildSettings=dict(SDKROOT="iphoneos", CLANG_ENABLE_MODULES="YES")))
target_config_list = obj("target-configs", "XCConfigurationList", buildConfigurations=target_configs, defaultConfigurationIsVisible="0", defaultConfigurationName="Release")
project_config_list = obj("project-configs", "XCConfigurationList", buildConfigurations=project_configs, defaultConfigurationIsVisible="0", defaultConfigurationName="Release")
target = obj("target", "PBXNativeTarget", name="Zvyaz", productName="Zvyaz", productReference=product,
             productType="com.apple.product-type.application", buildConfigurationList=target_config_list,
             buildPhases=[source_phase, framework_phase, resource_phase], dependencies=[], buildRules=[], packageProductDependencies=[dependency])

# Native UI smoke tests exercise the real Rust FFI and platform Keychain.
test_source = obj("ui-test-source", "PBXFileReference", lastKnownFileType="sourcecode.swift", path="ZvyazUITests/ZvyazUITests.swift", sourceTree="<group>")
test_build = obj("ui-test-build", "PBXBuildFile", fileRef=test_source)
test_product = obj("ui-test-product", "PBXFileReference", explicitFileType="wrapper.cfbundle", path="ZvyazUITests.xctest", sourceTree="BUILT_PRODUCTS_DIR")
objects[products]["children"].append(test_product)
objects[main_group]["children"].append(test_source)
test_configs = []
for config in ["Debug", "Release"]:
    test_configs.append(obj("ui-test-"+config,"XCBuildConfiguration",name=config,buildSettings=dict(
        PRODUCT_NAME="ZvyazUITests", PRODUCT_BUNDLE_IDENTIFIER="app.zvyaz.ui-tests", SWIFT_VERSION="5.0",
        IPHONEOS_DEPLOYMENT_TARGET="17.0", GENERATE_INFOPLIST_FILE="YES", TEST_TARGET_NAME="Zvyaz",
        TARGETED_DEVICE_FAMILY="1,2", SUPPORTED_PLATFORMS="iphoneos iphonesimulator", CODE_SIGN_STYLE="Automatic",
        SWIFT_OPTIMIZATION_LEVEL="-Onone" if config=="Debug" else "-O"
    )))
test_config_list = obj("ui-test-configs","XCConfigurationList",buildConfigurations=test_configs,defaultConfigurationIsVisible="0",defaultConfigurationName="Release")
test_phase = obj("ui-test-sources","PBXSourcesBuildPhase",buildActionMask="2147483647",files=[test_build],runOnlyForDeploymentPostprocessing="0")
proxy = obj("ui-test-proxy","PBXContainerItemProxy",containerPortal=ident("project"),proxyType="1",remoteGlobalIDString=target,remoteInfo="Zvyaz")
test_dependency = obj("ui-test-dependency","PBXTargetDependency",target=target,targetProxy=proxy)
ui_test_target = obj("ui-test-target","PBXNativeTarget",name="ZvyazUITests",productName="ZvyazUITests",productReference=test_product,
    productType="com.apple.product-type.bundle.ui-testing",buildConfigurationList=test_config_list,buildPhases=[test_phase],dependencies=[test_dependency],buildRules=[])
# Hosted unit tests verify production SwiftUI observation without network fixtures.
unit_source = obj("unit-source", "PBXFileReference", lastKnownFileType="sourcecode.swift", path="ZvyazTests/StatusObservationTests.swift", sourceTree="<group>")
unit_build = obj("unit-build", "PBXBuildFile", fileRef=unit_source)
unit_product = obj("unit-product", "PBXFileReference", explicitFileType="wrapper.cfbundle", path="ZvyazTests.xctest", sourceTree="BUILT_PRODUCTS_DIR")
objects[products]["children"].append(unit_product)
objects[main_group]["children"].append(unit_source)
unit_configs = []
for config in ["Debug", "Release"]:
    unit_configs.append(obj("unit-"+config,"XCBuildConfiguration",name=config,buildSettings=dict(
        PRODUCT_NAME="ZvyazTests", PRODUCT_BUNDLE_IDENTIFIER="app.zvyaz.unit-tests", SWIFT_VERSION="5.0",
        IPHONEOS_DEPLOYMENT_TARGET="17.0", GENERATE_INFOPLIST_FILE="YES", TARGETED_DEVICE_FAMILY="1,2",
        SUPPORTED_PLATFORMS="iphoneos iphonesimulator", CODE_SIGN_STYLE="Automatic",
        TEST_HOST="$(BUILT_PRODUCTS_DIR)/Zvyaz.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/Zvyaz", BUNDLE_LOADER="$(TEST_HOST)",
        SWIFT_OPTIMIZATION_LEVEL="-Onone" if config=="Debug" else "-O"
    )))
unit_config_list = obj("unit-configs","XCConfigurationList",buildConfigurations=unit_configs,defaultConfigurationIsVisible="0",defaultConfigurationName="Release")
unit_phase = obj("unit-sources","PBXSourcesBuildPhase",buildActionMask="2147483647",files=[unit_build],runOnlyForDeploymentPostprocessing="0")
unit_target = obj("unit-target","PBXNativeTarget",name="ZvyazTests",productName="ZvyazTests",productReference=unit_product,
    productType="com.apple.product-type.bundle.unit-test",buildConfigurationList=unit_config_list,buildPhases=[unit_phase],dependencies=[test_dependency],buildRules=[])
for config in target_configs + test_configs + unit_configs:
    objects[config]["buildSettings"]["ARCHS[sdk=iphonesimulator*]"] = "arm64"
    old_settings = previous_objects.get(config, {}).get("buildSettings", {})
    for key in ["DEVELOPMENT_TEAM", "PRODUCT_BUNDLE_IDENTIFIER", "CODE_SIGN_STYLE", "CODE_SIGN_IDENTITY", "PROVISIONING_PROFILE_SPECIFIER"]:
        if key in old_settings:
            objects[config]["buildSettings"][key] = old_settings[key]
# Local ActivityKit extension: no APNs entitlement or shared secrets/container.
activity_product=obj("activity-product","PBXFileReference",explicitFileType="wrapper.app-extension",path="ORIUMActivity.appex",sourceTree="BUILT_PRODUCTS_DIR")
objects[products]["children"].append(activity_product)
activity_builds=[]
for path in ["../macos/Sources/Localization.swift","Zvyaz/ConnectionActivityAttributes.swift","Zvyaz/ConnectionWidgetSnapshot.swift","ORIUMActivity/ORIUMActivity.swift","ORIUMActivity/ORIUMConnectionWidget.swift"]:
    ref=ident(path) if path in sources else obj(path,"PBXFileReference",lastKnownFileType="sourcecode.swift",path=path,sourceTree="<group>")
    if path not in sources: objects[main_group]["children"].append(ref)
    activity_builds.append(obj("activity-build:"+path,"PBXBuildFile",fileRef=ref))
activity_configs=[]
for config in ["Debug","Release"]:
    settings=dict(PRODUCT_NAME="ORIUMActivity",PRODUCT_BUNDLE_IDENTIFIER="app.zvyaz.ios.activity",CODE_SIGN_STYLE="Automatic",SWIFT_VERSION="5.0",SWIFT_STRICT_CONCURRENCY="complete",SWIFT_TREAT_WARNINGS_AS_ERRORS="YES",IPHONEOS_DEPLOYMENT_TARGET="17.0",TARGETED_DEVICE_FAMILY="1,2",SUPPORTED_PLATFORMS="iphoneos iphonesimulator",INFOPLIST_FILE="ORIUMActivity/Info.plist",GENERATE_INFOPLIST_FILE="NO",SKIP_INSTALL="YES",APPLICATION_EXTENSION_API_ONLY="YES",SWIFT_OPTIMIZATION_LEVEL="-Onone" if config=="Debug" else "-O")
    settings["ARCHS[sdk=iphonesimulator*]"]="arm64"
    team=objects[ident("target-"+config)]["buildSettings"].get("DEVELOPMENT_TEAM")
    if team: settings["DEVELOPMENT_TEAM"]=team
    for key in ["DEVELOPMENT_TEAM","PRODUCT_BUNDLE_IDENTIFIER","CODE_SIGN_STYLE","CODE_SIGN_IDENTITY","PROVISIONING_PROFILE_SPECIFIER"]:
        old=previous_objects.get(ident("activity-config-"+config),{}).get("buildSettings",{})
        if key in old: settings[key]=old[key]
    activity_configs.append(obj("activity-config-"+config,"XCBuildConfiguration",name=config,buildSettings=settings))
activity_config_list=obj("activity-configs","XCConfigurationList",buildConfigurations=activity_configs,defaultConfigurationIsVisible="0",defaultConfigurationName="Release")
activity_phase=obj("activity-sources","PBXSourcesBuildPhase",buildActionMask="2147483647",files=activity_builds,runOnlyForDeploymentPostprocessing="0")
activity_target=obj("activity-target","PBXNativeTarget",name="ORIUMActivity",productName="ORIUMActivity",productReference=activity_product,productType="com.apple.product-type.app-extension",buildConfigurationList=activity_config_list,buildPhases=[activity_phase],dependencies=[],buildRules=[])
activity_resources = obj("activity-resources", "PBXResourcesBuildPhase", buildActionMask="2147483647", files=[], runOnlyForDeploymentPostprocessing="0")
objects[activity_target]["buildPhases"].append(activity_resources)
for path in ["../shared/Localizable.xcstrings", "Zvyaz/InfoPlist.xcstrings"]:
    ref = obj(path, "PBXFileReference", lastKnownFileType="text.json.xcstrings", path=path, sourceTree="<group>")
    objects[main_group]["children"].append(ref)
    phases = [resource_phase, activity_resources] if "Localizable" in path else [resource_phase]
    for phase in phases:
        objects[phase]["files"].append(obj(phase+path, "PBXBuildFile", fileRef=ref))
activity_proxy=obj("activity-proxy","PBXContainerItemProxy",containerPortal=ident("project"),proxyType="1",remoteGlobalIDString=activity_target,remoteInfo="ORIUMActivity")
activity_dependency=obj("activity-dependency","PBXTargetDependency",target=activity_target,targetProxy=activity_proxy)
activity_embed=obj("activity-embed-build","PBXBuildFile",fileRef=activity_product,settings=dict(ATTRIBUTES=["RemoveHeadersOnCopy"]))
activity_embed_phase=obj("activity-embed","PBXCopyFilesBuildPhase",buildActionMask="2147483647",dstPath="",dstSubfolderSpec="13",files=[activity_embed],name="Embed App Extensions",runOnlyForDeploymentPostprocessing="0")
objects[target]["dependencies"].append(activity_dependency)
objects[target]["buildPhases"].append(activity_embed_phase)
# Optional paid-team capabilities are explicit, never silently enabled for Personal Team.
for configs,relative,is_app in [(target_configs,'Zvyaz',True),(activity_configs,'ORIUMActivity',False)]:
    entitlements={}
    if is_app and options.apns_environment: entitlements['aps-environment']=options.apns_environment
    if options.app_group: entitlements['com.apple.security.application-groups']=[options.app_group]
    path=ROOT/'apps/ios'/relative/'Capabilities.generated.entitlements'
    path.write_bytes(plistlib.dumps(entitlements))
    for config in configs:
        settings=objects[config]['buildSettings']
        settings['ORIUM_WIDGET_APP_GROUP']=options.app_group or ''
        if entitlements: settings['CODE_SIGN_ENTITLEMENTS']=relative+'/Capabilities.generated.entitlements'
        if is_app and options.apns_environment:
            settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS']=['$(inherited)','ORIUM_APNS_ENABLED']
project = obj("project", "PBXProject", attributes=dict(LastUpgradeCheck="2720",TargetAttributes={ui_test_target:dict(TestTargetID=target)}), buildConfigurationList=project_config_list,
              compatibilityVersion="Xcode 14.0", developmentRegion="en", knownRegions=["en", "ru", "Base"],
              mainGroup=main_group, productRefGroup=products, projectDirPath="", projectRoot="", targets=[target,ui_test_target,unit_target,activity_target], packageReferences=[package])
DEST.mkdir(exist_ok=True, parents=True)
(DEST / "project.pbxproj").write_text("// !$*UTF8*$!\n" + render(dict(archiveVersion="1", classes={}, objectVersion="56", objects=objects, rootObject=project)) + "\n")
scheme_dir = DEST / "xcshareddata/xcschemes"
scheme_dir.mkdir(parents=True, exist_ok=True)
reference = f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{target}" BuildableName="Zvyaz.app" BlueprintName="Zvyaz" ReferencedContainer="container:Zvyaz.xcodeproj"/>'
test_reference = f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{ui_test_target}" BuildableName="ZvyazUITests.xctest" BlueprintName="ZvyazUITests" ReferencedContainer="container:Zvyaz.xcodeproj"/>'
unit_reference = f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{unit_target}" BuildableName="ZvyazTests.xctest" BlueprintName="ZvyazTests" ReferencedContainer="container:Zvyaz.xcodeproj"/>'
host_tool_action = quoteattr('set -eu\n: "${BUILD_DIR:?Missing Xcode build directory}"\nbash "$PROJECT_DIR/../../scripts/prepare-swiftterm-host-tool.sh" "$BUILD_DIR/../.." "$CONFIGURATION"\n')
(scheme_dir / "Zvyaz.xcscheme").write_text(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2600" version="1.3">
<BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><PreActions><ExecutionAction ActionType="Xcode.IDEStandardExecutionActionsCore.ExecutionActionType.ShellScriptAction"><ActionContent title="Prepare pinned SwiftTerm macOS host tool" scriptText={host_tool_action}><EnvironmentBuildable>{reference}</EnvironmentBuildable></ActionContent></ExecutionAction></PreActions><BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">{reference}</BuildActionEntry></BuildActionEntries></BuildAction>
<TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES"><Testables><TestableReference skipped="NO">{test_reference}</TestableReference><TestableReference skipped="NO">{unit_reference}</TestableReference></Testables></TestAction>
<LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0">{reference}</BuildableProductRunnable></LaunchAction>
<ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES"><BuildableProductRunnable runnableDebuggingMode="0">{reference}</BuildableProductRunnable></ProfileAction>
<AnalyzeAction buildConfiguration="Debug"/><ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
''')
print(DEST)
