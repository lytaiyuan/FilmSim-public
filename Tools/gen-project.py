#!/usr/bin/env python3
"""Generate the native iOS project using the standard library.

Run again after adding or deleting app sources. IDs use repository-relative
paths, so the output is identical in every checkout and worktree.
The FilmSim entry point compiles the app and engine. The original Xcode JSON
starter is archived byte for byte in Tools/Legacy before its active configuration
is replaced.
"""
from __future__ import annotations

import hashlib
import json
import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
REPO = ROOT
APP = ROOT / "FilmSim"
APP_ICON = ROOT / "APP icon.icon"
STARTER = ROOT / "FilmSim.xcodeproj/project.xcproj"
STARTER_BACKUP = ROOT / "Tools/Legacy/FilmSim-starter.xcproj"


def uid(key: str) -> str:
    return hashlib.sha1(key.encode()).hexdigest()[:24].upper()


def quoted(value: str) -> str:
    return json.dumps(value, ensure_ascii=False)


class Ref(str):
    pass


def render(value: object, indent: int = 0) -> str:
    if isinstance(value, Ref):
        return str(value)
    if isinstance(value, dict):
        pad = "\t" * indent
        return "{\n" + "".join(
            f"{pad}\t{quoted(str(k))} = {render(v, indent + 1)};\n" for k, v in value.items()
        ) + pad + "}"
    if isinstance(value, list):
        return "(" + ", ".join(render(item, indent) for item in value) + ")"
    if isinstance(value, int):
        return str(value)
    return quoted(str(value))


