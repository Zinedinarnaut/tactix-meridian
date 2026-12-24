#!/usr/bin/env python3
"""Generate only the independent ctOS Browser iPhone project; no external package tools."""
from pathlib import Path
import hashlib, json, sys
from signing_team import signing_team

ROOT = Path(__file__).resolve().parents[1]
OBJECTS = {}
def ident(value): return hashlib.sha256(value.encode()).hexdigest()[:24].upper()
def quote(value): return json.dumps(str(value))
def array(values): return '(' + ','.join(values) + ')'
def add(key, body): OBJECTS[ident(key)] = body; return ident(key)
def configs(key, settings):
    refs=[]
    for mode in ('Debug','Release'):
        value=dict(settings)
        value.update(SWIFT_OPTIMIZATION_LEVEL='-Onone' if mode=='Debug' else '-O', ENABLE_TESTABILITY='YES' if mode=='Debug' else 'NO', SWIFT_ACTIVE_COMPILATION_CONDITIONS='DEBUG' if mode=='Debug' else '')
        refs.append(add(key+mode,'isa = XCBuildConfiguration; name = '+mode+'; buildSettings = {'+' '.join(k+' = '+quote(v)+';' for k,v in value.items())+'};'))
    return add(key+'config','isa = XCConfigurationList; buildConfigurations = '+array(refs)+'; defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;')

shared = ['Brand/AtlasBrand.swift','Security/EncryptedVault.swift','Security/VaultKeyStore.swift','Security/SecureVaultFiles.swift',
    'Assistant/AssistantModels.swift','Assistant/AppleAssistantClient.swift','Assistant/AssistantStore.swift',
    'Assistant/GroqAssistantClient.swift','Assistant/GroqSetupView.swift',
    'Assistant/AtlasResearch.swift','Assistant/AtlasSearch.swift','Assistant/AtlasResearchViews.swift','Assistant/AtlasCalculator.swift',
    'HomeAPI/HomeAccountModels.swift','HomeAPI/HomeAuthClient.swift','HomeAPI/HomeConnectionProfile.swift','Models/MarkdownDocument.swift','Profile/ProfileAvatarImage.swift']
for folder in ('Accounts','Sync','Import','Profiles','Google','ProfileMedia','AvatarDecorations','Assistant/Workspace'):
    shared += sorted(folder+'/'+p.name for p in (ROOT.parent/'Sources/Atlas'/folder).glob('*.swift'))
shared = [p for p in shared if not p.startswith('ProfileMedia/Mac')]
sources = sorted(str(p.relative_to(ROOT)) for p in (ROOT/'Sources').rglob('*.swift')) + ['../Sources/Atlas/'+p for p in shared]
source_refs=[]; builds=[]
for path in sources:
    source_refs.append(add('file'+path,'isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = '+quote(path)+'; sourceTree = SOURCE_ROOT;'))
    builds.append(add('build'+path,'isa = PBXBuildFile; fileRef = '+ident('file'+path)+';'))
resource_builds=[]
for asset in sorted((ROOT/'Resources').glob('*.xcassets')):
    path=str(asset.relative_to(ROOT))
    source_refs.append(add('file'+path,'isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = '+quote(path)+'; sourceTree = SOURCE_ROOT;'))
    resource_builds.append(add('resource'+path,'isa = PBXBuildFile; fileRef = '+ident('file'+path)+';'))
for manifest in sorted((ROOT/'Resources').glob('*.xcprivacy')):
    path=str(manifest.relative_to(ROOT))
    source_refs.append(add('file'+path,'isa = PBXFileReference; lastKnownFileType = text.xml; path = '+quote(path)+'; sourceTree = SOURCE_ROOT;'))
    resource_builds.append(add('resource'+path,'isa = PBXBuildFile; fileRef = '+ident('file'+path)+';'))
path='../Assets/Brand/TACTIX-Engineering.png'
source_refs.append(add('file'+path,'isa = PBXFileReference; lastKnownFileType = image.png; path = '+quote(path)+'; sourceTree = SOURCE_ROOT;'))
resource_builds.append(add('resource'+path,'isa = PBXBuildFile; fileRef = '+ident('file'+path)+';'))
decoration_resources = ROOT.parent/'Resources'/'AvatarDecorations'
if decoration_resources.exists():
    path='../Resources/AvatarDecorations'
    source_refs.append(add('file'+path,'isa = PBXFileReference; lastKnownFileType = folder; path = '+quote(path)+'; sourceTree = SOURCE_ROOT;'))
    resource_builds.append(add('resource'+path,'isa = PBXBuildFile; fileRef = '+ident('file'+path)+';'))
