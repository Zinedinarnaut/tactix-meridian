#!/usr/bin/env python3
"""Generate a separate, data-free iPhone animation fixture with the production indicator."""
from pathlib import Path
import hashlib, json, sys
from signing_team import signing_team

root = Path(__file__).resolve().parents[2]
output = Path(sys.argv[1] if len(sys.argv) > 1 else '/tmp/atlas-refresh-motion-preview').resolve()
objects = {}
def identifier(value): return hashlib.sha256(value.encode()).hexdigest()[:24].upper()
def quoted(value): return json.dumps(str(value))
def array(values): return '(' + ','.join(values) + ')'
def add(key, body): objects[identifier(key)] = body; return identifier(key)
def configurations(key, values):
    references = []
    for mode in ('Debug', 'Release'):
        settings = dict(values)
        settings.update(SWIFT_OPTIMIZATION_LEVEL='-Onone' if mode == 'Debug' else '-O', SWIFT_ACTIVE_COMPILATION_CONDITIONS='DEBUG' if mode == 'Debug' else '')
        references.append(add(key + mode, 'isa = XCBuildConfiguration; name = ' + mode + '; buildSettings = {' + ' '.join(k + ' = ' + quoted(v) + ';' for k, v in settings.items()) + '};'))
    return add(key + 'Configurations', 'isa = XCConfigurationList; buildConfigurations = ' + array(references) + '; defaultConfigurationIsVisible = 0; defaultConfigurationName = Debug;')

sources = [root/'iOS/Sources/Core/PhoneRefreshIndicator.swift', root/'iOS/AnimationPreviewApp/RefreshMotionPreviewApp.swift']
references, builds = [], []
for source in sources:
    reference = add('file' + str(source), 'isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = ' + quoted(source) + '; sourceTree = "<absolute>";')
    references.append(reference)
    builds.append(add('build' + str(source), 'isa = PBXBuildFile; fileRef = ' + reference + ';'))
product = add('product', 'isa = PBXFileReference; explicitFileType = wrapper.application; path = AtlasRefreshPreview.app; sourceTree = BUILT_PRODUCTS_DIR;')
products = add('products', 'isa = PBXGroup; name = Products; sourceTree = "<group>"; children = ' + array([product]) + ';')
main = add('main', 'isa = PBXGroup; sourceTree = "<group>"; children = ' + array(references + [products]) + ';')
sources_phase = add('sources', 'isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ' + array(builds) + '; runOnlyForDeploymentPostprocessing = 0;')
frameworks = add('frameworks', 'isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;')
resources = add('resources', 'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;')
settings = {'PRODUCT_NAME':'AtlasRefreshPreview', 'PRODUCT_MODULE_NAME':'AtlasRefreshPreview', 'PRODUCT_BUNDLE_IDENTIFIER':'com.ziz.atlas.refresh-motion-preview', 'SWIFT_VERSION':'5.0', 'IPHONEOS_DEPLOYMENT_TARGET':'26.0', 'SDKROOT':'iphoneos', 'SUPPORTED_PLATFORMS':'iphoneos iphonesimulator', 'TARGETED_DEVICE_FAMILY':'1', 'SUPPORTS_MACCATALYST':'NO', 'CODE_SIGN_STYLE':'Automatic', 'DEVELOPMENT_TEAM':signing_team(), 'GENERATE_INFOPLIST_FILE':'YES', 'INFOPLIST_KEY_CFBundleDisplayName':'Atlas Refresh Preview', 'INFOPLIST_KEY_UILaunchScreen_Generation':'YES', 'INFOPLIST_KEY_UIApplicationSceneManifest_Generation':'YES', 'INFOPLIST_KEY_UISupportedInterfaceOrientations':'UIInterfaceOrientationPortrait', 'CURRENT_PROJECT_VERSION':'1', 'MARKETING_VERSION':'1.0', 'LD_RUNPATH_SEARCH_PATHS':'$(inherited) @executable_path/Frameworks', 'CLANG_ENABLE_MODULES':'YES'}
target_configs = configurations('target', settings)
target = add('target', 'isa = PBXNativeTarget; name = AtlasRefreshPreview; productName = AtlasRefreshPreview; productReference = ' + product + '; productType = "com.apple.product-type.application"; buildConfigurationList = ' + target_configs + '; buildPhases = ' + array([sources_phase, frameworks, resources]) + '; buildRules = (); dependencies = ();')
project_configs = configurations('project', {'SWIFT_VERSION':'5.0', 'IPHONEOS_DEPLOYMENT_TARGET':'26.0', 'SDKROOT':'iphoneos'})
project = add('project', 'isa = PBXProject; attributes = {LastUpgradeCheck = 2720; TargetAttributes = {' + target + ' = {CreatedOnToolsVersion = 27.2; ProvisioningStyle = Automatic;};};}; buildConfigurationList = ' + project_configs + '; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; knownRegions = (en,Base); mainGroup = ' + main + '; productRefGroup = ' + products + '; projectDirPath = ""; projectRoot = ""; targets = ' + array([target]) + ';')
project_path = output/'RefreshMotionPreview.xcodeproj'
project_path.mkdir(parents=True, exist_ok=True)
(project_path/'project.pbxproj').write_text('// !$*UTF8*$!\n{archiveVersion = 1; classes = {}; objectVersion = 56; objects = {\n' + '\n'.join(k + ' = {' + v + '};' for k, v in objects.items()) + '\n}; rootObject = ' + project + '; }\n')
schemes = project_path/'xcshareddata/xcschemes'; schemes.mkdir(parents=True, exist_ok=True)
entry = '<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="' + target + '" BuildableName="AtlasRefreshPreview.app" BlueprintName="AtlasRefreshPreview" ReferencedContainer="container:RefreshMotionPreview.xcodeproj"/>'
(schemes/'AtlasRefreshPreview.xcscheme').write_text('<?xml version="1.0" encoding="UTF-8"?><Scheme LastUpgradeVersion="2720" version="1.7"><BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">' + entry + '</BuildActionEntry></BuildActionEntries></BuildAction><LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0">' + entry + '</BuildableProductRunnable></LaunchAction></Scheme>')
print(project_path)