def generate(name: str, bundle_identifier: str, team: str | None = None,
             target_id: str | None = None) -> tuple[str, str, int]:
    objects: dict[str, dict] = {}

    def add(key: str, isa: str, **values: object) -> Ref:
        ident = target_id if key == "target:app" and target_id else uid(key)
        objects[ident] = {"isa": isa, **values}
        return Ref(ident)

    def file(path: Path, kind: str) -> Ref:
        relative = os.path.relpath(path, ROOT)
        return add("file:" + relative, "PBXFileReference", lastKnownFileType=kind,
                   path=relative, sourceTree="SOURCE_ROOT")

    app_sources = sorted(p for p in APP.rglob("*")
                         if p.suffix in {".swift", ".m", ".mm", ".c", ".cpp", ".metal"}
                         and p.name != "Persistence.swift"
                         and not any(part.endswith((".xcassets", ".xcdatamodeld")) for part in p.parts))
    engine = REPO / "engine" / "src"
    engine_sources = sorted(list((engine / "core").glob("*.cpp"))
                            + [engine / "gpu" / "metal_gpu.cpp", engine / "gpu" / "metal_impl.cpp"]
                            + [p for p in (engine / "pipeline").glob("*.cpp")
                               if p.name != "windows_unported.cpp"])
    kinds = {".swift": "sourcecode.swift", ".cpp": "sourcecode.cpp.cpp",
             ".c": "sourcecode.c.c", ".m": "sourcecode.c.objc",
             ".mm": "sourcecode.cpp.objcpp", ".metal": "sourcecode.metal"}
    source_builds, app_refs, engine_refs = [], [], []
    for path in app_sources + engine_sources:
        ref = file(path, kinds[path.suffix])
        (app_refs if path in app_sources else engine_refs).append(ref)
        source_builds.append(add("source:" + os.path.relpath(path, ROOT), "PBXBuildFile", fileRef=ref))
    for path in sorted((APP / "Rendering").glob("*.h")):
        app_refs.append(file(path, "sourcecode.c.h"))
    app_refs.append(file(APP / "Info.plist", "text.plist.xml"))
    # The privacy manifest must land at the .app root, so it is a plain resource.
    privacy = file(APP / "PrivacyInfo.xcprivacy", "text.xml")
    app_refs.append(privacy)
    privacy_build = add("resource:PrivacyManifest", "PBXBuildFile", fileRef=privacy)

    assets = file(APP / "Assets.xcassets", "folder.assetcatalog")
    app_refs.append(assets)
    resource_build = add("resource:Assets", "PBXBuildFile", fileRef=assets)
    # Compile the original Icon Composer document, including its layered artwork.
    icon = file(APP_ICON, "folder.iconcomposer.icon")
    app_refs.append(icon)
    icon_build = add("resource:AppIcon", "PBXBuildFile", fileRef=icon)
    # Embedded design-face fallback fonts; the app registers them with Core Text
    # at first use. They are resources, not compiled sources.
    font_builds = []
    for path in sorted((APP / "Fonts").glob("*.ttf")) + sorted((APP / "Fonts").glob("*.otf")):
        ref = file(path, "file")
        app_refs.append(ref)
        font_builds.append(add("resource:font:" + os.path.relpath(path, ROOT),
                               "PBXBuildFile", fileRef=ref))
    frameworks, framework_builds = [], []
    for framework in ["Foundation", "UIKit", "SwiftUI", "Metal", "MetalKit", "QuartzCore",
                 "CoreImage", "CoreGraphics", "CoreText", "Accelerate", "ImageIO",
                 "Photos", "PhotosUI", "UniformTypeIdentifiers", "AVFoundation", "CoreMotion"]:
        ref = add("framework:" + framework, "PBXFileReference", lastKnownFileType="wrapper.framework",
                  name=framework + ".framework", path="System/Library/Frameworks/" + framework + ".framework",
                  sourceTree="SDKROOT")
        frameworks.append(ref)
        framework_builds.append(add("link:" + framework, "PBXBuildFile", fileRef=ref))

    product = add("product:app", "PBXFileReference", explicitFileType="wrapper.application",
                  includeInIndex=0, path=name + ".app", sourceTree="BUILT_PRODUCTS_DIR")
    products = add("group:products", "PBXGroup", name="Products", children=[product], sourceTree="<group>")
    app_group = add("group:app", "PBXGroup", name="App", children=app_refs, sourceTree="<group>")
    engine_group = add("group:engine", "PBXGroup", name="C++ Metal Engine", children=engine_refs, sourceTree="<group>")
    frameworks_group = add("group:frameworks", "PBXGroup", name="Frameworks", children=frameworks, sourceTree="<group>")
    main_group = add("group:main", "PBXGroup", children=[app_group, engine_group, frameworks_group, products], sourceTree="<group>")
    prepare = add("phase:prepare", "PBXShellScriptBuildPhase", buildActionMask=2147483647,
                  files=[], inputPaths=[], outputPaths=[
                      "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/SpektraResources/engine/spektrafilm.metallib",
                      "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/SpektraResources/StockCatalog.json"],
                  runOnlyForDeploymentPostprocessing=0, alwaysOutOfDate=1,
                  name="Prepare engine resources (safe Metal)", shellPath="/bin/bash",
                  shellScript='"${SRCROOT}/Tools/prepare-resources.sh"\n', showEnvVarsInLog=0)
    sources = add("phase:sources", "PBXSourcesBuildPhase", buildActionMask=2147483647,
                  files=source_builds, runOnlyForDeploymentPostprocessing=0)
    links = add("phase:frameworks", "PBXFrameworksBuildPhase", buildActionMask=2147483647,
                files=framework_builds, runOnlyForDeploymentPostprocessing=0)
    resources = add("phase:resources", "PBXResourcesBuildPhase", buildActionMask=2147483647,
                    files=[resource_build, icon_build, privacy_build] + font_builds,
                    runOnlyForDeploymentPostprocessing=0)

    common = {
        "CLANG_CXX_LANGUAGE_STANDARD": "c++20", "CLANG_CXX_LIBRARY": "libc++",
        "CLANG_ENABLE_MODULES": "YES", "CLANG_ENABLE_OBJC_ARC": "YES",
        "GCC_FAST_MATH": "NO", "IPHONEOS_DEPLOYMENT_TARGET": "17.0",
        "SDKROOT": "iphoneos", "SWIFT_VERSION": "5.0",
        "SWIFT_STRICT_CONCURRENCY": "targeted", "SWIFT_DEFAULT_ACTOR_ISOLATION": "nonisolated",
        "ENABLE_USER_SCRIPT_SANDBOXING": "NO", "MTL_FAST_MATH": "NO",
    }
    target_settings = {
        "PRODUCT_NAME": name, "PRODUCT_MODULE_NAME": "FilmSim",
        "PRODUCT_BUNDLE_IDENTIFIER": bundle_identifier,
        "MARKETING_VERSION": "1.0", "CURRENT_PROJECT_VERSION": "1",
        "CODE_SIGN_STYLE": "Automatic", "GENERATE_INFOPLIST_FILE": "YES",
        "INFOPLIST_FILE": "FilmSim/Info.plist",
        "CODE_SIGN_ENTITLEMENTS": "FilmSim/FilmSim.entitlements",
        "INFOPLIST_KEY_CFBundleDisplayName": "FilmSim",
        "INFOPLIST_KEY_CFBundleName": "FilmSim",
        "INFOPLIST_KEY_LSApplicationCategoryType": "public.app-category.photography",
        "INFOPLIST_KEY_NSPhotoLibraryUsageDescription": "选择照片、标注 RAW 格式并读取原片用于胶片显影和编辑。",
        "INFOPLIST_KEY_NSPhotoLibraryAddUsageDescription": "将拍摄的原始照片和导出的成片保存到照片图库。",
        "INFOPLIST_KEY_NSCameraUsageDescription": "使用相机拍摄 RAW 原片，并在 FilmSim 中显影和编辑。",
        "INFOPLIST_KEY_NSMotionUsageDescription": "根据设备重力方向调整拍摄界面与照片预览布局。",
        "INFOPLIST_KEY_UILaunchScreen_Generation": "YES",
        "INFOPLIST_KEY_UIApplicationSceneManifest_Generation": "YES",
        "INFOPLIST_KEY_UISupportedInterfaceOrientations": "UIInterfaceOrientationPortrait UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight",
        "INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone": "UIInterfaceOrientationPortrait UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight",
        "INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad": "UIInterfaceOrientationPortrait UIInterfaceOrientationPortraitUpsideDown UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight",
        "INFOPLIST_KEY_UIFileSharingEnabled": "YES",
        "INFOPLIST_KEY_LSSupportsOpeningDocumentsInPlace": "YES",
        "TARGETED_DEVICE_FAMILY": "1,2", "SUPPORTED_PLATFORMS": "iphoneos iphonesimulator",
        "SUPPORTS_MACCATALYST": "NO", "SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD": "NO",
        "ASSETCATALOG_COMPILER_APPICON_NAME": APP_ICON.stem,
        "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME": "AccentColor",
        "SWIFT_OBJC_BRIDGING_HEADER": "FilmSim/Rendering/FilmSim-Bridging-Header.h",
        "HEADER_SEARCH_PATHS": ["$(inherited)", "$(SRCROOT)/engine/include",
                                "$(SRCROOT)/engine/src", "$(SRCROOT)/engine/src/core",
                                "$(SRCROOT)/engine/third_party/metal-cpp",
                                "$(SRCROOT)/engine/third_party/libjpeg-turbo/config",
                                "$(SRCROOT)/engine/third_party/libjpeg-turbo/src"],
        "OTHER_CPLUSPLUSFLAGS": ["$(inherited)", "-fno-fast-math"],
        "OTHER_LDFLAGS": ["$(inherited)", '"$(DERIVED_FILE_DIR)/FilmSimJPEG/libjpeg.a"'],
        "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/Frameworks"],
    }
    if team:
        target_settings["DEVELOPMENT_TEAM"] = team
    project_configs, target_configs = [], []
    for configuration in ["Debug", "Release"]:
        debug = configuration == "Debug"
        project_configs.append(add("config:project:" + configuration, "XCBuildConfiguration", name=configuration,
            buildSettings={**common, "GCC_OPTIMIZATION_LEVEL": "0" if debug else "2",
                           "DEBUG_INFORMATION_FORMAT": "dwarf" if debug else "dwarf-with-dsym",
                           "SWIFT_OPTIMIZATION_LEVEL": "-Onone" if debug else "-O",
                           "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG" if debug else "",
                           "ONLY_ACTIVE_ARCH": "YES" if debug else "NO"}))
        target_configs.append(add("config:target:" + configuration, "XCBuildConfiguration", name=configuration,
            buildSettings={**target_settings, "ENABLE_TESTABILITY": "YES" if debug else "NO"}))
    project_list = add("configs:project", "XCConfigurationList", buildConfigurations=project_configs,
                       defaultConfigurationIsVisible=0, defaultConfigurationName="Release")
    target_list = add("configs:target", "XCConfigurationList", buildConfigurations=target_configs,
                      defaultConfigurationIsVisible=0, defaultConfigurationName="Release")
    target = add("target:app", "PBXNativeTarget", buildConfigurationList=target_list,
                 buildPhases=[prepare, sources, links, resources], buildRules=[], dependencies=[],
                 name=name, productName=name, productReference=product,
                 productType="com.apple.product-type.application")
    project = add("project", "PBXProject", attributes={"LastUpgradeCheck": "2700",
                  "BuildIndependentTargetsInParallel": "YES"}, buildConfigurationList=project_list,
                  compatibilityVersion="Xcode 14.0", developmentRegion="zh-Hans",
                  hasScannedForEncodings=0, knownRegions=["en", "zh-Hans", "Base"],
                  mainGroup=main_group, productRefGroup=products, projectDirPath="",
                  projectRoot="", targets=[target])
    body = "// !$*UTF8*$!\n" + render({"archiveVersion": 1, "classes": {}, "objectVersion": 56,
                    "objects": dict(sorted(objects.items())), "rootObject": project}) + "\n"
    scheme = f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2700" version="1.3">
  <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
    <BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">
      <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{target}" BuildableName="{name}.app" BlueprintName="{name}" ReferencedContainer="container:{name}.xcodeproj"/>
    </BuildActionEntry></BuildActionEntries>
  </BuildAction>
  <TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES"><Testables/></TestAction>
  <LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="YES">
    <BuildableProductRunnable runnableDebuggingMode="0"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{target}" BuildableName="{name}.app" BlueprintName="{name}" ReferencedContainer="container:{name}.xcodeproj"/></BuildableProductRunnable>
  </LaunchAction>
  <ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES"><BuildableProductRunnable runnableDebuggingMode="0"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{target}" BuildableName="{name}.app" BlueprintName="{name}" ReferencedContainer="container:{name}.xcodeproj"/></BuildableProductRunnable></ProfileAction>
  <AnalyzeAction buildConfiguration="Debug"/>
  <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