product=add('product','isa = PBXFileReference; explicitFileType = wrapper.application; path = "TACTIX Meridian.app"; sourceTree = BUILT_PRODUCTS_DIR;')
add('products','isa = PBXGroup; name = Products; sourceTree = "<group>"; children = '+array([product])+';')
add('root','isa = PBXGroup; sourceTree = "<group>"; children = '+array(source_refs+[ident('products')])+';')
phase=add('sources','isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = '+array(builds)+'; runOnlyForDeploymentPostprocessing = 0;')
frameworks=add('frameworks','isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;')
resources=add('resources','isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = '+array(resource_builds)+'; runOnlyForDeploymentPostprocessing = 0;')
settings={'PRODUCT_NAME':'TACTIX Meridian','PRODUCT_MODULE_NAME':'CTOSBrowser','PRODUCT_BUNDLE_IDENTIFIER':'com.ziz.ctos.browser.ios','SWIFT_VERSION':'5.0','IPHONEOS_DEPLOYMENT_TARGET':'26.0','SDKROOT':'iphoneos','SUPPORTED_PLATFORMS':'iphoneos iphonesimulator','TARGETED_DEVICE_FAMILY':'1','SUPPORTS_MACCATALYST':'NO','CODE_SIGN_STYLE':'Automatic','DEVELOPMENT_TEAM':signing_team(),'GENERATE_INFOPLIST_FILE':'NO','INFOPLIST_FILE':'Config/Info.plist','LD_RUNPATH_SEARCH_PATHS':'$(inherited) @executable_path/Frameworks','CLANG_ENABLE_MODULES':'YES','ENABLE_USER_SCRIPT_SANDBOXING':'YES'}
sys.path.insert(0, str(ROOT.parent/'script'))
from configure_account_origin import configured_origin
settings['CTOS_ACCOUNT_SERVICE_URL'] = configured_origin() or ''
if (ROOT/'Resources'/'Assets.xcassets'/'AppIcon.appiconset').exists(): settings['ASSETCATALOG_COMPILER_APPICON_NAME']='AppIcon'
configuration=configs('app',settings)
add('target','isa = PBXNativeTarget; name = CTOSBrowser; productName = "TACTIX Meridian"; productReference = '+product+'; productType = "com.apple.product-type.application"; buildConfigurationList = '+configuration+'; buildPhases = '+array([phase,frameworks,resources])+'; buildRules = (); dependencies = ();')
projectconfig=configs('project',{'SWIFT_VERSION':'5.0','IPHONEOS_DEPLOYMENT_TARGET':'26.0','SDKROOT':'iphoneos','CLANG_ENABLE_MODULES':'YES'})
add('project','isa = PBXProject; attributes = {LastUpgradeCheck = 2720; TargetAttributes = {'+ident('target')+' = {CreatedOnToolsVersion = 27.2; ProvisioningStyle = Automatic;};};}; buildConfigurationList = '+projectconfig+'; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; knownRegions = (en,Base); mainGroup = '+ident('root')+'; productRefGroup = '+ident('products')+'; projectDirPath = ""; projectRoot = ""; targets = '+array([ident('target')])+';')
project=ROOT/'ctOSBrowser.xcodeproj'
project.mkdir(exist_ok=True)
(project/'project.pbxproj').write_text('// !$*UTF8*$!\n{archiveVersion = 1; classes = {}; objectVersion = 56; objects = {\n'+'\n'.join(k+' = {'+v+'};' for k,v in OBJECTS.items())+'\n}; rootObject = '+ident('project')+'; }\n')
schemes=project/'xcshareddata'/'xcschemes'; schemes.mkdir(parents=True,exist_ok=True)
entry='<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="'+ident('target')+'" BuildableName="TACTIX Meridian.app" BlueprintName="CTOSBrowser" ReferencedContainer="container:ctOSBrowser.xcodeproj"/>'
(schemes/'CTOSBrowser.xcscheme').write_text('<?xml version="1.0" encoding="UTF-8"?>\n<Scheme LastUpgradeVersion="2720" version="1.7"><BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">'+entry+'</BuildActionEntry></BuildActionEntries></BuildAction><LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0">'+entry+'</BuildableProductRunnable></LaunchAction><AnalyzeAction buildConfiguration="Debug"/><ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/></Scheme>')
print('Generated independent iOS/ctOSBrowser.xcodeproj with '+str(len(sources))+' Swift sources.')
