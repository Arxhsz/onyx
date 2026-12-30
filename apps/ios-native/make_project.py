"""Writes HomeAgent.xcodeproj (what goes on the phone) and HomeAgentTest.xcodeproj (adds the simulator test)."""
import os

HERE = os.path.dirname(os.path.abspath(__file__))
uid = lambda n: f"A{n:023X}"


def settings(**values):
    return "{" + " ".join(f'{k} = "{v}";' for k, v in values.items()) + "}"


def project(name, test):
    o = {}
    o[1] = '{isa = PBXFileReference; explicitFileType = wrapper.application; path = HomeAgent.app; sourceTree = BUILT_PRODUCTS_DIR;}'
    o[2] = '{isa = PBXFileSystemSynchronizedRootGroup; path = HomeAgent; sourceTree = "<group>";}'
    o[41] = '{isa = PBXFileSystemSynchronizedRootGroup; path = Shared; sourceTree = "<group>";}'
    o[61] = '{isa = PBXFileSystemSynchronizedRootGroup; path = Widgets/Shared; sourceTree = "<group>";}'
    o[62] = '{isa = PBXFileSystemSynchronizedRootGroup; path = Widgets/App; sourceTree = "<group>";}'
    o[63] = '{isa = PBXFileSystemSynchronizedRootGroup; path = Widgets/Extension; sourceTree = "<group>";}'
    o[5] = '{isa = PBXSourcesBuildPhase; files = ();}'
    o[6] = '{isa = PBXResourcesBuildPhase; files = ();}'
    app = dict(CODE_SIGN_ENTITLEMENTS="Widgets/Onyx.entitlements", ASSETCATALOG_COMPILER_APPICON_NAME="OnyxIcon", CODE_SIGN_STYLE="Automatic", CURRENT_PROJECT_VERSION="5",
               GENERATE_INFOPLIST_FILE="YES", INFOPLIST_FILE="TestInfo.plist" if test else "Info.plist", INFOPLIST_KEY_CFBundleDisplayName="Onyx",
               INFOPLIST_KEY_NSPhotoLibraryAddUsageDescription="Used to save pictures you made.",
               INFOPLIST_KEY_NSFaceIDUsageDescription="Unlock your Onyx vault on this device.",
               INFOPLIST_KEY_NSLocationWhenInUseUsageDescription="Used when the AI needs to know where you are, such as for the weather or places nearby. You can switch it off in Onyx.",
               INFOPLIST_KEY_NSCameraUsageDescription="Used to take a picture or record a video for a message.",
               INFOPLIST_KEY_NSMicrophoneUsageDescription="Used to turn your speech into a message, which happens on this device, and for the sound of videos you record.",
               INFOPLIST_KEY_NSSpeechRecognitionUsageDescription="Used to turn your speech into a message, on this device only.",
               INFOPLIST_KEY_UILaunchScreen_Generation="YES", INFOPLIST_KEY_UIUserInterfaceStyle="Dark",
               INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone="UIInterfaceOrientationPortrait",
               INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad="UIInterfaceOrientationPortrait UIInterfaceOrientationPortraitUpsideDown UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight", MARKETING_VERSION="3.2",
               PRODUCT_BUNDLE_IDENTIFIER="app.onyx.phone", PRODUCT_NAME="$(TARGET_NAME)")
    o[7] = (f'{{isa = PBXNativeTarget; buildConfigurationList = {uid(9)}; buildPhases = ({uid(5)}, {uid(6)}, {uid(47)}, ); buildRules = (); '
            f'dependencies = ({uid(48)}, ); fileSystemSynchronizedGroups = ({uid(2)}, {uid(41)}, {uid(61)}, {uid(62)}, ); name = HomeAgent; productName = HomeAgent; '
            f'productReference = {uid(1)}; productType = "com.apple.product-type.application";}}')
    o[9] = f'{{isa = XCConfigurationList; buildConfigurations = ({uid(11)}, ); defaultConfigurationName = Release;}}'
    o[11] = f'{{isa = XCBuildConfiguration; name = Release; buildSettings = {settings(**app)};}}'
    o[10] = f'{{isa = XCConfigurationList; buildConfigurations = ({uid(12)}, ); defaultConfigurationName = Release;}}'
    o[12] = ('{isa = XCBuildConfiguration; name = Release; buildSettings = ' + settings(
        IPHONEOS_DEPLOYMENT_TARGET="26.0", SDKROOT="iphoneos", SWIFT_VERSION="5.0", SWIFT_OPTIMIZATION_LEVEL="-O",
        TARGETED_DEVICE_FAMILY="1,2", ALWAYS_SEARCH_USER_PATHS="NO") + ';}')
    # the Live Activity: a small extension inside the app
    o[42] = '{isa = PBXFileReference; explicitFileType = "wrapper.app-extension"; path = LiveActivity.appex; sourceTree = BUILT_PRODUCTS_DIR;}'
    o[43] = '{isa = PBXFileSystemSynchronizedRootGroup; path = LiveActivity; sourceTree = "<group>";}'
    o[44] = '{isa = PBXSourcesBuildPhase; files = ();}'
    o[40] = '{isa = PBXResourcesBuildPhase; files = ();}'  # the fonts of the moving dots
    o[45] = (f'{{isa = PBXNativeTarget; buildConfigurationList = {uid(50)}; buildPhases = ({uid(44)}, {uid(40)}, ); buildRules = (); dependencies = (); '
             f'fileSystemSynchronizedGroups = ({uid(43)}, {uid(41)}, {uid(61)}, {uid(63)}, ); name = LiveActivity; productName = LiveActivity; '
             f'productReference = {uid(42)}; productType = "com.apple.product-type.app-extension";}}')
    o[46] = f'{{isa = PBXBuildFile; fileRef = {uid(42)}; settings = {{ATTRIBUTES = (RemoveHeadersOnCopy, ); }}; }}'
    o[47] = f'{{isa = PBXCopyFilesBuildPhase; dstPath = ""; dstSubfolderSpec = 13; files = ({uid(46)}, ); name = "Embed Extensions";}}'
    o[48] = f'{{isa = PBXTargetDependency; target = {uid(45)}; targetProxy = {uid(49)};}}'
    o[49] = (f'{{isa = PBXContainerItemProxy; containerPortal = {uid(8)}; proxyType = 1; '
             f'remoteGlobalIDString = {uid(45)}; remoteInfo = LiveActivity;}}')
    o[50] = f'{{isa = XCConfigurationList; buildConfigurations = ({uid(51)}, ); defaultConfigurationName = Release;}}'
    o[51] = ('{isa = XCBuildConfiguration; name = Release; buildSettings = ' + settings(
        GENERATE_INFOPLIST_FILE="YES", INFOPLIST_FILE="LiveInfo.plist", CODE_SIGN_ENTITLEMENTS="Widgets/Onyx.entitlements", INFOPLIST_KEY_CFBundleDisplayName="Onyx",
        PRODUCT_BUNDLE_IDENTIFIER="app.onyx.phone.live", PRODUCT_NAME="$(TARGET_NAME)", SKIP_INSTALL="YES", CODE_SIGN_STYLE="Automatic",
        CURRENT_PROJECT_VERSION="5", MARKETING_VERSION="3.2",
        LD_RUNPATH_SEARCH_PATHS="$(inherited) @executable_path/Frameworks @executable_path/../../Frameworks") + ';}')
    groups, products, targets = [uid(2), uid(41), uid(43), uid(61), uid(62), uid(63)], [uid(1), uid(42)], [uid(7), uid(45)]
    if test:
        o[21] = '{isa = PBXFileReference; explicitFileType = "wrapper.cfbundle"; path = UITests.xctest; sourceTree = BUILT_PRODUCTS_DIR;}'
        o[22] = '{isa = PBXFileSystemSynchronizedRootGroup; path = UITests; sourceTree = "<group>";}'
        o[25] = '{isa = PBXSourcesBuildPhase; files = ();}'
        o[26] = f'{{isa = PBXTargetDependency; target = {uid(7)}; targetProxy = {uid(28)};}}'
        o[28] = (f'{{isa = PBXContainerItemProxy; containerPortal = {uid(8)}; proxyType = 1; '
                 f'remoteGlobalIDString = {uid(7)}; remoteInfo = HomeAgent;}}')
        o[27] = (f'{{isa = PBXNativeTarget; buildConfigurationList = {uid(29)}; buildPhases = ({uid(25)}, ); buildRules = (); '
                 f'dependencies = ({uid(26)}, ); fileSystemSynchronizedGroups = ({uid(22)}, ); name = UITests; productName = UITests; '
                 f'productReference = {uid(21)}; productType = "com.apple.product-type.bundle.ui-testing";}}')
        o[29] = f'{{isa = XCConfigurationList; buildConfigurations = ({uid(31)}, ); defaultConfigurationName = Release;}}'
        o[31] = ('{isa = XCBuildConfiguration; name = Release; buildSettings = ' + settings(
            GENERATE_INFOPLIST_FILE="YES", PRODUCT_BUNDLE_IDENTIFIER="app.onyx.phone.uitests", PRODUCT_NAME="$(TARGET_NAME)", INFOPLIST_FILE="TestInfo.plist",
            TEST_TARGET_NAME="HomeAgent", CODE_SIGN_STYLE="Automatic") + ';}')
        groups.append(uid(22)); products.append(uid(21)); targets.append(uid(27))
    o[4] = f'{{isa = PBXGroup; children = ({", ".join(products)}, ); name = Products; sourceTree = "<group>";}}'
    o[3] = f'{{isa = PBXGroup; children = ({", ".join(groups + [uid(4)])}, ); sourceTree = "<group>";}}'
    o[8] = (f'{{isa = PBXProject; buildConfigurationList = {uid(10)}; mainGroup = {uid(3)}; productRefGroup = {uid(4)}; '
            f'targets = ({", ".join(targets)}, );}}')
    body = "\n".join(f"\t\t{uid(k)} = {v};" for k, v in sorted(o.items()))
    text = ("// !$*UTF8*$!\n{\n\tarchiveVersion = 1;\n\tclasses = {};\n\tobjectVersion = 77;\n\tobjects = {\n"
            + body + f"\n\t}};\n\trootObject = {uid(8)};\n}}\n")
    folder = os.path.join(HERE, name + ".xcodeproj")
    os.makedirs(folder, exist_ok=True)
    with open(os.path.join(folder, "project.pbxproj"), "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
    if test:  # a shared scheme, so the test can be run from the command line
        ref = lambda n, product, title: (f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{uid(n)}" '
                                         f'BuildableName="{product}" BlueprintName="{title}" ReferencedContainer="container:{name}.xcodeproj"/>')
        scheme = (f'<?xml version="1.0" encoding="UTF-8"?>\n<Scheme version="1.7"><BuildAction><BuildActionEntries>'
                  f'<BuildActionEntry buildForTesting="YES" buildForRunning="YES">{ref(7, "HomeAgent.app", "HomeAgent")}</BuildActionEntry>'
                  f'</BuildActionEntries></BuildAction><TestAction buildConfiguration="Release"><Testables><TestableReference skipped="NO">'
                  f'{ref(27, "UITests.xctest", "UITests")}</TestableReference></Testables></TestAction>'
                  f'<LaunchAction buildConfiguration="Release"/></Scheme>\n')
        schemes = os.path.join(folder, "xcshareddata", "xcschemes")
        os.makedirs(schemes, exist_ok=True)
        with open(os.path.join(schemes, "Drive.xcscheme"), "w", encoding="utf-8", newline="\n") as f:
            f.write(scheme)


project("HomeAgent", False)
project("HomeAgentTest", True)
print("projects written")