'''
    return body, scheme, len(app_sources) + len(engine_sources)


def main() -> None:
    configurations = [
        ("FilmSim", "com.liyang.FilmSim", "W5C8AU7AB7", "B63EA647309C1ED800671BB1"),
    ]
    outputs: dict[Path, str] = {}
    counts: dict[str, int] = {}
    for name, bundle_identifier, team, target_id in configurations:
        body, scheme, count = generate(name, bundle_identifier, team, target_id)
        project = ROOT / (name + ".xcodeproj")
        counts[name] = count
        outputs.update({project / "project.pbxproj": body,
                        project / "xcshareddata/xcschemes" / (name + ".xcscheme"): scheme,
                        project / "project.xcworkspace/contents.xcworkspacedata":
                            '<?xml version="1.0" encoding="UTF-8"?>\n'
                            '<Workspace\n   version = "1.0">\n   <FileRef\n'
                            '      location = "self:">\n   </FileRef>\n</Workspace>\n'})
    if "--check" in sys.argv:
        stale = [str(path.relative_to(ROOT)) for path, text in outputs.items()
                 if not path.exists() or path.read_text() != text]
        if STARTER.exists():
            stale.append(str(STARTER.relative_to(ROOT)) + " (starter migration pending)")
        if stale:
            raise SystemExit("Regenerate the iOS project: " + ", ".join(stale))
        print("The iOS project is current")
        return
    # Xcode 27 prefers project.xcproj when both formats exist. Preserve the
    # starter verbatim, then remove it from the active project directory so
    # reopening FilmSim selects the fully configured PBX project.
    if STARTER.exists():
        original = STARTER.read_bytes()
        if STARTER_BACKUP.exists() and STARTER_BACKUP.read_bytes() != original:
            raise SystemExit("The starter differs from Tools/Legacy/FilmSim-starter.xcproj; preserve both before regenerating.")
        STARTER_BACKUP.parent.mkdir(parents=True, exist_ok=True)
        STARTER_BACKUP.write_bytes(original)
        STARTER.unlink()
    for path, text in outputs.items():
        # Keep Xcode's file watchers quiet when a generated file has not changed.
        if path.exists() and path.read_text() == text:
            continue
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
    for name, count in counts.items():
        print(f"Generated {name}.xcodeproj: {count} source files")


if __name__ == "__main__":
    main()
