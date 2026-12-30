"""Writes Onyx.xcodeproj. Debug is the test build, Release the one to use."""
import os

HERE = os.path.dirname(os.path.abspath(__file__))
uid = lambda n: f"B{n:023X}"


def settings(**values):
    return "{" + " ".join(f'{k} = "{v}";' for k, v in values.items()) + "}"


o = {}
o[1] = '{isa = PBXFileReference; explicitFileType = wrapper.application; path = Onyx.app; sourceTree = BUILT_PRODUCTS_DIR;}'
o[2] = '{isa = PBXFileSystemSynchronizedRootGroup; path = Onyx; sourceTree = "<group>";}'
o[3] = f'{{isa = PBXGroup; children = ({uid(2)}, {uid(4)}, ); sourceTree = "<group>";}}'
o[4] = f'{{isa = PBXGroup; children = ({uid(1)}, ); name = Products; sourceTree = "<group>";}}'
o[5] = '{isa = PBXSourcesBuildPhase; files = ();}'
o[6] = '{isa = PBXResourcesBuildPhase; files = ();}'
o[7] = (f'{{isa = PBXNativeTarget; buildConfigurationList = {uid(9)}; buildPhases = ({uid(5)}, {uid(6)}, ); buildRules = (); dependencies = (); '
        f'fileSystemSynchronizedGroups = ({uid(2)}, ); name = Onyx; productName = Onyx; productReference = {uid(1)}; '
        f'productType = "com.apple.product-type.application";}}')
o[8] = (f'{{isa = PBXProject; buildConfigurationList = {uid(10)}; mainGroup = {uid(3)}; productRefGroup = {uid(4)}; targets = ({uid(7)}, );}}')
app = dict(ASSETCATALOG_COMPILER_APPICON_NAME="OnyxIcon", GENERATE_INFOPLIST_FILE="YES", INFOPLIST_KEY_CFBundleDisplayName="Onyx",
           INFOPLIST_KEY_LSApplicationCategoryType="public.app-category.productivity", MARKETING_VERSION="1.0", CURRENT_PROJECT_VERSION="1",
           INFOPLIST_KEY_NSMicrophoneUsageDescription="Used to turn your speech into a message. The sound stays on this Mac.",
           INFOPLIST_KEY_NSSpeechRecognitionUsageDescription="Used to turn your speech into a message, on this Mac only.",
           INFOPLIST_KEY_NSLocationUsageDescription="Used when the AI needs to know where you are, such as for the weather or places nearby.",
           INFOPLIST_KEY_NSLocationWhenInUseUsageDescription="Used when the AI needs to know where you are, such as for the weather or places nearby.",
           INFOPLIST_KEY_NSDesktopFolderUsageDescription="Used when a chat works with files on your desktop.",
           INFOPLIST_KEY_NSDocumentsFolderUsageDescription="Used when a chat works with your documents.",
           INFOPLIST_KEY_NSDownloadsFolderUsageDescription="Used when a chat works with your downloads.",
           INFOPLIST_KEY_NSAppleEventsUsageDescription="Used when a chat controls another app for you.",
           PRODUCT_BUNDLE_IDENTIFIER="app.onyx.mac", PRODUCT_NAME="Onyx", ENABLE_APP_SANDBOX="NO", CODE_SIGNING_ALLOWED="NO")
common = dict(SDKROOT="macosx", MACOSX_DEPLOYMENT_TARGET="26.0", ARCHS="arm64", SWIFT_VERSION="5.0", ALWAYS_SEARCH_USER_PATHS="NO")
o[9] = f'{{isa = XCConfigurationList; buildConfigurations = ({uid(11)}, {uid(12)}, ); defaultConfigurationName = Release;}}'
o[10] = f'{{isa = XCConfigurationList; buildConfigurations = ({uid(13)}, {uid(14)}, ); defaultConfigurationName = Release;}}'
test = {**app, "PRODUCT_BUNDLE_IDENTIFIER": "app.onyx.mac.test"}  # its own settings, apart from the real app
o[11] = f'{{isa = XCBuildConfiguration; name = Debug; buildSettings = {settings(**test)};}}'
o[12] = f'{{isa = XCBuildConfiguration; name = Release; buildSettings = {settings(**app)};}}'
o[13] = ('{isa = XCBuildConfiguration; name = Debug; buildSettings = '
         + settings(**common, SWIFT_OPTIMIZATION_LEVEL="-Onone", SWIFT_ACTIVE_COMPILATION_CONDITIONS="DEBUG", ENABLE_DEBUG_DYLIB="NO") + ';}')
o[14] = ('{isa = XCBuildConfiguration; name = Release; buildSettings = '
         + settings(**common, SWIFT_OPTIMIZATION_LEVEL="-O", SWIFT_COMPILATION_MODE="wholemodule") + ';}')

body = "\n".join(f"\t\t{uid(k)} = {v};" for k, v in sorted(o.items()))
folder = os.path.join(HERE, "Onyx.xcodeproj")
os.makedirs(folder, exist_ok=True)
with open(os.path.join(folder, "project.pbxproj"), "w", encoding="utf-8", newline="\n") as f:
    f.write("// !$*UTF8*$!\n{\n\tarchiveVersion = 1;\n\tclasses = {};\n\tobjectVersion = 77;\n\tobjects = {\n" + body
            + f"\n\t}};\n\trootObject = {uid(8)};\n}}\n")
print("project written")
